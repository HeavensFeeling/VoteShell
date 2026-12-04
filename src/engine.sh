# décide si un événement est bien construit et cryptographiquement valide mais également qu'il est autorisé par l'état actuel du journal
accept_event() {
    # Vérifier qu'un unique argument a bien été passé
    if (($# < 1)); then
        echo "Erreur : événement manquant." >&2
        return 1
    fi

    local event="$1"
    local journal="${2:-$EVENTS_FILE}"
    local mode_validation="${3:-live}"

    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    if [[ "$mode_validation" != "live" && "$mode_validation" != "replay" ]]; then
        echo "Erreur : mode de validation inconnu." >&2
        return 1
    fi

    # Extraire la version et le type de l'événement
    local version type event_ts
    IFS="|" read -r version type _ event_ts _ <<< "$event"

    # Acquérir un verrou exclusif pour empêcher plusieurs instances
    # de VoteShell de valider et d'écrire simultanément dans le journal
    local lock_fd
    local lock_file="${journal}.lock"
    # chaque journal dispose de son propre verrou
    exec {lock_fd}> "$lock_file" || return 1
    if ! flock -x "$lock_fd"; then
        echo "Erreur : impossible de verrouiller le journal." >&2
        exec {lock_fd}>&-
        return 1
    fi

    # 1. Validation intrinsèque (format, champs et signature cryptographique)
    if ! verify_event "$event" "$journal"; then
        flock -u "$lock_fd"
        exec {lock_fd}>&-
        return 1
    fi

    local reference_time="$event_ts"

    # Refuser tout événement situé dans le futur, en mode live comme en mode replay
    local now
    if ! now=$(date +%s); then
        flock -u "$lock_fd"
        exec {lock_fd}>&-
        return 1
    fi

    if (( event_ts > now + 5 )); then
        echo "Erreur : horodatage de l'événement dans le futur." >&2
        flock -u "$lock_fd"
        exec {lock_fd}>&-
        return 1
    fi

    # En mode live uniquement, refuser les événements trop anciens et utiliser now comme référence
    if [[ "$mode_validation" == "live" ]]; then
        if (( event_ts < now - 15 )); then
            echo "Erreur : horodatage de l'événement trop ancien." >&2
            flock -u "$lock_fd"
            exec {lock_fd}>&-
            return 1
        fi

        reference_time="$now"
    fi

    # Vérifier la chronologie par rapport au dernier événement déjà écrit dans le journal
    if [[ -s "$journal" ]]; then # si le fichier n'est pas vite ( il contient au moins 1 autre événement )
        local last_line last_ts
        last_line=$(tail -n 1 -- "$journal")
        IFS='|' read -r _ _ _ last_ts _ <<< "$last_line"
        if (( event_ts < last_ts )); then
            echo "Erreur : chronologie invalide par rapport au journal." >&2
            flock -u "$lock_fd"
            exec {lock_fd}>&-
            return 1
        fi
    fi

    # 2. Validation contextuelle selon l'état actuel du journal
    case "$type" in
        CREATE)
            accept_create_event "$event" "$journal" "$reference_time"
            ;;
        CLOSE)
            accept_close_event "$event" "$journal" "$reference_time"
            ;;
        REPLY | UPDATE_REPLY)
            accept_reply_event "$event" "$journal" "$reference_time"
            ;;
        DELETE)
            accept_delete_event "$event" "$journal" "$reference_time"
            ;;
        EDIT)
            accept_edit_event "$event" "$journal" "$reference_time"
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
        if ! append_event "$event" "$journal"; then
            echo "Erreur : impossible d'enregistrer l'événement." >&2
            code_retour=1
        fi
    fi

    # Libérer le verrou et fermer le descripteur de fichier
    flock -u "$lock_fd"
    exec {lock_fd}>&-

    # Diffuser uniquement les événements locaux acceptés
    if (( code_retour == 0 )) && [[ "$mode_validation" == "live" && "$journal" == "$EVENTS_FILE" ]] && declare -F broadcast_journal >/dev/null && [[ -f "${PEERS_FILE:-}" ]]; then
        broadcast_journal </dev/null >> "$PROJECT_DIR/data/network.log" 2>&1 &
    fi

    return "$code_retour"
}

accept_create_event() {
    local event="$1"
    local reference_time="$3"
    local journal="${2:-$EVENTS_FILE}"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
       echo "Erreur : événement vide." >&2
       return 1
    fi

    # Extraire les champs de l'événement CREATE
    local version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64

    IFS='|' read -r  version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64 <<< "$event"

    if (( reference_time >= expires )); then
        echo "Erreur : la date d'expiration doit être postérieure à l'instant actuel." >&2
        return 1
    fi

    # Vérifier si un create avec le même ID n'existerai pas déjà
    if awk -F '|' -v id="$vote_id" '
        $1 == "1" && $3 == id && $2 == "CREATE" {
            trouve = 1
            exit 0
        }
        END {
            if (!trouve) exit 1
        }
    ' "$journal"; then
        echo "Erreur: ce vote existe déjà." >&2
        return 1
    fi

    return 0
}

accept_close_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"
    local reference_time="$3"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
       echo "Erreur : événement vide." >&2
       return 1
    fi

    local version type vote_id timestamp author_id signature64
    IFS="|" read -r version type vote_id timestamp author_id signature64 <<< "$event"

    local status
    if ! status=$(get_vote_status "$vote_id" "$journal" "$reference_time"); then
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

accept_delete_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"
    local reference_time="$3"

    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    local version type vote_id timestamp author_id signature64
    IFS="|" read -r version type vote_id timestamp author_id signature64 <<< "$event"

    local status
    if ! status=$(get_vote_status "$vote_id" "$journal" "$reference_time"); then
        echo "Erreur : impossible de récupérer l'état du vote." >&2
        return 1
    fi

    if [[ "$status" == "DELETED" ]]; then
        echo "Erreur : ce vote a déjà été supprimé." >&2
        return 1
    fi

    return 0
}

accept_reply_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"
    local reference_time="$3"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    local version type vote_id voter_id definition_hashRep public_key64
    IFS='|' read -r version type vote_id _ voter_id _ definition_hashRep public_key64 _ <<< "$event"

    # Vérifier que le vote est actuellement OPEN
    local status
    if ! status=$(get_vote_status "$vote_id" "$journal" "$reference_time"); then
        echo "Erreur : impossible de récupérer l'état du vote." >&2
        return 1
    fi

    if [[ "$status" != "OPEN" ]]; then
        echo "Erreur : impossible de répondre à un vote non ouvert (état : $status)." >&2
        return 1
    fi

    # Vérifier que l'utilisateur n'a pas déjà voté (0 = déjà voté, 1 = pas encore voté, 2 = erreur)
    has_user_replied "$vote_id" "$voter_id" "$journal"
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

    # Vérifier que la réponse correspond à la définition actuelle du vote
    local vote_def definition_hash
    vote_def=$(get_vote_definition "$vote_id" "$journal") || return 1
    definition_hash=$(printf '%s' "$vote_def" | sha256sum) || return 1
    definition_hash=${definition_hash%% *}

    if [[ "$definition_hash" != "$definition_hashRep" ]]; then
        echo "Erreur: réponse a un vote pour laquelle la définition a changé entre temps, réponse refusé." >&2
        return 1
    fi

    return 0
}

accept_edit_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"
    local reference_time="$3"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    local version type vote_id edited_at author_id display_name64 name64 question64 mode expires options64 signature64
    IFS='|' read -r  version type vote_id edited_at author_id display_name64 name64 question64 mode expires options64 signature64 <<< "$event"

    if (( reference_time >= expires )); then
        echo "Erreur : la date d'expiration doit être postérieure à l'instant actuel." >&2
        return 1
    fi

    local status
    if ! status=$(get_vote_status "$vote_id" "$journal" "$reference_time"); then
        echo "Erreur : impossible de récupérer l'état du vote." >&2
        return 1
    fi

    if [[ "$status" != "OPEN" ]]; then
        echo "Erreur : impossible de modifier un vote non ouvert (état : $status)." >&2
        return 1
    fi

    has_vote_replies "$vote_id" "$journal"
    local replied_status=$?

    case "$replied_status" in
        0)
            echo "Erreur : un utilisateur a déjà voté." >&2
            return 1
            ;;
        1)
            return 0
            ;;
        *)
            echo "Erreur : impossible de vérifier les réponses." >&2
            return 1
            ;;
    esac
}