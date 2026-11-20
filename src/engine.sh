# décide si un événement est bien construit et cryptographiquement valide mais également qu'il est autorisé par l'état actuel du journal
accept_event() {
    # Vérifier qu'un unique argument a bien été passé
    if [[ $# -ne 1 ]]; then
        echo "Erreur : seul l'événement doit être fourni." >&2
        return 1
    fi

    local event="$1"

    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    # Extraire la version et le type de l'événement
    local version type
    IFS="|" read -r version type _ <<< "$event"

    # Ouvrir un descripteur de fichier dédié et acquérir un verrou exclusif
    # pour empêcher tout accès concurrent au journal pendant la validation et l'écriture
    local lock_fd
    exec {lock_fd}> "$PROJECT_DIR/data/events.lock" || return 1
    if ! flock -x "$lock_fd"; then
        echo "Erreur : impossible de verrouiller le journal." >&2
        exec {lock_fd}>&-
        return 1
    fi

    # 1. Validation intrinsèque (format, champs et signature cryptographique)
    if ! verify_event "$event"; then
        flock -u "$lock_fd"
        exec {lock_fd}>&-
        return 1
    fi

    # 2. Validation contextuelle selon l'état actuel du journal
    case "$type" in
        CREATE)
            accept_create_event "$event"
            ;;
        CLOSE)
            accept_close_event "$event"
            ;;
        REPLY | UPDATE_REPLY)
            accept_reply_event "$event"
            ;;
        *)
            echo "Erreur : type d'événement inconnu." >&2
            flock -u "$lock_fd"
            exec {lock_fd}>&-
            return 1
            ;;
    esac

    # Capturer immédiatement le résultat de la validation contextuelle
    local code_retour=$?

    # 3. Enregistrer l'événement si toutes les vérifications ont réussi
    if (( code_retour == 0 )); then
        if ! append_event "$event"; then
            echo "Erreur : impossible d'enregistrer l'événement." >&2
            code_retour=1
        fi
    fi

    # Libérer le verrou et fermer le descripteur de fichier
    flock -u "$lock_fd"
    exec {lock_fd}>&-

    return "$code_retour"
}

accept_create_event() {
    local event="$1"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
       echo "Erreur : événement vide." >&2
       return 1
    fi

    # Extraire les champs de l'événement CREATE
    local version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64

    IFS='|' read -r  version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64 <<< "$event"

    # Vérifier si un create avec le même ID n'existerai pas déjà
    if awk -F '|' -v id="$vote_id" '
        $1 == "1" && $3 == id && $2 == "CREATE" {
            trouve = 1
            exit 0
        }
        END {
            if (!trouve) exit 1
        }
    ' "$EVENTS_FILE"; then
        echo "Erreur: ce vote existe déjà." >&2
        return 1
    fi

    return 0
}

accept_close_event() {
    local event="$1"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
       echo "Erreur : événement vide." >&2
       return 1
    fi

    local version type vote_id timestamp author_id signature64
    IFS="|" read -r version type vote_id timestamp author_id signature64 <<< "$event"

    local status
    if ! status=$(get_vote_status "$vote_id"); then
        echo "Erreur : impossible de récupérer l'état du vote." >&2
        return 1
    fi

    if [[ "$status" != "OPEN" ]]; then
        echo "Erreur : impossible de fermer un vote non ouvert (état : $status)." >&2
        return 1
    fi

    # verify_close_event vérifie déjà que la fermeture a lieu pendant la durée de vie du vote.

    return 0
}

accept_reply_event() {
    local event="$1"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    local version type vote_id created_at voter_id choices public_key64 signature64
    IFS='|' read -r version type vote_id created_at voter_id choices public_key64 signature64 <<< "$event"

    # Vérifier que le vote est actuellement OPEN
    local status
    if ! status=$(get_vote_status "$vote_id"); then
        echo "Erreur : impossible de récupérer l'état du vote." >&2
        return 1
    fi

    if [[ "$status" != "OPEN" ]]; then
        echo "Erreur : impossible de répondre à un vote non ouvert (état : $status)." >&2
        return 1
    fi

    # Vérifier que l'utilisateur n'a pas déjà voté (0 = déjà voté, 1 = pas encore voté, 2 = erreur)
    has_user_replied "$vote_id" "$voter_id"
    local replied_status=$?
    if (( replied_status == 0 )); then
        if [[ "$type" == "REPLY" ]]; then
            echo "Erreur : vous avez déjà voté, vous pouvez modifier votre vote avec l'option -m." >&2
            return 1
        fi
    elif (( replied_status == 1 )); then
        if [[ "$type" == "UPDATE_REPLY" ]]; then
            echo "Erreur : vous n'avez pas encore voté, impossible de modifier votre réponse." >&2
            return 1
        fi
    else
        echo "Erreur : impossible de lire le fichier events.log ." >&2
        return 1
    fi

    return 0
}