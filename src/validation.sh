#!/usr/bin/env bash

verify_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"
    local version type

    IFS='|' read -r version type _ <<< "$event"

    case "$type" in
        CREATE)
            verify_create_event "$event"
            ;;
        CLOSE)
            verify_close_event "$event" "$journal"
            ;;
        REPLY | UPDATE_REPLY)
            verify_reply_event "$event" "$journal"
            ;;
        DELETE)
            verify_delete_event "$event" "$journal"
            ;;
        *)
            echo "Erreur : type d'événement inconnu." >&2
            return 1
            ;;
    esac
}

verify_create_event() {
  local event="$1"

  # Vérifier qu'un événement a été fourni
  if [[ -z "$event" ]]; then
      echo "Erreur : événement vide." >&2
      return 1
  fi

  # Vérifier le nombre de champs
  local separators="${event//[^|]/}"

  if [[ ${#separators} -ne 12 ]]; then
      echo "Erreur : format d'événement invalide." >&2
      return 1
  fi

  # Extraire les champs de l'événement CREATE
  local version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64

  IFS='|' read -r  version type vote_id created_at author_id display_name64 name64 question64 mode expires options64 public_key64 signature64 <<< "$event"

  # Vérifier la version et le type
  if [[ "$version" != "1" || "$type" != "CREATE" ]]; then
      echo "Erreur : type d'événement non pris en charge." >&2
      return 1
  fi

  # Vérifier les champs obligatoires
  if [[ -z "$vote_id" || -z "$created_at" || -z "$author_id" || -z "$name64" || -z "$question64" || -z "$mode" || -z "$expires" || -z "$options64" || -z "$public_key64" || -z "$signature64" ]]; then
      echo "Erreur : champs obligatoires manquants." >&2
      return 1
  fi

  # Vérifier les champs numériques et le mode de vote
  if [[ ! "$created_at" =~ ^[0-9]+$ || ! "$expires" =~ ^[0-9]+$ ]]; then
      echo "Erreur : dates invalides." >&2
      return 1
  fi

  # Cohérence temporelle intrinsèque
  if (( expires <= created_at )); then
      echo "Erreur : la date d'expiration doit être postérieure à la création." >&2
      return 1
  fi

  if [[ "$mode" != "single" && "$mode" != "multiple" ]]; then
      echo "Erreur : mode de vote invalide." >&2
      return 1
  fi

  # Récupérer les données exactes ayant été signées
  local payload="${event%|*}"

  # Créer un répertoire temporaire privé
  local temp_dir
  temp_dir=$(mktemp -d) || {
      echo "Erreur : création du dossier temporaire." >&2
      return 1
  }

  local operation_file="$temp_dir/operation"
  local signature_file="$temp_dir/signature"
  local public_key_file="$temp_dir/public.pem"

  # Écrire les données signées sans retour à la ligne
  if ! printf '%s' "$payload" > "$operation_file"; then
      echo "Erreur : écriture de l'opération." >&2
      rm -rf -- "$temp_dir"
      return 1
  fi

  # Décoder la signature directement dans un fichier binaire
  if ! printf '%s' "$signature64" | base64 --decode > "$signature_file"; then
      echo "Erreur : signature Base64 invalide." >&2
      rm -rf -- "$temp_dir"
      return 1
  fi

  # Décoder la clé publique directement dans un fichier
  if ! printf '%s' "$public_key64" | base64 --decode > "$public_key_file"; then
      echo "Erreur : clé publique Base64 invalide." >&2
      rm -rf -- "$temp_dir"
      return 1
  fi

  # Recalculer l'identifiant à partir de la clé publique
  local hash_result calculated_id

  if ! hash_result=$(sha256sum -- "$public_key_file"); then
      echo "Erreur : calcul de l'identifiant impossible." >&2
      rm -rf -- "$temp_dir"
      return 1
  fi

  calculated_id="${hash_result%% *}"

  # Vérifier que l'identifiant correspond à la clé publique
  if [[ "$calculated_id" != "$author_id" ]]; then
      echo "Erreur : identifiant et clé publique incohérents pour $vote_id." >&2
      rm -rf -- "$temp_dir"
      return 1
  fi

  # Vérifier la signature cryptographique de l'opération
  if ! verify_operation "$operation_file"  "$signature_file" "$public_key_file"; then
      echo "Erreur : signature invalide pour le vote $vote_id." >&2
      rm -rf -- "$temp_dir"
      return 1
  fi

  # Supprimer les fichiers temporaires
  rm -rf -- "$temp_dir"

  return 0
}


verify_close_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"

    # Vérifier que l'événement existe
    if [[ -z "$event" ]]; then
        echo "Erreur : événement CLOSE vide." >&2
        return 1
    fi

    # Vérifier le nombre de champs
    local separators="${event//[^|]/}"

    if [[ ${#separators} -ne 5 ]]; then
        echo "Erreur : format CLOSE invalide." >&2
        return 1
    fi

    # Extraire les champs
    local version type vote_id closed_at author_idClose signature64

    IFS='|' read -r version type vote_id closed_at author_idClose signature64 <<< "$event"

    # Vérifier la version et le type
    if [[ "$version" != "1" || "$type" != "CLOSE" ]]; then
        echo "Erreur : type ou version invalide." >&2
        return 1
    fi

    # Vérifier les champs obligatoires
    if [[ -z "$vote_id" || -z "$closed_at" || -z "$author_idClose" || -z "$signature64" ]]; then
        echo "Erreur : champs CLOSE manquants." >&2
        return 1
    fi

    # Vérifier le format de la date
    if [[ ! "$closed_at" =~ ^[0-9]+$ ]]; then
        echo "Erreur : date de fermeture invalide." >&2
        return 1
    fi

    # Retrouver l'événement CREATE
    local create

    if ! create=$(awk -F '|' -v id="$vote_id" '
        $1 == "1" && $2 == "CREATE" && $3 == id {
            print $0
            found = 1
            exit
        }

        END {
            if (!found) {
              exit 1
            }
        }
    ' "$journal"); then
        echo "Erreur : CREATE introuvable pour $vote_id." >&2
        return 1
    fi

    # Vérifier le CREATE
    if ! verify_create_event "$create"; then
        echo "Erreur : CREATE non authentique." >&2
        return 1
    fi

    # Récupérer l'auteur et la clé publique du CREATE
    local create_version create_type create_id created_at
    local author_idCreate display_name64 name64 question64
    local mode expires options64 public_key64 create_signature64

    IFS='|' read -r create_version create_type create_id created_at author_idCreate display_name64 name64 question64 mode expires options64 public_key64 create_signature64 <<< "$create"

    # Vérifier que CLOSE annonce le même auteur que CREATE
    if [[ "$author_idClose" != "$author_idCreate" ]]; then
        echo "Erreur : le CLOSE annonce un autre auteur." >&2
        return 1
    fi

    # Vérifier que la fermeture a eu lieu pendant la durée de vie du vote
    if (( closed_at < created_at || closed_at >= expires )); then
        echo "Erreur : date de fermeture incohérente avec la durée du vote." >&2
        return 1
    fi

    # Préparer les fichiers temporaires
    local payload="${event%|*}"
    local temp_dir

    temp_dir=$(mktemp -d) || return 1

    local operation_file="$temp_dir/operation"
    local signature_file="$temp_dir/signature"
    local public_key_file="$temp_dir/public.pem"

    # écrire exactement le contenu signé
    if ! printf '%s' "$payload" > "$operation_file"; then
        echo "Erreur : écriture du payload." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Décoder la signature CLOSE
    if ! printf '%s' "$signature64" | base64 --decode > "$signature_file"; then
        echo "Erreur : signature Base64 invalide." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Décoder la clé publique provenant du CREATE
    if ! printf '%s' "$public_key64" |
         base64 --decode > "$public_key_file"; then
        echo "Erreur : clé publique Base64 invalide." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Vérifier la signature CLOSE avec la clé du CREATE
    if ! verify_operation "$operation_file" "$signature_file" "$public_key_file"; then
        echo "Erreur : signature CLOSE invalide pour $vote_id." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Nettoyage
    rm -rf -- "$temp_dir"

    return 0
}

verify_delete_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"

    # Vérifier que l'événement existe
    if [[ -z "$event" ]]; then
        echo "Erreur : événement DELETE vide." >&2
        return 1
    fi

    # Vérifier le nombre de champs (6 champs = 5 séparateurs)
    local separators="${event//[^|]/}"
    if [[ ${#separators} -ne 5 ]]; then
        echo "Erreur : format DELETE invalide." >&2
        return 1
    fi

    # Extraire les champs
    local version type vote_id deleted_at author_idDelete signature64
    IFS='|' read -r version type vote_id deleted_at author_idDelete signature64 <<< "$event"

    # Vérifier la version et le type
    if [[ "$version" != "1" || "$type" != "DELETE" ]]; then
        echo "Erreur : type ou version invalide." >&2
        return 1
    fi

    # Vérifier les champs obligatoires
    if [[ -z "$vote_id" || -z "$deleted_at" || -z "$author_idDelete" || -z "$signature64" ]]; then
        echo "Erreur : champs DELETE manquants." >&2
        return 1
    fi

    # Vérifier le format de la date
    if [[ ! "$deleted_at" =~ ^[0-9]+$ ]]; then
        echo "Erreur : date de suppression invalide." >&2
        return 1
    fi

    # Retrouver l'événement CREATE
    local create
    if ! create=$(awk -F '|' -v id="$vote_id" '
        $1 == "1" && $2 == "CREATE" && $3 == id {
            print $0
            found = 1
            exit
        }
        END {
            if (!found) {
                exit 1
            }
        }
    ' "$journal"); then
        echo "Erreur : CREATE introuvable pour $vote_id." >&2
        return 1
    fi

    # Vérifier le CREATE
    if ! verify_create_event "$create"; then
        echo "Erreur : CREATE non authentique." >&2
        return 1
    fi

    # Récupérer l'auteur et la clé publique du CREATE
    local create_version create_type create_id created_at
    local author_idCreate display_name64 name64 question64
    local mode expires options64 public_key64 create_signature64
    IFS='|' read -r create_version create_type create_id created_at author_idCreate display_name64 name64 question64 mode expires options64 public_key64 create_signature64 <<< "$create"

    # Vérifier que DELETE annonce le même auteur que CREATE
    if [[ "$author_idDelete" != "$author_idCreate" ]]; then
        echo "Erreur : seul l'auteur du vote peut le supprimer." >&2
        return 1
    fi

    # Vérifier que la suppression n'est pas antérieure à la création
    # (contrairement à CLOSE on autorise la suppression même si le vote est expiré)
    if (( deleted_at < created_at )); then
        echo "Erreur : date de suppression antérieure à la création du vote." >&2
        return 1
    fi

    # Préparer les fichiers temporaires
    local payload="${event%|*}"
    local temp_dir
    temp_dir=$(mktemp -d) || return 1

    local operation_file="$temp_dir/operation"
    local signature_file="$temp_dir/signature"
    local public_key_file="$temp_dir/public.pem"

    # Écrire exactement le contenu signé
    if ! printf '%s' "$payload" > "$operation_file"; then
        echo "Erreur : écriture du payload." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Décoder la signature DELETE
    if ! printf '%s' "$signature64" | base64 --decode > "$signature_file"; then
        echo "Erreur : signature Base64 invalide." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Décoder la clé publique provenant du CREATE
    if ! printf '%s' "$public_key64" | base64 --decode > "$public_key_file"; then
        echo "Erreur : clé publique Base64 invalide." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Vérifier la signature DELETE avec la clé du CREATE
    if ! verify_operation "$operation_file" "$signature_file" "$public_key_file"; then
        echo "Erreur : signature DELETE invalide pour $vote_id." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Nettoyage
    rm -rf -- "$temp_dir"

    return 0
}

verify_reply_event() {
    local event="$1"
    local journal="${2:-$EVENTS_FILE}"

    # Vérifier qu'un événement a été fourni
    if [[ -z "$event" ]]; then
        echo "Erreur : événement vide." >&2
        return 1
    fi

    # Vérifier le nombre de champs
    local separators="${event//[^|]/}"

    if [[ ${#separators} -ne 7 ]]; then
        echo "Erreur : format d'événement invalide." >&2
        return 1
    fi

    local version type vote_id created_at voter_id choices public_key64 signature64
    IFS='|' read -r version type vote_id created_at voter_id choices public_key64 signature64 <<< "$event"

    # Vérifier la version et le type
    if [[ "$version" != "1" || ("$type" != "REPLY" && "$type" != "UPDATE_REPLY") ]]; then
        echo "Erreur : type d'événement non pris en charge." >&2
        return 1
    fi

    # Vérifier les champs obligatoires
    if [[ -z "$vote_id" || -z "$created_at" || -z "$voter_id" || -z "$choices" || -z "$public_key64" || -z "$signature64" ]]; then
        echo "Erreur : champs obligatoires manquants." >&2
        return 1
    fi

    # Vérifier les champs numériques et le mode de vote
    if [[ ! "$created_at" =~ ^[0-9]+$ ]]; then
        echo "Erreur : date invalide." >&2
        return 1
    fi

    # Retrouver l'événement CREATE
    local create

    if ! create=$(awk -F '|' -v id="$vote_id" '
        $1 == "1" && $2 == "CREATE" && $3 == id {
            print $0
            found = 1
            exit
        }

        END {
            if (!found) {
              exit 1
            }
        }
    ' "$journal"); then
        echo "Erreur : CREATE introuvable pour $vote_id." >&2
        return 1
    fi

    # Vérifier le CREATE
    if ! verify_create_event "$create"; then
        echo "Erreur : CREATE non authentique." >&2
        return 1
    fi

    # Extraire mode et options64
    local create_version create_type create_id create_created_at
    local author_idCreate display_name64 name64 question64
    local mode expires options64 create_public_key64 create_signature64

    IFS='|' read -r create_version create_type create_id create_created_at author_idCreate display_name64 name64 question64 mode expires options64 create_public_key64 create_signature64 <<< "$create"

    # Empêcher de voter avant la création du sondage
    if (( created_at < create_created_at )); then
        echo "Erreur : impossible de voter avant la création du sondage." >&2
        return 1
    fi

    # Décoder les options et les ranger dans un tableau options
    local -a options
    mapfile -t options < <(decode_field "$options64")
    local nbOptions="${#options[@]}"

    if [[ ! "$choices" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]]; then
        echo "Erreur : format des choix invalide." >&2
        return 1
    fi

    local -a choicesTableau=()
    IFS=',' read -r -a choicesTableau <<< "$choices"

    # Vérifier que les options choisies sont cohérentes
    if ! validate_choices "$mode" "$nbOptions" "${choicesTableau[@]}"; then
        return 1
    fi

    # Préparer les fichiers temporaires
    local payload="${event%|*}"
    local temp_dir

    temp_dir=$(mktemp -d) || return 1

    local operation_file="$temp_dir/operation"
    local signature_file="$temp_dir/signature"
    local public_key_file="$temp_dir/public.pem"

    # écrire exactement le contenu signé
    if ! printf '%s' "$payload" > "$operation_file"; then
        echo "Erreur : écriture du payload." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Décoder la signature REPLY
    if ! printf '%s' "$signature64" | base64 --decode > "$signature_file"; then
        echo "Erreur : signature Base64 invalide." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Décoder la clé publique du votant
    if ! printf '%s' "$public_key64" | base64 --decode > "$public_key_file"; then
        echo "Erreur : clé publique Base64 invalide." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # recalculer l'identifiant a partir de la clé publique
    local hash_result calculated_id
    if ! hash_result=$(sha256sum -- "$public_key_file"); then
        echo "Erreur : calcul de l'identifiant impossible." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    calculated_id="${hash_result%% *}"

    if [[ "$calculated_id" != "$voter_id" ]]; then
        echo "Erreur : identifiant et clé publique incohérents pour $vote_id." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Vérifier la signature REPLY avec la clé publique du votant
    if ! verify_operation "$operation_file" "$signature_file" "$public_key_file"; then
        echo "Erreur : signature $type invalide pour $vote_id." >&2
        rm -rf -- "$temp_dir"
        return 1
    fi

    # Nettoyage
    rm -rf -- "$temp_dir"

    return 0
}