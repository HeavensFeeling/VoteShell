encode_field() {
  printf '%s' "$1" | base64 | tr -d '\n' # tr -d '\n' supprime les retours à la ligne introduits par l'outil Base64.
}

decode_field() {
  printf '%s' "$1" | base64 --decode
}

newvote() {
  # nom du vote
  local name
  read -r -p "Nom du vote : " name || return 1

  if [[ -z "$name" ]]; then
    echo "Erreur le nom ne peut pas être vide."
    return 1
  fi

  # question proposé
  local question
  read -r -p "Question : " question || return 1

  if [[ -z "$question" ]]; then
      echo "Erreur la question ne peut pas être vide."
      return 1
  fi

  # type de vote
  local answer
  read -r -p "Choix multiple (o/n) [o] : " answer || return 1

  # Si la réponse est vide (touche Entrée), on met "o" par défaut
  if [[ -z "$answer" ]]; then
      answer="o"
  fi

  local mode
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
  local end_date
  read -r -p "Date de fin (AAAA-MM-JJ HH:MM) : " end_date || return 1

  # on vérifie que la date est donné au bon format
  if ! [[ "$end_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]]; then
    echo "Erreur: format de date incorrect."
    return 1
  fi

  local expires created_at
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
  local -a options=()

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
  local display_choice display_name
  read -r -p "Afficher votre nom d'utilisateur ? (o/n) : " display_choice || return 1
  case "$display_choice" in
    o|O)
      display_name=$(id -un) || return 1
      ;;
    n|N)
      display_name=""
      ;;
    *)
      echo "Erreur: répondez par oui ou non (o/n)."
      return 1
      ;;
  esac

  local vote_id
  read -r vote_id < /proc/sys/kernel/random/uuid

  #encodage des variables pour prévenir les cas ou il y aurait des | qui est le délimiteur utiliser pour délimiter les champs d'un vote
  local name64 question64 options64 display_name64 public_key64
  name64=$(encode_field "$name")
  question64=$(encode_field "$question")
  options64=$(printf '%s\n' "${options[@]}" | base64 | tr -d '\n')

  display_name64=$(encode_field "$display_name") || return 1
  public_key64=$(base64 < "$PUBLIC_KEY" | tr -d '\n' ) || return 1

  local payload
  printf -v payload '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' "1" "CREATE" "$vote_id" "$created_at" "$USER_ID" "$display_name64" "$name64" "$question64" "$mode" "$expires" "$options64" "$public_key64"

  # SIGNER LE PAYLOAD
  local operation_file signature_file signature64
  # fichiers temporaires
  operation_file=$(mktemp) || return 1
  signature_file=$(mktemp) || {
    rm -rf -- "$operation_file"
    return 1
  }

  # enregistrer les données a signer
  if ! printf '%s' "$payload" > "$operation_file"; then
    rm -rf -- "$operation_file" "$signature_file"
    return 1
  fi

  # signer avec la clé privée
  if ! sign_operation "$operation_file" "$signature_file"; then
    echo "Erreur: signature impossible." >&2
    rm -rf -- "$operation_file" "$signature_file"
    return 1
  fi

  # encodé cette signature en base64
  if ! signature64=$(base64 < "$signature_file" | tr -d '\n' ); then
    rm -rf -- "$operation_file" "$signature_file"
    return 1
  fi

  # Nettoyer les fichiers temporaires
  rm -f -- "$operation_file" "$signature_file"

  local event
  event="${payload}|${signature64}"

  if ! append_event "$event"; then
    echo "Erreur: impossible d'enregistrer le vote."
    return 1
  fi

  echo "Vote créé avec succès !"
  echo "Identifiant : $vote_id"

  if [[ -z "$display_name" ]]; then
      echo "Auteur affiché : Anonyme"
  else
      echo "Auteur affiché : $display_name"
  fi
}

close_vote() {
  local vote_id="$1"

  if [[ -z "$vote_id" ]]; then
      echo "Erreur : usage closevote <idVote>" >&2
      return 1
  fi

  local resultat
  if ! resultat=$(get_vote_status "$vote_id"); then
      echo "Erreur : impossible de récupérer l'état du vote." >&2
      return 1
  fi

  if [[ "$resultat" != "OPEN" ]]; then
      echo "Erreur : le vote n'est pas ouvert (état : $resultat)." >&2
      return 1
  fi

  if ! create=$(awk -F '|' -v id="$vote_id" '
  BEGIN {
    trouve = 0
  }

  $3 == id && $2 == "CREATE" {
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
  echo "Erreur: vote introuvable." >&2
  return 1
  fi

  # vérifier que l'événement create associé est valide
  if ! verify_create_event "$create"; then
    echo "Erreur : CREATE invalide." >&2
    return 1
  fi

  local version type create_vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64
  IFS='|' read -r version type create_vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64 <<< "$create"

  if [[ "$USER_ID" != "$author_id" ]]; then
    echo "Erreur: vous ne pouvez pas fermer le vote d'une autre personne." >&2
    return 1
  fi

  local closed_at
  closed_at=$(date +%s)

  if (( closed_at >= expires )); then
      echo "Erreur: le vote est déjà expiré." >&2
      return 1
  fi

  local payload
  printf -v payload '%s|%s|%s|%s|%s' "1" "CLOSE" "$vote_id" "$closed_at" "$USER_ID"

  # SIGNER LE PAYLOAD
  local operation_file signature_file signature64
  # fichiers temporaires
  operation_file=$(mktemp) || return 1
  signature_file=$(mktemp) || {
    rm -rf -- "$operation_file"
    return 1
  }

  # enregistrer les données a signer
  if ! printf '%s' "$payload" > "$operation_file"; then
    rm -rf -- "$operation_file" "$signature_file"
    return 1
  fi

  # signer avec la clé privée
  if ! sign_operation "$operation_file" "$signature_file"; then
    echo "Erreur: signature impossible." >&2
    rm -rf -- "$operation_file" "$signature_file"
    return 1
  fi

  # encodé cette signature en base64
  if ! signature64=$(base64 < "$signature_file" | tr -d '\n' ); then
    rm -rf -- "$operation_file" "$signature_file"
    return 1
  fi

  # Nettoyer les fichiers temporaires
  rm -f -- "$operation_file" "$signature_file"

  local close_event
  close_event="${payload}|${signature64}"

  # Vérifier l'événement CLOSE que l'on vient de signer
  if ! verify_close_event "$close_event"; then
      echo "Erreur : l'événement CLOSE généré est invalide." >&2
      return 1
  fi

  if ! append_event "$close_event"; then
    echo "Erreur: impossible de fermer le vote." >&2
    return 1
  fi

  echo "Vote fermé avec succès !"
  echo "Identifiant : $vote_id"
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
  local version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64

  IFS='|' read -r version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64 <<< "$event"

  local name question display_name
  name=$(decode_field "$name64") || return 1
  question=$(decode_field "$question64") || return 1
  display_name=$(decode_field "$display_name64") || return 1

  echo
  echo "Identifiant: $vote_id"
  echo "Vote accessible du $(date -d "@$created_at" '+%Y-%m-%d %H:%M') au $(date -d "@$expires" '+%Y-%m-%d %H:%M')"

  if [[ -z "$display_name" ]]; then
    echo "Auteur Anonyme"
  else
    echo "Auteur: $display_name"
  fi

  echo "Nom du vote: $name"

  if [[ "$mode" == "multiple" ]]; then
    echo "Type: Choix multiple"
  else
    echo "Type: Choix simple"
  fi

  echo "Question: $question"

  echo "Propositions: "

  local proposition
  local compteur=1
  while IFS= read -r proposition; do
    echo "Proposition $compteur: $proposition"
    ((compteur += 1))
  done < <(decode_field "$options64")

  echo
}

# exemple d'utilisation : repvote "vote42" 1 3
repvote() {
    if (( $# < 2 )); then
        echo "Erreur: paramètres manquants. Usage : repvote <voteId> <choix>" >&2
        return 1
    fi

    local vote_id="$1"

    # Mettre les réponses choisies dans un tableau
    shift 1
    local -a choices=("$@")

    # Vérifier que le vote est OPEN
    local status

    if ! status=$(get_vote_status "$vote_id"); then
        echo "Erreur : impossible de récupérer l'état du vote." >&2
        return 1
    fi

    if [[ "$status" != "OPEN" ]]; then
        echo "Erreur : le vote n'est pas ouvert ($status)." >&2
        return 1
    fi

    # Vérifier que USER_ID n'a pas déjà répondu
    has_user_replied "$vote_id" "$USER_ID"
    local replied_status=$?
    if (( replied_status == 0 )); then
        echo "Erreur: l'utilisateur a déjà répondu à ce vote, utilisez l'option '-m' pour modifier votre réponse." >&2
        return 1
    elif (( replied_status == 2 )); then
        return 1
    fi

    # Retrouver CREATE avec AWK
    local create
    if ! create=$(awk -F '|' -v id="$vote_id" '
        $1 == "1" && $3 == id && $2 == "CREATE" {
            trouve = 1
            print $0
            exit 0
        }
        END {
            if (!trouve) exit 1
        }
    ' "$EVENTS_FILE"); then
        echo "Erreur: vote introuvable." >&2
        return 1
    fi

    # Vérifier CREATE avec verify_create_event
    if ! verify_create_event "$create"; then
        return 1
    fi

    # Extraire mode et options64
    local version type create_vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64
    IFS='|' read -r version type create_vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64 <<< "$create"

    # Décoder les options et les ranger dans un tableau options
    local -a options
    mapfile -t options < <(decode_field "$options64")
    local nbOptions="${#options[@]}"

    # Vérifier que les options choisies sont cohérentes
    if ! validate_choices "$mode" "$nbOptions" "${choices[@]}"; then
        return 1
    fi

    local choicesReply
    for choice in "${choices[@]}"; do
      choicesReply+="${choice},"
    done

    choicesReply="${choicesReply%,}"
    local public_key64
    public_key64=$(base64 < "$PUBLIC_KEY" | tr -d '\n' ) || return 1

    local timestamp=$(date +%s)

    local payload
    printf -v payload '%s|%s|%s|%s|%s|%s|%s' "1" "REPLY" "$vote_id" "$timestamp" "$USER_ID" "$choicesReply" "$public_key64"

    # SIGNER LE PAYLOAD
    local operation_file signature_file signature64
    # fichiers temporaires
    operation_file=$(mktemp) || return 1
    signature_file=$(mktemp) || {
      rm -rf -- "$operation_file"
      return 1
    }

    # enregistrer les données a signer
    if ! printf '%s' "$payload" > "$operation_file"; then
      rm -rf -- "$operation_file" "$signature_file"
      return 1
    fi

    # signer avec la clé privée
    if ! sign_operation "$operation_file" "$signature_file"; then
      echo "Erreur: signature impossible." >&2
      rm -rf -- "$operation_file" "$signature_file"
      return 1
    fi

    # encodé cette signature en base64
    if ! signature64=$(base64 < "$signature_file" | tr -d '\n' ); then
      rm -rf -- "$operation_file" "$signature_file"
      return 1
    fi

    # Nettoyer les fichiers temporaires
    rm -f -- "$operation_file" "$signature_file"

    # finir la construction de l'événement REPLY
    local event="${payload}|${signature64}"

    if ! append_event "$event"; then
        echo "Erreur: impossible d'enregistrer le vote."
        return 1
    fi

    echo "Reponse crée avec succès !"
}