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
        # Les journaux divergent

        # Construire le journal fusionné
        combine_journals "$EVENTS_FILE" "$remote" > "$candidate" || return 1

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

# Fusionner deux journaux en conservant leur ordre chronologique et relatif
combine_journals() {
    local local_journal="$1" remote_journal="$2"

    LC_ALL=C awk -F '|' '
        # Charger le journal local
        FILENAME == ARGV[1] {
            # Refuser les doublons internes au journal
            if ($0 in posA) {
                failed = 1
                exit 1
            }

            na++
            a[na] = $0       # Événement complet
            ta[na] = $4 + 0  # Timestamp sous forme numérique
            posA[$0] = na    # Position de cet événement dans le journal
            next
        }

        # Charger le journal distant selon le même principe
        FILENAME == ARGV[2] {
            if ($0 in posB) {
                failed = 1
                exit 1
            }

            nb++
            b[nb] = $0
            tb[nb] = $4 + 0
            posB[$0] = nb
            next
        }

        END {
            # Ne pas effectuer la fusion si le chargement a échoué
            if (failed) exit 1

            # Curseurs de parcours des deux journaux
            i = j = 1

            # Continuer tant que des événements restent à traiter
            while (i <= na || j <= nb) {

                # Si un journal est épuisé, récupérer les événements restants du second journal
                if (i > na) {
                    print b[j]
                    j++
                }
                else if (j > nb) {
                    print a[i]
                    i++
                }

                # Événement commun : ne conserver que son unique occurrence et avancer les deux curseurs
                else if (a[i] == b[j]) {
                    print a[i]
                    i++
                    j++
                }

                # Timestamps différents : écrire le plus ancien événement
                else if (ta[i] < tb[j]) {
                    print a[i]
                    i++
                }
                else if (ta[i] > tb[j]) {
                    print b[j]
                    j++
                }

                # Timestamps identiques : respecter les contraintes imposées par chacun des deux journaux
                else {
                    # Un événement commun situé plus loin dans le second journal doit attendre que son curseur le rejoigne
                    waitA = (a[i] in posB) && posB[a[i]] > j
                    waitB = (b[j] in posA) && posA[b[j]] > i

                    # Si chacun doit attendre l autre, aucun ordre commun ne permet de conserver les deux historiques
                    if (waitA && waitB) {
                        exit 1
                    }

                    # Faire progresser le curseur du journal qui impose des événements avant leur événement commun
                    if (waitA) {
                        print b[j]
                        j++
                    }
                    else if (waitB) {
                        print a[i]
                        i++
                    }

                    # Sans contrainte entre les deux événements courants, utiliser un ordre lexicographique pour garantir
                    # le même résultat indépendamment du pair qui fusionne
                    else if (a[i] < b[j]) {
                        print a[i]
                        i++
                    }
                    else {
                        print b[j]
                        j++
                    }
                }
            }
        }
    ' "$local_journal" "$remote_journal"
}