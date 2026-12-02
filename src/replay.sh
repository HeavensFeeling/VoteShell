# Exécutée dans un sous-shell afin que le verrou flock et le descripteur
# de fichier soient automatiquement libérés à la sortie de la fonction
replay_journal() (
    local source_file="${1:-$EVENTS_FILE}"

    # Vérifier que le journal existe et est lisible
    if [[ ! -f "$source_file" || ! -r "$source_file" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    # Acquérir un verrou partagé (-s) sur le journal source pendant tout le rejeu
    local lock_fd
    local lock_file="${source_file}.lock"

    exec {lock_fd}> "$lock_file" || return 1
    if ! flock -s "$lock_fd"; then
        echo "Erreur : impossible de verrouiller le journal." >&2
        return 1
    fi

    # Créer un dossier temporaire pour rejouer le journal
    local temp_dir
    temp_dir=$(mktemp -d) || return 1

    # Nettoyer automatiquement le dossier temporaire à la fin du sous-shell (succès ou erreur)
    trap 'rm -rf -- "$temp_dir"' EXIT

    local temp_journal="$temp_dir/events.log"
    if ! touch -- "$temp_journal"; then
        return 1
    fi

    local line_num=0
    local last_ts=0 event_ts line

    while true; do
        # On vérifie également que chaque ligne possède un retour a la ligne
        if ! IFS= read -r line; then
            if [[ -n "$line" ]]; then
                echo "Erreur : dernier événement non terminé (abscence de retour a la ligne)." >&2
                return 1
            fi
            break
        fi

        (( line_num += 1 ))

        # Récupérer le 4e champ (timestamp)
        IFS='|' read -r _ _ _ event_ts _ <<< "$line"

        # Vérifier la chronologie des événements
        if [[ ! "$event_ts" =~ ^[0-9]+$ ]] || (( event_ts < last_ts )); then
            echo "Erreur : chronologie invalide à la ligne $line_num." >&2
            return 1
        fi
        last_ts="$event_ts"

        # Rejouer l'événement sur le journal temporaire pour vérifier sa validité
        if ! accept_event "$line" "$temp_journal" "replay"; then
            echo "Erreur : le journal n'a pas pu être vérifié, la ligne $line_num pose problème." >&2
            return 1
        fi
    done < "$source_file"

    echo "Journal vérifié avec succès."
    return 0
)