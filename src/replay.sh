replay_journal() {
    local source_file="${1:-$EVENTS_FILE}"

    # Vérifier que le journal existe et est lisible
    if [[ ! -f "$source_file" || ! -r "$source_file" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    # Créer un dossier temporaire pour rejouer le journal
    local temp_dir
    temp_dir=$(mktemp -d) || return 1

    local temp_journal="$temp_dir/events.log"
    if ! touch -- "$temp_journal"; then
        rm -rf -- "$temp_dir"
        return 1
    fi

    local line_num=0
    local last_ts=0 event_ts line

    # Lire chaque ligne telle quelle (y compris la dernière même sans saut de ligne final)
    while IFS= read -r line || [[ -n "$line" ]]; do
        (( line_num += 1 ))

        # Récupérer le 4e champ (le timestamp, toujours à la même position)
        IFS='|' read -r _ _ _ event_ts _ <<< "$line"

        # on s'assure que les événement sont logique sur le plan chronologique
        if [[ ! "$event_ts" =~ ^[0-9]+$ ]] || (( event_ts < last_ts )); then
            rm -rf -- "$temp_dir"
            echo "Erreur : chronologie invalide à la ligne $line_num." >&2
            return 1
        fi
        last_ts="$event_ts"

        if ! accept_event "$line" "$temp_journal" "replay"; then
            rm -rf -- "$temp_dir"
            echo "Erreur : le journal n'a pas pu être vérifié, la ligne $line_num pose problème." >&2
            return 1
        fi
    done < "$source_file"

    # Nettoyer le dossier temporaire
    rm -rf -- "$temp_dir"

    echo "Journal vérifié avec succès."
    return 0
}