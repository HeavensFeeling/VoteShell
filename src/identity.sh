IDENTITY_DIR="$PROJECT_DIR/data/identity"
PRIVATE_KEY="$IDENTITY_DIR/private.pem"
PUBLIC_KEY="$IDENTITY_DIR/public.pem"
USER_ID=""

init_identity() {
  if ! command -v openssl &>/dev/null; then
      echo "Erreur : OpenSSL est requis." >&2
      return 1
  fi

  # Crée le répertoire identité
  if ! mkdir -p -- "$IDENTITY_DIR"; then
    echo "Erreur : Impossible de créer le répertoire pour stocker l'identité." >&2
    return 1
  fi

  chmod 700 -- "$IDENTITY_DIR" || return 1

  # Génération de la clé privée
  if ! [[ -f "$PRIVATE_KEY" ]]; then
    echo "Création de votre identité..."

    if ! ( umask 077 && openssl genpkey -algorithm Ed25519 -out "$PRIVATE_KEY" ); then
      echo "Erreur : Impossible de générer la clé privée." >&2
      return 1
    fi
  else
    echo "Info: Clé privée déjà créée."
  fi

  # Sécurisation de la clé privée
  chmod 600 -- "$PRIVATE_KEY" || return 1

  # Extraire la clé publique à partir de la clé privée pour garantir que les deux correspondent (utile si la clé privé change)
  if ! openssl pkey -in "$PRIVATE_KEY" -pubout -out "$PUBLIC_KEY"; then
      echo "Erreur : extraction de la clé publique impossible." >&2
      return 1
  fi

  # Clé publique en lecture seule pour les autres
  chmod 644 -- "$PUBLIC_KEY" || return 1

  # Calcul de l'USER_ID
  local hash_result
  hash_result=$(sha256sum -- "$PUBLIC_KEY") || return 1
  USER_ID=$(printf '%s' "$hash_result" | cut -d ' ' -f 1)

  echo "Votre identifiant : $USER_ID"
}

sign_operation() {
  local operation_file="$1"
  local signature_file="$2"

  if [[ -z "$operation_file" ]] || [[ -z "$signature_file" ]]; then
    echo "Erreur : vous devez préciser l'opération à signer ainsi que le fichier de destination qui contiendra la signature." >&2
    return 1
  fi

  if ! [[ -f "$operation_file" ]]; then
    echo "Erreur : le fichier à signer '$operation_file' n'existe pas." >&2
    return 1
  fi

  if ! [[ -f "$PRIVATE_KEY" ]]; then
    echo "Erreur : impossible de signer l'opération car la clé privée est manquante." >&2
    return 1
  fi

  if [[ -z "$USER_ID" || ! -f "$PUBLIC_KEY" ]]; then
      echo "Erreur : identité non initialisée." >&2
      return 1
  fi

  if ! openssl pkeyutl -sign -rawin -inkey "$PRIVATE_KEY" -in "$operation_file" -out "$signature_file"; then
    echo "Erreur : échec lors de la signature de l'opération." >&2
    return 1
  fi

  return 0
}

verify_operation() {
  local operation_file="$1"
  local signature_file="$2"
  local public_key_file="$3"

  if [[ -z "$operation_file" ]] || [[ -z "$signature_file" ]] || [[ -z "$public_key_file" ]]; then
    echo "Erreur : vous devez préciser l'opération à vérifier, ainsi que sa signature et la clé publique." >&2
    return 1
  fi

  if ! [[ -f "$operation_file" ]]; then
    echo "Erreur : le fichier à vérifier '$operation_file' n'existe pas." >&2
    return 1
  fi

  if ! [[ -f "$signature_file" ]]; then
    echo "Erreur : la signature '$signature_file' n'existe pas." >&2
    return 1
  fi

  if ! [[ -f "$public_key_file" ]]; then
    echo "Erreur : impossible de vérifier l'opération car la clé publique '$public_key_file' est manquante." >&2
    return 1
  fi

  if ! openssl pkeyutl -verify -rawin -pubin -inkey "$public_key_file" -in "$operation_file" -sigfile "$signature_file" &>/dev/null; then
    echo "Erreur : la vérification de la signature a échoué." >&2
    return 1
  fi

  return 0
}