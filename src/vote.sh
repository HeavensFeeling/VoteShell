encode_field() {
  printf '%s' "$1" | base64 | tr -d '\n' # tr -d '\n' supprime les retours à la ligne introduits par l'outil Base64.
}

decode_field() {
  printf '%s' "$1" | base64 --decode
}

newvote() {
  local name question mode end_date
  local expires created_at author vote_id
  local name64 question64 options64
  local answer event
  local -a options=()

  # nom du vote
  read -r -p "Nom du vote : " name || return 1

  if [[ -z "$name" ]]; then
    echo "Erreur le nom ne peut pas être vide."
    return 1
  fi

  # question proposé
  read -r -p "Question : " question || return 1

  if [[ -z "$question" ]]; then
      echo "Erreur la question ne peut pas être vide."
      return 1
  fi

  # type de vote
  read -r -p "Choix multiple (o/n) [o] : " answer || return 1

  # Si la réponse est vide (touche Entrée), on met "o" par défaut
  if [[ -z "$answer" ]]; then
      answer="o"
  fi

  case "$answer" in
    o|O)
      mode="multiple"
      ;;
    n|N)
      mode="single"
      ;;
    *)
      echo "Erreur : vous devez répondre par o ou n."
      return 1
      ;;
  esac

  # date
  read -r -p "Date de fin (AAAA-MM-JJ HH:MM) : " end_date || return 1

  # on vérifie que la date est donné au bon format
  if ! [[ "$end_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]]; then
    echo "Erreur: format de date incorrect."
    return 1
  fi

  if ! expires=$(date -d "$end_date" '+%s'); then
    echo "Erreur: date invalide."
    return 1
  fi

  created_at=$(date +%s)

  if (( expires <= created_at )); then
    echo "Erreur: la date fourni doit être future"
    return 1
  fi

  # propositon du vote
  echo "Entrez au moins deux propisitions."
  echo "Laisser vide pour terminer."

  while true; do
    local number=$(( ${#options[@]} + 1 ))
    read -r -p "Proposition $number : " answer || return 1

    if [[ -z "$answer" ]]; then
      if (( ${#options[@]} < 2 )); then
        echo "Alert: vous devez entrer au moins deux propotisions pour formuler un vote."
        continue
      fi
      break
    fi

    options+=("$answer")
  done

  #identité
  author=$(id -un) || return 1
  read -r vote_id < /proc/sys/kernel/random/uuid

  #encodage des variables pour prévenir les cas ou il y aurait des | qui est le délimiteur utiliser pour délimiter les champs d'un vote
  name64=$(encode_field "$name")
  question64=$(encode_field "$question")

  options64=$(printf '%s\n' "${options[@]}" | base64 | tr -d '\n')

  printf -v event '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' "1" "CREATE" "$vote_id" "$created_at" "$author" "$name64" "$question64" "$mode" "$expires" "$options64"

  if ! append_event "$event"; then
    echo "Erreur: impossible d'enregistrer le vote."
    return 1
  fi

  echo "Vote créé. Identifiant : $vote_id"
  echo
}

catvote() {
  local vote_id="$1"
  local event

  if [[ -z "$vote_id" ]]; then
    echo "Erreur: usage catvote <idVote>"
    return 1
  fi

  # recherche de l'id du vote dans la liste de vote
  if ! event=$(awk -F '|' -v id="$vote_id" '
    BEGIN {
      trouve = 0
    }

    $2 == "CREATE" && $3 == id && $1 == "1" {
      print $0
      trouve = 1
      exit 0
    }

    END {
      if (trouve == 0) {
        exit 1
      }
    }
  ' "$EVENTS_FILE"); then
    echo "Erreur: vote introuvable."
    return 1
  fi

  # on représente notre vote
  local version type id created author name64 question64 mode expires options64

  IFS='|' read -r version type id created author name64 question64 mode expires options64 <<< "$event"

  local name question
  name=$(decode_field "$name64") || return 1
  question=$(decode_field "$question64") || return 1

  echo
  echo "Identifiant: $id"
  echo "Vote accessible du $(date -d "@$created" '+%Y-%m-%d %H:%M') au $(date -d "@$expires" '+%Y-%m-%d %H:%M')"
  echo "Auteur: $author"
  echo "Nom du vote: $name"

  if [[ "$mode" == "multiple" ]]; then
    echo "Type: Choix multiple"
  else
    echo "Type: Choix simple"
  fi

  echo "Question: $question"

  echo "Propositions: "

  local proposition
  local compteur=0
  while IFS= read -r proposition; do
    echo "Proposition $compteur: $proposition"
    ((compteur += 1))
  done < <(decode_field "$options64")

  echo
}