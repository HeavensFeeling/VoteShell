get_vote_status() {
    if (( $# < 1 || $# > 3 )); then
        echo "Erreur : paramètres invalides." >&2
        return 1
    fi

    local vote_id="$1"
    local journal="${2:-$EVENTS_FILE}"
    local date_act="${3:-$(date +%s)}"
    local result expires etat

    if [[ -z "$vote_id" ]]; then
        echo "Erreur : vote introuvable" >&2
        return 1
    fi

    # Extraction de la date d'expiration et du statut de fermeture
    if ! result=$(awk -F '|' -v id="$vote_id" '
        $1 == "1" && $3 == id {
            if ($2 == "CREATE") {
                trouve = 1
                expires = $10
            } else if ($2 == "CLOSE") {
                ferme = 1
            }
        }

        END {
            if (!trouve) {
                exit 1
            }
            if (ferme) {
                print expires, "Ferme"
            } else {
                print expires, "Ouvert"
            }
        }
    ' "$journal"); then
        echo "Erreur : vote introuvable" >&2
        return 1
    fi

    # lecture du résultat
    read -r expires etat <<< "$result"

    # vérification de l'état à l'instant T (date_act)
    if [[ "$etat" == "Ferme" ]]; then
        echo "CLOSED"
    elif (( date_act >= expires )); then
        echo "EXPIRED"
    else
        echo "OPEN"
    fi
}

has_user_replied() {
   # Vérifier la présence des deux premiers paramètres
    if (( $# < 2 || $# > 3 )); then
        echo "Erreur : paramètres manquants." >&2
        return 1
    fi

    local vote_id="$1"
    local user_id="$2"
    local journal="${3:-$EVENTS_FILE}"

    if [[ -z "$vote_id" || -z "$user_id" ]]; then
        echo "Erreur : arguments manquants." >&2
        return 2
    fi

    awk -F '|' -v vote_id="$vote_id" -v user_id="$user_id" '
      $1 == "1" && $2 == "REPLY" &&
      $3 == vote_id && $5 == user_id {
          trouve = 1
          exit 0
      }

      END {
          if (!trouve) {
              exit 1
          }
      }
    ' "$journal"
}



validate_choices() {
    # Vérifier la présence des deux premiers paramètres
    if (( $# < 2 )); then
        echo "Erreur : paramètres manquants." >&2
        return 1
    fi

    local mode="$1"
    local nombre_options="$2"

    shift 2

    local -a choices=("$@")

    # Vérifier le mode de vote
    if [[ "$mode" != "single" && "$mode" != "multiple" ]]; then
        echo "Erreur : mode de réponse non pris en charge." >&2
        return 1
    fi

    # Vérifier que le nombre d'options est un entier positif
    if [[ ! "$nombre_options" =~ ^[1-9][0-9]*$ ]]; then
        echo "Erreur : nombre d'options invalide." >&2
        return 1
    fi

    # Vérifier qu'au moins une proposition a été sélectionnée
    if (( ${#choices[@]} == 0 )); then
        echo "Erreur : vous devez sélectionner au moins une proposition." >&2
        return 1
    fi

    # En mode single, une seule proposition est autorisée
    if [[ "$mode" == "single" ]] && (( ${#choices[@]} != 1 )); then
        echo "Erreur : une seule proposition est autorisée." >&2
        return 1
    fi

    # Tableau associatif pour détecter les doublons
    local -A deja_vus=()
    local choice

    for choice in "${choices[@]}"; do

        # Vérifier que le choix est un entier positif
        if [[ ! "$choice" =~ ^[1-9][0-9]*$ ]]; then
            echo "Erreur : '$choice' n'est pas un numéro valide." >&2
            return 1
        fi

        # Comparer les valeurs en évitant les débordements
        if (( ${#choice} > ${#nombre_options} )); then
            echo "Erreur : la proposition $choice n'existe pas." >&2
            return 1
        fi

        # Si même nombre de chiffre on compare l'ordre alphabétique
        if (( ${#choice} == ${#nombre_options} )) && [[ "$choice" > "$nombre_options" ]]; then
            echo "Erreur : la proposition $choice n'existe pas." >&2
            return 1
        fi

        # Vérifier si le choix a déjà été sélectionné
        if [[ -v deja_vus[$choice] ]]; then
            echo "Erreur : proposition $choice sélectionnée plusieurs fois." >&2
            return 1
        fi

        # Mémoriser le choix
        deja_vus["$choice"]=1
    done

    return 0
}

get_user_active_reply() {
    # Vérifier la présence des deux premiers paramètres
    if (( $# != 2 )); then
        echo "Erreur : paramètres manquants." >&2
        return 1
    fi

    local vote_id="$1"
    local user_id="$2"

    if [[ -z "$vote_id" || -z "$user_id" ]]; then
        echo "Erreur : arguments manquants." >&2
        return 1
    fi

    # on vérifie que le journal existe et est lisible
    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    # Parcourir tout le journal pour conserver la dernière réponse de l'utilisateur
    local result
    if ! result=$(awk -F '|' -v vote_id="$vote_id" -v user_id="$user_id" '
        $1 == "1" && $3 == vote_id && $5 == user_id && ($2 == "REPLY" || $2 == "UPDATE_REPLY") {
            trouve = 1
            resultat = $6
        }

        END {
            if (!trouve) {
                exit 1
            }
            print resultat
        }
    ' "$EVENTS_FILE"); then
        echo "Erreur : réponse introuvable." >&2
        return 1
    fi

    echo "$result"
    return 0
}


get_vote_active_replies() {
    # vérifier que le vote a bien été fournit
    if (( $# != 1 )); then
        echo "Erreur: paramètres manquants." >&2
        return 1
    fi

    local vote_id="$1"

    if [[ -z "$vote_id" ]]; then
        echo "Erreur: argument manquant." >&2
        return 1
    fi

    # on vérifie que le journal existe et est lisible
    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    local result
    if ! result=$(awk -F '|' -v vote_id="$vote_id" '
      $1 == "1" && $3 == vote_id && ($2 == "REPLY" || $2 == "UPDATE_REPLY") {
          reponses[$5] = $6
      }

      END {
          for (user in reponses) {
              print user "|" reponses[user]
          }
      }
    ' "$EVENTS_FILE"); then
        echo "Erreur technique lors du dépouillement du vote." >&2
        return 1
    fi

    printf '%s\n' "$result"

    return 0
}
