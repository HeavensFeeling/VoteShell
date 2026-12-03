#!/usr/bin/env bash
# V1 : rattrapage d'un historique commun, sans écraser une branche divergente.
merge_journal() (
    if (( $# != 1 )); then
        return 1
    fi

    local remote="$1"
    local lock_fd temp_dir local_size remote_size now

    if [[ ! -f "$remote" || ! -r "$remote" ]]; then
        return 1
    fi

    # Verrouiller le journal local pendant toute la fusion
    exec {lock_fd}> "$EVENTS_FILE.lock" || return 1
    flock -x -w 3 "$lock_fd" || return 1

    # Préparer les fichiers temporaires
    temp_dir=$(mktemp -d -- "$(dirname -- "$EVENTS_FILE")/.sync.XXXXXXXX") || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT

    cp -- "$remote" "$temp_dir/remote.log" || return 1
    remote="$temp_dir/remote.log"

    local_size=$(wc -c < "$EVENTS_FILE") || return 1
    remote_size=$(wc -c < "$remote") || return 1

    # Le distant est en retard ou identique
    if (( remote_size <= local_size )) &&
        cmp -s -n "$remote_size" -- "$remote" "$EVENTS_FILE"; then
        return 0
    fi

    # Vérifier les caractères du journal distant
    LC_ALL=C tr -d '\12\40-\176' < "$remote" > "$temp_dir/invalid" || return 1

    [[ ! -s "$temp_dir/invalid" ]] || return 1

    # Vérifier le journal distant avant toute manipulation par sort
    replay_journal "$remote" || return 1

    local candidate="$temp_dir/events.log"

    # Le distant prolonge notre journal : chemin rapide
    if (( remote_size > local_size )) && cmp -s -n "$local_size" -- "$remote" "$EVENTS_FILE"; then
        cp -- "$remote" "$candidate" || return 1
    else
        # Les journaux divergent : rechercher les conflits
        local conflict_status

        has_merge_conflicts "$EVENTS_FILE" "$remote"
        conflict_status=$?

        case "$conflict_status" in
            0)
                echo "Synchronisation : conflit entre événements." >&2
                return 1
                ;;
            1)
                # Aucun conflit détecté
                ;;
            *)
                echo "Synchronisation : erreur technique." >&2
                return 1
                ;;
        esac

        # Construire le journal fusionné
        combine_journals "$EVENTS_FILE" "$remote" > "$candidate" || return 1

        # Vérifier que les historiques conservent leur ordre
        if ! preserves_event_order "$EVENTS_FILE" "$candidate" || ! preserves_event_order "$remote" "$candidate"; then
            echo "Synchronisation : ordre des événements ambigu." >&2
            return 1
        fi

        # Le moteur décide si les événements peuvent coexister
        replay_journal "$candidate" || return 1
    fi

    # Respecter la limite actuelle du protocole réseau (1 Mio)
    local candidate_size
    candidate_size=$(wc -c < "$candidate") || return 1

    if (( candidate_size > 1048576 )); then
        echo "Synchronisation : journal trop volumineux." >&2
        return 1
    fi

    # Installer le journal uniquement après validation complète
    mv -f -- "$candidate" "$EVENTS_FILE" || return 1

    return 0
)

combine_journals() (
    set -o pipefail

    if (( $# != 2 )); then
        echo "Erreur : deux journaux attendus." >&2
        return 1
    fi

    local local_journal="$1" remote_journal="$2"

    if [[ ! -f "$local_journal" || ! -r "$local_journal" || ! -f "$remote_journal" || ! -r "$remote_journal" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 1
    fi

    if ! LC_ALL=C sort -u -- "$local_journal" "$remote_journal" | LC_ALL=C sort -t '|' -k4,4n; then
        echo "Erreur : impossible de combiner les journaux." >&2
        return 1
    fi

    return 0
)

# Détecter les conflits entre événements propres à chaque journal
# Détecter les conflits entre les événements exclusifs des deux journaux.
# Retour : 0 = conflit, 1 = aucun conflit, 2 = erreur technique.
has_merge_conflicts() (
    if (( $# != 2 )); then
        echo "Erreur : deux journaux attendus." >&2
        return 2
    fi

    local local_journal="$1" remote_journal="$2"

    if [[ ! -f "$local_journal" || ! -r "$local_journal" || ! -f "$remote_journal" || ! -r "$remote_journal" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    # Créer un répertoire temporaire, supprimé à la fin du sous-shell
    local temp_dir
    temp_dir=$(mktemp -d) || return 2
    trap 'rm -rf -- "$temp_dir"' EXIT

    # Trier les journaux et supprimer les doublons pour utiliser comm
    LC_ALL=C sort -u -- "$local_journal" > "$temp_dir/local_sorted" || return 2
    LC_ALL=C sort -u -- "$remote_journal" > "$temp_dir/remote_sorted" || return 2

    # Extraire les événements présents uniquement dans le journal local
    LC_ALL=C comm -23 "$temp_dir/local_sorted" "$temp_dir/remote_sorted" > "$temp_dir/local_only" || return 2

    # Extraire les événements présents uniquement dans le journal distant
    LC_ALL=C comm -13 "$temp_dir/local_sorted" "$temp_dir/remote_sorted" > "$temp_dir/remote_only" || return 2

    local conflict

    # Comparer les événements exclusifs des deux journaux
    if ! conflict=$(awk -F '|' '
        # Premier fichier : événements exclusivement locaux
        FILENAME == ARGV[1] {
            # Mémoriser les identifiants des votes modifiés localement
            if ($2 == "EDIT") {
                local_edits[$3] = 1
            }
            # Mémoriser les identifiants des votes ayant reçu une réponse locale
            else if ($2 == "REPLY" || $2 == "UPDATE_REPLY") {
                local_replies[$3] = 1
            }
        }

        # Deuxième fichier : événements exclusivement distants
        FILENAME == ARGV[2] {
            # Conflit si un vote modifié à distance a été modifié
            # ou a reçu une réponse de notre côté
            if ($2 == "EDIT" && ($3 in local_replies || $3 in local_edits)) {
                conflit = 1
            }
            # Conflit si une réponse distante concerne un vote modifié localement
            else if (($2 == "REPLY" || $2 == "UPDATE_REPLY") && $3 in local_edits) {
                conflit = 1
            }
        }

        # Transmettre le résultat à Bash : 1 si conflit, 0 sinon
        END {
            printf "%d\n", conflit
        }
    ' "$temp_dir/local_only" "$temp_dir/remote_only"); then
        return 2
    fi

    # Convertir le résultat AWK en code de retour Bash
    if [[ "$conflict" == "1" ]]; then
        return 0
    fi

    return 1
)

# Vérifier que le candidat conserve l'ordre des événements du journal source
preserves_event_order() {
    if (( $# != 2 )); then
        return 2
    fi

    local source="$1" candidate="$2"

    LC_ALL=C awk '
        FILENAME == ARGV[1] {
            positions[$0] = FNR
            next
        }

        FILENAME == ARGV[2] {
            if (!($0 in positions)) {
                exit 1
            }

            if (positions[$0] <= previous) {
                exit 1
            }

            previous = positions[$0]
        }
    ' "$candidate" "$source"
}