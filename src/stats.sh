get_vote_results() {
    if (( $# != 1 && $# != 3 )); then
        echo "Erreur: paramètre manquant." >&2
        return 1
    fi

    local vote_id="$1"

    if [[ -z "$vote_id" ]]; then
        echo "Erreur: argument manquant." >&2
        return 1
    fi

    # Recherche de l'événement CREATE du vote
    local vote_def
    if ! vote_def=$(get_vote_definition "$vote_id"); then
        echo "Erreur : vote introuvable." >&2
        return 1
    fi

    local options64
    IFS='|' read -r _ _ _ _ _ _ _ _ _ _ options64 _ <<< "$vote_def"

    # Décoder les informations du vote
    local -a options
    mapfile -t options < <(decode_field "$options64")

    local active_replies
    if ! active_replies=$(get_vote_active_replies "$@"); then # on lui transmet tous les arguments y compris la période
        return 1
    fi

    local -a counts
    local i
    # on initialise le tableau counts a 0 pour toutes les options sinon une option sans vote contiendra
    # une chaine de caractère vide au lieu de 0
    for (( i = 0; i < ${#options[@]}; i++ )); do
        counts[i]=0
    done

    # Dépouiller les réponses actives uniquement s'il y en a
    local choices choice total_voters=0
    local -a choices_array
    if [[ -n "$active_replies" ]]; then
        while IFS='|' read -r _ choices; do
            (( total_voters += 1 ))
            IFS=',' read -r -a choices_array <<< "$choices"

            for choice in "${choices_array[@]}"; do
                (( counts[choice - 1] += 1 ))
            done
        done <<< "$active_replies"
    fi

    printf '%s|%d\n' "PARTICIPANTS" "$total_voters"
    for (( i = 0; i < ${#counts[@]}; i++ )); do
        printf '%s|%d|%d\n' "OPTION" "$(( i + 1 ))" "${counts[i]}"
    done

    return 0
}

# statistique d'activité du système pendant une période donnée
get_system_stats() {
    if (( $# != 0 && $# != 2 )); then
        echo "Erreur : paramètres incorrects." >&2
        return 1
    fi

    local start="${1:-0}"
    local end="${2:-}"

    # Vérifier que le journal existe et est lisible
    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    if ! awk -F '|' -v start="$start" -v end="$end" '
        $1 == "1" && $4 >= start && (end == "" || $4 < end) {

            total_events++

            if ($2 == "CREATE") {
                nb_create++
                creators[$5] = 1
            }

            else if ($2 == "REPLY") {
                nb_reply++
                voters[$5] = 1
            }

            else if ($2 == "UPDATE_REPLY") {
                nb_update_reply++
                voters[$5] = 1
            }

            else if ($2 == "DELETE") {
                nb_delete++
            }

            else if ($2 == "CLOSE") {
                nb_close++
            }

            else if ($2 == "EDIT") {
                nb_vote_edit++
            }
        }

        END {
            printf "VOTES_CREATED|%d\n", nb_create
            printf "CREATORS|%d\n", length(creators)
            printf "VOTERS|%d\n", length(voters)
            printf "EDIT_EVENTS|%d\n", nb_vote_edit
            printf "CLOSE_EVENTS|%d\n", nb_close
            printf "DELETE_EVENTS|%d\n", nb_delete
            printf "REPLY_EVENTS|%d\n", nb_reply
            printf "UPDATE_REPLY_EVENTS|%d\n", nb_update_reply
            printf "TOTAL_EVENTS|%d\n", total_events
        }
    ' "$EVENTS_FILE"; then
        echo "Erreur : impossible de calculer les statistiques du système." >&2
        return 2
    fi

    return 0
}

parse_period() {
    if (( $# != 2 )); then
        echo "Erreur : deux dates attendues." >&2
        return 1
    fi

    local start_date="$1"
    local end_date="$2"

    # Vérifier le format des dates
    if [[ ! "$start_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ || ! "$end_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        echo "Erreur : format attendu AAAA-MM-JJ." >&2
        return 1
    fi

    # Convertir les dates en timestamps
    local start end

    start=$(date -d "$start_date" '+%s') || return 1

    # Vérifier la validité de la date de fin
    date -d "$end_date" '+%s' > /dev/null || return 1

    # Inclure toute la dernière journée
    end=$(date -d "$end_date +1 day" '+%s') || return 1

    if (( start < 0 || start >= end )); then
        echo "Erreur : période invalide." >&2
        return 1
    fi

    printf '%s|%s\n' "$start" "$end"

    return 0
}