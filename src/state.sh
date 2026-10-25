get_vote_status() {
  local vote_id="$1"
  local result expires etat date_act

  if [[ -z "$vote_id" ]]; then
    echo "Erreur: vote introuvable" >&2
    return 1
  fi

  # 1. Extraction de la date d'expiration et du statut de fermeture
  if ! result=$(awk -F '|' -v id="$vote_id" '
    BEGIN {
      trouve = 0
      ferme = 0
      expires = ""
    }

    $1 == "1" && $3 == id {
      if ($2 == "CREATE") {
        trouve = 1
        expires = $10
      } else if ($2 == "CLOSE") {
        ferme = 1
      }
    }

    END {
      if (trouve == 0) {
        exit 1
      }
      if (ferme == 1) {
        print expires, "Ferme"
      } else {
        print expires, "Ouvert"
      }
    }
  ' "$EVENTS_FILE"); then
    echo "Erreur: vote introuvable" >&2
    return 1
  fi

  # 2. Lecture du résultat
  read -r expires etat <<< "$result"

  # 3. Vérification de l'état
  date_act=$(date +%s)

  if [[ "$etat" == "Ferme" ]]; then
      echo "CLOSED"
  elif (( date_act >= expires )); then
      echo "EXPIRED"
  else
      echo "OPEN"
  fi

}