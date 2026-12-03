#!/usr/bin/env bash
# Une connexion TCP = une requête
PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
source "$PROJECT_DIR/src/storage.sh" # pour accès a EVENTS_FILE

# Recevoir, vérifier et fusionner un journal distant
receive_journal() (
    local magic version type size hash extra actual temp_dir

    # Extraire et vérifier les champs de l'en-tête
    IFS='|' read -r magic version type size hash extra <<< "$1"

    [[ "$magic" == VOTESHELL && "$version" == 1 && "$type" == PUSH_JOURNAL && -z "$extra" ]] || return 1

    [[ "$size" =~ ^(0|[1-9][0-9]{0,6})$ && "$hash" =~ ^[0-9a-f]{64}$ ]] || return 1

    (( size <= 1048576 )) || return 1

    temp_dir=$(mktemp -d) || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT

    # Lire exactement le nombre d'octets annoncé
    timeout 10s head -c "$size" > "$temp_dir/remote.log" || return 1

    # Vérifier la taille du journal reçu
    actual=$(wc -c < "$temp_dir/remote.log") || return 1
    (( actual == size )) || return 1

    # Vérifier son empreinte SHA-256
    actual=$(sha256sum -- "$temp_dir/remote.log") || return 1
    [[ "${actual%% *}" == "$hash" ]] || return 1

    # Charger les modules nécessaires à la fusion
    local module
    for module in identity state vote validation engine replay sync; do
        source "$PROJECT_DIR/src/$module.sh" || return 1
    done

    # Fusionner le journal sans polluer la réponse réseau
    merge_journal "$temp_dir/remote.log" >&2
)

export LC_ALL=C
# on limite le temps accordé a la connexion ainsi que la taille des données reçu
IFS= read -r -t 3 -n 128 request || exit 1
case "$request" in
    'VOTESHELL|1|HELLO')
        printf '%s\n' 'VOTESHELL|1|OK'
        ;;
    'VOTESHELL|1|GET_JOURNAL')
        temp_dir=$(mktemp -d) || exit 1
        trap 'rm -rf -- "$temp_dir"' EXIT
        snapshot="$temp_dir/events.log"
        # même fichier de verrou que dans accept_event()
        exec {lock_fd}> "$EVENTS_FILE.lock" || exit 1
        flock -s -w 2 "$lock_fd" || exit 1
        [[ -f "$EVENTS_FILE" ]] || exit 1
        cp -- "$EVENTS_FILE" "$snapshot" || exit 1
        # libère le verrou
        exec {lock_fd}>&-
        size=$(wc -c < "$snapshot") || exit 1
        if (( size > 1024 * 1024 )); then
            echo "Erreur : le journal dépasse la taille maximale de 1 Mio." >&2
            exit 1
        fi
        hash=$(sha256sum -- "$snapshot") || exit 1
        hash=${hash%% *} # supprime le chemin du fichier a côté du hash
        printf 'VOTESHELL|1|JOURNAL|%s|%s\n' "$size" "$hash"
        cat -- "$snapshot"
        ;;
    'VOTESHELL|1|PUSH_JOURNAL|'*)
        if receive_journal "$request"; then
            printf '%s\n' 'VOTESHELL|1|OK'
        else
            printf '%s\n' 'VOTESHELL|1|ERROR|MERGE_FAILED'
        fi
        ;;
    *)
        printf '%s\n' 'VOTESHELL|1|ERROR|UNKNOWN_REQUEST'
        ;;
esac