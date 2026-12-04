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

    if [[ ! -f "$journal" || ! -r "$journal" ]]; then
        echo "Erreur : journal inexistant ou illisible." >&2
        return 2
    fi

    # Extraction de la date d'expiration et du statut de fermeture/suppression
    if ! result=$(awk -F '|' -v id="$vote_id" '
        $1 == "1" && $3 == id {
            if ($2 == "CREATE") {
                trouve = 1
                expires = $10
            } else if ($2 == "EDIT") {
                expires = $10
            } else if ($2 == "CLOSE") {
                ferme = 1
            } else if ($2 == "DELETE") {
                supprime = 1
            }
        }

        END {
            if (!trouve) {
                exit 1
            }
            if (supprime) {
                print expires, "Supprime"
            } else if (ferme) {
                print expires, "Ferme"
            } else {
                print expires, "Ouvert"
            }
        }
    ' "$journal"); then
        echo "Erreur : vote introuvable" >&2
        return 1
    fi

    # Lecture du résultat
    read -r expires etat <<< "$result"

    # Vérification de l'état à l'instant T (date_act)
    if [[ "$etat" == "Supprime" ]]; then
        echo "DELETED"
    elif [[ "$etat" == "Ferme" ]]; then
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
        return 2
    fi

    local vote_id="$1"
    local user_id="$2"
    local journal="${3:-$EVENTS_FILE}"

    if [[ -z "$vote_id" || -z "$user_id" ]]; then
        echo "Erreur : arguments manquants." >&2
        return 2
    fi

    if [[ ! -f "$journal" || ! -r "$journal" ]]; then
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

has_vote_replies() {
    # Vérifier la présence des deux premiers paramètres
    if (( $# < 1 || $# > 2 )); then
        echo "Erreur : paramètres manquants." >&2
        return 2
    fi

    local vote_id="$1"
    local journal="${2:-$EVENTS_FILE}"

    if [[ -z "$vote_id" ]]; then
        echo "Erreur : argument manquant." >&2
        return 2
    fi

    if [[ ! -f "$journal" || ! -r "$journal" ]]; then
        return 2
    fi

    awk -F '|' -v vote_id="$vote_id" '
      $1 == "1" && $2 == "REPLY" && $3 == vote_id {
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
    # Autoriser un argument (sans période) ou trois (avec période)
    if (( $# != 1 && $# != 3 )); then
        echo "Erreur : nombre de paramètres incorrect." >&2
        return 1
    fi

    local vote_id="$1"
    local start="${2:-0}"
    local end="${3:-}"

    if [[ -z "$vote_id" ]]; then
        echo "Erreur : argument manquant." >&2
        return 1
    fi

    # Vérifier que le journal existe et est lisible
    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        echo "Erreur : journal inaccessible." >&2
        return 2
    fi

    local result
    if ! result=$(awk -F '|' -v vote_id="$vote_id" -v start="$start" -v end="$end" '
        $1 == "1" && $3 == vote_id && ($2 == "REPLY" || $2 == "UPDATE_REPLY") && $4 >= start && (end == "" || $4 < end) {
            reponses[$5] = $6
        }

        END {
            for (user in reponses) {
                print user "|" reponses[user]
            }
        }
    ' "$EVENTS_FILE"); then
        echo "Erreur technique lors du dépouillement du vote." >&2
        return 2
    fi

    printf '%s\n' "$result"

    return 0
}

resolve_vote() {
    if (( $# < 1 || $# > 2 )); then
        echo "Erreur : paramètres invalides." >&2
        return 2
    fi

    local identifier="$1"
    local mode="${2:-auto}"

    if [[ -z "$identifier" ]]; then
        echo "Erreur : identifiant ou nom manquant." >&2
        return 2
    fi

    local by_id="" by_name=""

    case "$mode" in
        auto)
            by_id=$(find_vote_by_id "$identifier") || return 2
            by_name=$(find_votes_by_name "$identifier") || return 2
            ;;
        id)
            by_id=$(find_vote_by_id "$identifier") || return 2
            ;;
        name)
            by_name=$(find_votes_by_name "$identifier") || return 2
            ;;
        *)
            echo "Erreur : mode de recherche invalide." >&2
            return 2
            ;;
    esac

    # Rassembler les identifiants, supprimer les lignes vides et éliminer les doublons
    local -a matches=()

    mapfile -t matches < <(printf '%s\n' "$by_id" "$by_name" | awk 'NF && !seen[$0]++')

    # Vérifier le nombre de correspondances
    case "${#matches[@]}" in
        0)
            echo "Erreur : vote introuvable." >&2
            return 1
            ;;
        1)
            printf '%s\n' "${matches[0]}"
            return 0
            ;;
        *)
            echo "Erreur : recherche ambiguë, essayer plutôt de faire une recherche par identifiant." >&2
            echo "Identifiants correspondants :" >&2
            printf '  %s\n' "${matches[@]}" >&2
            return 3
            ;;
    esac
}

find_votes_by_name() {
    if (( $# != 1 )); then
        return 2
    fi

    local vote_name="$1"

    if [[ -z "$vote_name" ]]; then
        return 2
    fi

    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        return 2
    fi

    local name64
    name64=$(encode_field "$vote_name") || return 2

    # attention trouver le nom du vote une fois ne suffit pas, car un edit peut modifier le nom du vote
    awk -F '|' -v name64="$name64" '
        $1 == "1" && ($2 == "CREATE" || $2 == "EDIT") {
            actifs[$3] = $7
        }

        $1 == "1" && $2 == "DELETE" {
            delete actifs[$3]
        }

        END {
            for (id in actifs) {
                if (actifs[id] == name64) {
                    print id
                }
            }
        }
    ' "$EVENTS_FILE" || return 2
}


find_vote_by_id() {
    if (( $# != 1 )); then
        return 2
    fi

    local vote_id="$1"

    if [[ -z "$vote_id" ]]; then
        return 2
    fi

    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        return 2
    fi

    awk -F '|' -v id="$vote_id" '
        $1 == "1" && $2 == "CREATE" && $3 == id {
            trouve = 1
        }

        $1 == "1" && $2 == "DELETE" && $3 == id {
            supprime = 1
        }

        END {
            if (trouve && !supprime) {
              print id
            }
        }
    ' "$EVENTS_FILE" || return 2
}

get_create_event() {
    if (( $# < 1 || $# > 2 )); then
        echo "Erreur: paramètres manquants." >&2
        return 1
    fi

    local vote_id="$1"
    local journal="${2:-$EVENTS_FILE}"

    if [[ -z "$vote_id" ]]; then
        echo "Erreur: argument manquant." >&2
        return 1
    fi

    if [[ ! -f "$journal" || ! -r "$journal" ]]; then
        echo "Erreur : journal inexistant ou illisible." >&2
        return 2
    fi

    awk -F '|' -v id="$vote_id" '
        $1 == "1" && $2 == "CREATE" && $3 == id {
            print $0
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

get_vote_definition() {
    if (( $# < 1 || $# > 2 )); then
        echo "Erreur: paramètres manquants." >&2
        return 1
    fi

    local vote_id="$1"
    local journal="${2:-$EVENTS_FILE}"

    if [[ -z "$vote_id" ]]; then
        echo "Erreur: argument manquant." >&2
        return 1
    fi

    if [[ ! -f "$journal" || ! -r "$journal" ]]; then
        echo "Erreur : journal inexistant ou illisible." >&2
        return 2
    fi

    awk -F '|' -v id="$vote_id" '
        $1 == "1" && ($2 == "CREATE" || $2 == "EDIT") && $3 == id {
            trouve = 1
            ligne = $0
        }

        END {
            if (!trouve) {
                exit 1
            }
            print ligne
        }
    ' "$journal" || return 2
}

get_all_vote_definitions() {
    if (( $# != 0 )); then
        echo "Erreur: cette fonction ne prends aucun paramètre." >&2
        return 1
    fi

    if [[ ! -f "$EVENTS_FILE" || ! -r "$EVENTS_FILE" ]]; then
        return 2
    fi

    awk -F '|' '
        $1 == 1 && ( $2 == "CREATE" || $2 == "EDIT" ) {
            votes[$3] = $0
        }

        $1 == 1 && $2 == "DELETE" {
            delete votes[$3]
        }

        END {
            for ( id in votes ) {
                print votes[id]
            }
        }
    ' "$EVENTS_FILE" || return 2
}

# Récupérer les identifiants des votes non supprimés créés par un auteur
get_votes_by_author() {
    local author_id="$1"

    awk -F '|' -v author="$author_id" '
        $1 == "1" && $2 == "CREATE" && $5 == author {
            n++
            ids[n] = $3
        }
        $1 == "1" && $2 == "DELETE" {
            deleted[$3] = 1
        }
        END {
            for (i = 1; i <= n; i++) {
                if (!(ids[i] in deleted)) {
                    print ids[i]
                }
            }
        }
    ' "$EVENTS_FILE"
}
