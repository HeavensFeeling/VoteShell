encode_field() {
  printf '%s' "$1" | base64 | tr -d '\n' # tr -d '\n' supprime les retours à la ligne introduits par l'outil Base64.
}

decode_field() {
  printf '%s' "$1" | base64 --decode
}

newvote() {
  if (( $# != 0 )); then
      echo "Erreur: newvote ne prend aucun paramètre." >&2
      return 1
  fi
  # nom du vote
  local name

  while true; do
    read -r -p "Nom du vote : " name || return 1

    if [[ -z "$name" ]]; then
      echo "Erreur le nom ne peut pas être vide."
      continue
    fi

    break
  done

  # question proposé
  local question
  while true; do
    read -r -p "Question : " question || return 1

    if [[ -z "$question" ]]; then
        echo "Erreur la question ne peut pas être vide."
        continue
    fi

    break
  done

  # type de vote
  local answer

  while true; do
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
        continue
        ;;
    esac

    break
  done

  # date
  local end_date expires now

  while true; do
    read -r -p "Date de fin (AAAA-MM-JJ HH:MM) : " end_date || return 1

    # on vérifie que la date est donné au bon format
    if ! [[ "$end_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]]; then
      echo "Erreur: format de date incorrect." >&2
      continue
    fi

    if ! expires=$(date -d "$end_date" '+%s'); then
      echo "Erreur: date invalide."
      continue
    fi

    # vérification immédiate pour ne pas faire saisir les propositions pour rien
    now=$(date +%s) || return 1
    if (( expires <= now )); then
      echo "Erreur : la date fournie doit être future." >&2
      continue
    fi

    break
  done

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
  while true; do
    read -r -p "Afficher votre nom d'utilisateur ? (o/n) : " display_choice || return 1
    case "$display_choice" in
      o|O)
        read -r -p "Nom d'auteur (vide pour rester anonyme) : " display_name || return 1
        ;;
      n|N)
        display_name=""
        ;;
      *)
        echo "Erreur: répondez par oui ou non (o/n)."
        continue
        ;;
    esac

    break
  done

  local created_at
  created_at=$(date +%s)
  if (( expires <= created_at )); then
    echo "Erreur: la date fourni doit être future" >&2
    return 1
  fi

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

  # Vérifier la validité de l'événement dans le contexte actuel et l'enregistrer
  if ! accept_event "$event"; then
    return 1
  fi

      echo "Création acceptée pour le vote :"
      echo "Identifiant du vote : $vote_id"
      echo "Identifiant de l'auteur : $USER_ID"

  if [[ -z "$display_name" ]]; then
      echo "Auteur affiché : Anonyme"
  else
      echo "Auteur affiché : $display_name"
  fi
}

close_vote() {
  local mode="auto"

  case "${1-}" in
    -n)
      mode="name"
      shift
      ;;
    -i)
      mode="id"
      shift
      ;;
  esac

  if (( $# != 1 )) || [[ -z "$1" ]]; then
      echo "Erreur : usage closevote [-n|-i] <idVote|nomVote>" >&2
      return 1
  fi

  local vote_id
  vote_id=$(resolve_vote "$1" "$mode") || return 1

  local closed_at
  closed_at=$(date +%s) || return 1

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

  # Vérifier la validité de l'événement dans le contexte actuel et l'enregistrer
  if ! accept_event "$close_event"; then
      return 1
  fi

  echo "Fermeture acceptée pour le vote :"
  echo "Identifiant du vote : $vote_id"
  echo "Identifiant de l'auteur : $USER_ID"
}

catvote() {
  local mode="auto"

  case "${1-}" in
    -n)
      mode="name"
      shift
      ;;
    -i)
      mode="id"
      shift
      ;;
  esac

  if (( $# != 1 )) || [[ -z "$1" ]]; then
      echo "Erreur : usage catvote [-n|-i] <idVote|nomVote>" >&2
      return 1
  fi

  local vote_id
  vote_id=$(resolve_vote "$1" "$mode") || return 1

  # on récupère le create pour la date de création
  local create created_at
  if ! create=$(get_create_event "$vote_id"); then
      echo "Erreur : CREATE introuvable." >&2
      return 1
  fi

  IFS='|' read -r _ _ _ created_at _ <<< "$create"

  # Recherche de l'id du vote dans la liste de votes
  local vote_def
  if ! vote_def=$(get_vote_definition "$vote_id"); then
      echo "Erreur: vote introuvable." >&2
      return 1
  fi

  local status
  if ! status=$(get_vote_status "$vote_id"); then
      echo "Erreur : impossible de récupérer l'état du vote." >&2
      return 1
  fi

  if [[ "$status" == "DELETED" ]]; then
      echo "Erreur : ce vote a été supprimé." >&2
      return 1
  fi

  # on ne vérifie pas le CREATE, a ce stade la events.log est considéré fiable

  # on représente notre vote
  local version type vote_id author_id display_name64 name64 question64 mode expires options64
  IFS='|' read -r version type vote_id _ author_id display_name64 name64 question64 mode expires options64 _ <<< "$vote_def"

  local name question display_name
  name=$(decode_field "$name64") || return 1
  question=$(decode_field "$question64") || return 1
  display_name=$(decode_field "$display_name64") || return 1

  echo
  echo "Identifiant: $vote_id"
  echo "Identifiant de l'auteur : $author_id"
  echo "Vote accessible du $(date -d "@$created_at" '+%Y-%m-%d %H:%M') au $(date -d "@$expires" '+%Y-%m-%d %H:%M')"
  echo "Etat actuel du vote : $status"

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
}

# exemple d'utilisation : repvote "vote42" 1 3
repvote() {
    local modify=0
    local search_mode="auto"

    while (( $# > 0 )); do
        case "$1" in
            -m)
                modify=1
                shift
                ;;
            -n)
                search_mode="name"
                shift
                ;;
            -i)
                search_mode="id"
                shift
                ;;
            -*)
                echo "Erreur : option inconnue '$1'." >&2
                return 1
                ;;
            *)
                break
                ;;
        esac
    done

    if (( $# < 2 )) || [[ -z "$1" ]]; then
        echo "Erreur : paramètres manquants. Usage : repvote [-m] [-n|-i] <idVote|nomVote> <choix...>" >&2
        return 1
    fi

    local vote_id
    vote_id=$(resolve_vote "$1" "$search_mode") || return 1

    # Récupérer la définition actuelle du vote et calculer son empreinte
    local vote_def definition_hash author_id
    vote_def=$(get_vote_definition "$vote_id") || return 1
    IFS='|' read -r _ _ _ _ author_id _ <<< "$vote_def"
    definition_hash=$(printf '%s' "$vote_def" | sha256sum) || return 1
    definition_hash="${definition_hash%% *}"

    # Mettre les réponses choisies dans un tableau
    shift 1
    local -a choices=("$@")

    local choicesReply choice
    for choice in "${choices[@]}"; do
      choicesReply+="${choice},"
    done

    choicesReply="${choicesReply%,}"
    local public_key64
    public_key64=$(base64 < "$PUBLIC_KEY" | tr -d '\n' ) || return 1

    local timestamp=$(date +%s)

    local event_type
    if (( modify )); then
      event_type="UPDATE_REPLY"
    else
      event_type="REPLY"
    fi

    local payload
    printf -v payload '%s|%s|%s|%s|%s|%s|%s|%s' "1" "$event_type" "$vote_id" "$timestamp" "$USER_ID" "$choicesReply" "$definition_hash" "$public_key64"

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

    # Vérifier la validité de l'événement dans le contexte actuel et l'enregistrer
    if ! accept_event "$event"; then
        return 1
    fi

    if (( modify )); then
        echo "Modification de réponse acceptée pour le vote :"
    else
        echo "Réponse acceptée pour le vote :"
    fi

    echo "Identifiant du vote : $vote_id"
    echo "Identifiant de l'auteur : $author_id"
}

resultvote() {
    local mode="auto"

    case "${1-}" in
        -n)
            mode="name"
            shift
            ;;
        -i)
            mode="id"
            shift
            ;;
    esac

    if (( $# != 1 )) || [[ -z "$1" ]]; then
        echo "Erreur : usage resultvote [-n|-i] <idVote|nomVote>" >&2
        return 1
    fi

    local vote_id
    vote_id=$(resolve_vote "$1" "$mode") || return 1

    # Recherche de l'événement CREATE du vote
    local vote_def
    if ! vote_def=$(get_vote_definition "$vote_id"); then
        echo "Erreur : vote introuvable." >&2
        return 1
    fi

    # on ne vérifie pas le CREATE, a ce stade la events.log est considéré fiable

    local name64 question64 mode options64 author_id
    IFS='|' read -r _ _ _ _ author_id _ name64 question64 mode _ options64 _ <<< "$vote_def"

    # Décoder les informations du vote
    local -a options
    mapfile -t options < <(decode_field "$options64")
    local name question
    name=$(decode_field "$name64") || return 1
    question=$(decode_field "$question64") || return 1

    # on récupère les données sur le vote
    local results
    results=$(get_vote_results "$vote_id") || return 1

    local total_voters
    local -a counts

    local type value count

    while IFS='|' read -r type value count; do
        case "$type" in
            PARTICIPANTS)
                total_voters="$value"
                ;;
            OPTION)
                counts[value - 1]="$count"
                ;;
        esac
    done <<< "$results"

    # Afficher l'en-tête
    printf 'Résultat : %s\n' "$name"
    printf 'Identifiant du vote : %s\n' "$vote_id"
    printf "Identifiant de l'auteur : %s\n" "$author_id"
    printf 'Question : %s\n' "$question"
    printf 'Mode : %s\n' "$mode"
    printf 'Participants : %d\n\n' "$total_voters"

    # Afficher l'histogramme ASCII (barre de 20 caractères)
    local bar_width=20
    local pct filled empty bar i j
    for (( i = 0; i < ${#options[@]}; i++ )); do
        if (( total_voters > 0 )); then
            pct=$(( (counts[i] * 100) / total_voters ))
            filled=$(( (counts[i] * bar_width) / total_voters )) # regle de 3 pour rammener a 20 caractere
        else
            pct=0
            filled=0
        fi
        empty=$(( bar_width - filled ))

        bar=""
        for (( j = 0; j < filled; j++ )); do bar+="█"; done
        for (( j = 0; j < empty; j++ )); do bar+="░"; done

        # affichage
        printf '%d. %s :\n [%s] %d%% (%d)\n' "$(( i + 1 ))" "${options[i]}" "$bar" "$pct" "${counts[i]}"
    done
}

rmvote() {
    local mode="auto"

    case "${1-}" in
      -n)
        mode="name"
        shift
        ;;
      -i)
        mode="id"
        shift
        ;;
    esac

    if (( $# != 1 )) || [[ -z "$1" ]]; then
        echo "Erreur : usage rmvote [-n|-i] <idVote|nomVote>" >&2
        return 1
    fi

    local vote_id
    vote_id=$(resolve_vote "$1" "$mode") || return 1

    local confirmation
    while true; do
        read -r -p "Confirmer vous la suppression du vote ? (o/n) : " confirmation || return 1
        case "$confirmation" in
            o|O)
              break
              ;;
            n|N)
              echo "Suppression annulé."
              return 0
              ;;
            *)
              echo "Vous devez répondre par o ou n."
              continue
              ;;
        esac
    done

    local deleted_at
    deleted_at=$(date +%s) || return 1

    local payload
    printf -v payload '%s|%s|%s|%s|%s' "1" "DELETE" "$vote_id" "$deleted_at" "$USER_ID"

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

    local delete_event
    delete_event="${payload}|${signature64}"

    # Vérifier la validité de l'événement dans le contexte actuel et l'enregistrer
    if ! accept_event "$delete_event"; then
        return 1
    fi

    echo "Suppression acceptée pour le vote :"
    echo "Identifiant du vote : $vote_id"
    echo "Identifiant de l'auteur : $USER_ID"
}

# Sélectionner le rapport par vote ou par identifiant cryptographique.
stat_vote() {
    case "${1-}" in
        -u)
            shift
            stat_user_votes "$@"
            ;;
        -i|-n)
            stat_single_vote "$@"
            ;;
        *)
            if [[ "${1-}" =~ ^[0-9a-f]{64}$ ]]; then
                stat_user_votes "$@"
            else
                stat_single_vote "$@"
            fi
            ;;
    esac
}

# Générer un PDF regroupant les résultats des votes créés par un utilisateur.
stat_user_votes() {
    if (( $# != 1 && $# != 3 )) || ! [[ "$1" =~ ^[0-9a-f]{64}$ ]]; then
        echo "Erreur : usage statvote [-u] <author_id> [debut fin]" >&2
        return 1
    fi

    local author_id="$1" period start="" end=""
    local period_label="Historique complet" suffix
    if (( $# == 3 )); then
        period=$(parse_period "$2" "$3") || return 1
        IFS='|' read -r start end <<< "$period"
        period_label="Du $2 au $3 inclus"
        suffix="${start}-TO-${end}"
    else
        suffix=$(date +%Y-%m-%d) || return 1
    fi

    # Sélectionner uniquement les votes non supprimés de cet auteur
    local votes
    votes=$(get_votes_by_author "$author_id") || return 1
    if [[ -z "$votes" ]]; then
        echo "Erreur : aucun vote non supprimé pour cet utilisateur." >&2
        return 1
    fi
    local -a vote_ids
    mapfile -t vote_ids <<< "$votes"

    local report_dir="$PROJECT_DIR/reports"
    mkdir -p -- "$report_dir" || return 1
    local output_file="$report_dir/statvote-user-${author_id}-${suffix}.pdf"

    # Récupérer les données et préparer une section LaTeX pour chaque vote
    local vote_id create vote_def status results section
    local -a sections=()
    for vote_id in "${vote_ids[@]}"; do
        create=$(get_create_event "$vote_id") || return 1
        vote_def=$(get_vote_definition "$vote_id") || return 1
        status=$(get_vote_status "$vote_id") || return 1
        if [[ -n "$start" ]]; then
            results=$(get_vote_results "$vote_id" "$start" "$end") || return 1
        else
            results=$(get_vote_results "$vote_id") || return 1
        fi
        section=$(write_vote_section "$create" "$vote_def" "$status" "$results" "$period_label") || return 1
        sections+=("$section")
    done

    local latex_content
    latex_content=$(write_author_latex "$author_id" "$period_label" "${sections[@]}") || return 1
    compile_report "$latex_content" "$output_file" || return 1
    echo "Rapport PDF généré avec succès :"
    echo "$output_file"
    return 0
}

stat_single_vote() {
    local search_mode="auto"

    case "${1-}" in
        -n)
            search_mode="name"
            shift
            ;;
        -i)
            search_mode="id"
            shift
            ;;
    esac

    if (( $# != 1 && $# != 3 )) || [[ -z "$1" ]]; then
        echo "Erreur : usage statvote [-n|-i|-u] <idVote|nomVote|author_id> [debut fin]" >&2
        return 1
    fi

    local vote_id
    vote_id=$(resolve_vote "$1" "$search_mode") || return 1

    # Récupérer et vérifier la période facultative
    local period start end
    local period_label="Historique complet"

    if (( $# == 3 )); then
        period=$(parse_period "$2" "$3") || return 1

        IFS='|' read -r start end <<< "$period"

        period_label="Du $2 au $3 inclus"
    fi

    # Récupérer les informations du vote
    local create vote_def status results

    create=$(get_create_event "$vote_id") || return 1

    vote_def=$(get_vote_definition "$vote_id") || return 1

    status=$(get_vote_status "$vote_id") || return 1

    # Calculer les résultats avec ou sans période
    if (( $# == 3 )); then
        results=$(get_vote_results "$vote_id" "$start" "$end") || return 1
    else
        results=$(get_vote_results "$vote_id") || return 1
    fi

    # Préparer le répertoire de destination
    local report_dir="$PROJECT_DIR/reports"
    mkdir -p -- "$report_dir" || return 1

    local output_file
    local now=$(date +%Y-%m-%d)

    if (( $# == 3 )); then
        output_file="$report_dir/statvote-${vote_id}-${start}-TO-${end}.pdf"
    else
        output_file="$report_dir/statvote-${vote_id}-${now}.pdf"
    fi

    # Générer le rapport
    local latex_content
    latex_content=$(write_vote_latex "$create" "$vote_def" "$status" "$results" "$period_label") || return 1
    compile_report "$latex_content" "$output_file" || return 1

    echo "Rapport PDF généré avec succès :"
    echo "$output_file"

    return 0
}

sys_vote() {
    if (( $# != 0 && $# != 2 )); then
        echo "Erreur: usage sysvote [debut fin]" >&2
        return 1
    fi

    # Récupérer et vérifier la période facultative
    local period start end
    local period_label="Historique complet"

    if (( $# == 2 )); then
        period=$(parse_period "$1" "$2") || return 1

        IFS='|' read -r start end <<< "$period"

        period_label="Du $1 au $2 inclus"
    fi

    # calculer l'activité système sur la période
    local stats
    if (( $# == 2 )); then
        stats=$(get_system_stats "$start" "$end") || return 1
    else
        stats=$(get_system_stats) || return 1
    fi

    # Préparer le répertoire de destination
    local report_dir="$PROJECT_DIR/reports"
    mkdir -p -- "$report_dir" || return 1

    local output_file now
    now=$(date +%Y-%m-%d) || return 1

    if (( $# == 2 )); then
        output_file="$report_dir/sysvote-${start}-TO-${end}.pdf"
    else
        output_file="$report_dir/sysvote-${now}.pdf"
    fi

    local latex_content
    latex_content=$(write_system_latex "$stats" "$period_label") || return 1
    compile_report "$latex_content" "$output_file" || return 1

    echo "Rapport PDF généré avec succès :"
    echo "$output_file"

    return 0
}

editvote() {
    local search_mode="auto"

    case "$1" in
      -n)
        search_mode="name"
        shift
        ;;
      -i)
        search_mode="id"
        shift
        ;;
    esac

    if (( $# != 1 )) || [[ -z "$1" ]]; then
        echo "Erreur : usage editvote [-n|-i] <idVote|nomVote>" >&2
        return 1
    fi

    local vote_id
    vote_id=$(resolve_vote "$1" "$search_mode") || return 1

    # Récupérer la définition actuelle du vote (CREATE ou dernier EDIT)
    local vote
    if ! vote=$(get_vote_definition "$vote_id"); then
        echo "Erreur : vote introuvable." >&2
        return 1
    fi

    local version type _ created_at author_id display_name64 name64 question64 mode expires options64
    IFS='|' read -r version type _ created_at author_id display_name64 name64 question64 mode expires options64 _ <<< "$vote"

    # Nom du vote
    local old_voteName new_voteName
    old_voteName=$(decode_field "$name64") || return 1
    read -r -p "Nouveau nom de vote [$old_voteName] : " new_voteName || return 1
    new_voteName="${new_voteName:-$old_voteName}"

    # Question
    local old_question new_question
    old_question=$(decode_field "$question64") || return 1
    read -r -p "Nouvelle question [$old_question] : " new_question || return 1
    new_question="${new_question:-$old_question}"

    # Mode et propositions
    local answer changeProp=0
    while true; do
        read -r -p "Modifier les propositions et le mode (o/n) [n] : " answer || return 1
        answer="${answer:-n}"

        case "$answer" in
            o|O)
                changeProp=1;
                break
                ;;
            n|N)
                changeProp=0;
                break
                ;;
            *) echo "Erreur : vous devez répondre par o ou n."
               ;;
        esac
    done

    if (( changeProp == 1 )); then
        while true; do
            read -r -p "Choix multiple (o/n) [o] : " answer || return 1
            answer="${answer:-o}"

            case "$answer" in
                o|O)
                    mode="multiple";
                    break
                    ;;
                n|N)
                    mode="single";
                    break
                    ;;
                *)
                  echo "Erreur : vous devez répondre par o ou n."
                  ;;
            esac
        done

        echo "Entrez au moins deux propositions."
        echo "Laissez vide pour terminer."
        local -a options=()

        while true; do
            local number=$(( ${#options[@]} + 1 ))
            read -r -p "Proposition $number : " answer || return 1

            if [[ -z "$answer" ]]; then
                if (( ${#options[@]} < 2 )); then
                    echo "Alerte : vous devez entrer au moins deux propositions pour formuler un vote."
                    continue
                fi
                break
            fi
            options+=("$answer")
        done

        options64=$(printf '%s\n' "${options[@]}" | base64 | tr -d '\n') || return 1
    fi

    # Identité affichée
    local new_displayName default
    local old_DisplayName=$(decode_field "$display_name64")
    if [[ -z "$old_DisplayName" ]]; then
        default="n"
    else
        default="o"
    fi
    while true; do
        read -r -p "Afficher votre nom d'utilisateur ? (o/n) [$default] : " answer || return 1
        answer="${answer:-$default}"

        case "$answer" in
            o|O)
                read -r -p "Nom d'auteur [$old_DisplayName] : " new_displayName || return 1
                new_displayName="${new_displayName:-$old_DisplayName}"
                break
                ;;
            n|N)
                new_displayName="";
                break
                ;;
            *)
              echo "Erreur : répondez par oui ou non (o/n)." ;;
        esac
    done

    # Date de fin
    local changeDate=0
    while true; do
        read -r -p "Modifier la date de fin (o/n) [n] : " answer || return 1
        answer="${answer:-n}"

        case "$answer" in
            o|O)
                changeDate=1;
                break
                ;;
            n|N)
                changeDate=0;
                break
                ;;
            *)
                echo "Erreur : vous devez répondre par o ou n." ;;
        esac
    done

    local now
    if (( changeDate == 1 )); then
        local end_date newExpires
        while true; do
            read -r -p "Nouvelle date de fin (AAAA-MM-JJ HH:MM) : " end_date || return 1

            if ! [[ "$end_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]]; then
                echo "Erreur : format de date incorrect." >&2
                continue
            fi

            if ! newExpires=$(date -d "$end_date" '+%s'); then
                echo "Erreur : date invalide."
                continue
            fi

            now=$(date +%s) || return 1
            if (( newExpires <= now )); then
                echo "Erreur : la date fournie doit être future."
                continue
            fi

            expires="$newExpires"
            break
        done
    fi

    local edited_at
    edited_at=$(date +%s) || return 1

    # RE encoder les champs modifiés en Base64
    name64=$(encode_field "$new_voteName") || return 1
    question64=$(encode_field "$new_question") || return 1
    display_name64=$(encode_field "$new_displayName") || return 1

    local payload
    printf -v payload '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' "1" "EDIT" "$vote_id" "$edited_at" "$USER_ID" "$display_name64" "$name64" "$question64" "$mode" "$expires" "$options64"

    # Signer le payload
    local operation_file signature_file signature64
    operation_file=$(mktemp) || return 1
    signature_file=$(mktemp) || {
        rm -rf -- "$operation_file"
        return 1
    }

    if ! printf '%s' "$payload" > "$operation_file"; then
        rm -rf -- "$operation_file" "$signature_file"
        return 1
    fi

    if ! sign_operation "$operation_file" "$signature_file"; then
        echo "Erreur : signature impossible." >&2
        rm -rf -- "$operation_file" "$signature_file"
        return 1
    fi

    if ! signature64=$(base64 < "$signature_file" | tr -d '\n'); then
        rm -rf -- "$operation_file" "$signature_file"
        return 1
    fi

    rm -f -- "$operation_file" "$signature_file"

    local event="${payload}|${signature64}"

    if ! accept_event "$event"; then
        return 1
    fi

    echo "Modification acceptée pour le vote :"
    echo "$vote_id"
}

lsvote() {
    if (( $# > 1 )); then
        echo "Erreur : usage lsvote [user|motif]." >&2
        return 1
    fi

    local motif="${1:-}"

    local votes
    if ! votes=$(get_all_vote_definitions); then
        echo "Erreur : impossible de récupérer les votes." >&2
        return 1
    fi

    if [[ -z "$votes" ]]; then
        echo "Aucun vote enregistré ou non supprimé."
        return 0
    fi

    local compteur=0
    local name question display_name
    local vote_id author_id display_name64 name64 question64

    while IFS='|' read -r _ _ vote_id _ author_id display_name64 name64 question64 _; do

        name=$(decode_field "$name64") || return 1
        question=$(decode_field "$question64") || return 1
        display_name=$(decode_field "$display_name64") || return 1

        if [[ -z "$motif" || "$author_id" == "$motif" ||"$display_name" == "$motif" || "$name" == *"$motif"* || "$question" == *"$motif"* ]]; then
            if ! catvote -i "$vote_id"; then
                return 1
            fi

            (( compteur += 1 ))
        fi

    done <<< "$votes"

    if (( compteur == 0 )); then
        echo "Aucun vote ne correspond à la recherche."
    else
        echo "$compteur vote(s) correspondant(s)."
    fi

    return 0
}
