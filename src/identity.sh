IDENTITY_DIR="$PROJECT_DIR/data/identity"
PRIVATE_KEY="$IDENTITY_DIR/private.pem"
PUBLIC_KEY="$IDENTITY_DIR/public.pem"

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

  # Extraction de la clé publique
  if ! [[ -f "$PUBLIC_KEY" ]]; then
    if ! openssl pkey -in "$PRIVATE_KEY" -pubout -out "$PUBLIC_KEY"; then
      echo "Erreur : Impossible de dériver la clé publique à partir de la clé privée." >&2
      return 1
    fi
  else
    echo "Info: Clé publique déjà créée."
  fi

  # Clé publique en lecture seule pour les autres
  chmod 644 -- "$PUBLIC_KEY" || return 1

  # Calcul de l'USER_ID
  local hash_result
  hash_result=$(sha256sum -- "$PUBLIC_KEY") || return 1
  USER_ID=$(printf '%s' "$hash_result" | cut -d ' ' -f 1)

  echo "Votre identifiant : $USER_ID"
}
