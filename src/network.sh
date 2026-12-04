#!/usr/bin/env bash
NETWORK_PID=""
NETWORK_PORT="${VOTESHELL_PORT:-5000}"
NETWORK_BIND="${VOTESHELL_BIND:-127.0.0.1}"
PEERS_FILE="$PROJECT_DIR/data/peers.conf"

valid_port() {
    [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

valid_host() {
    [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1

    local -a parts
    IFS='.' read -r -a parts <<< "$1"

    local part
    for part in "${parts[@]}"; do
        (( part <= 255 )) || return 1
    done

    return 0
}

# envoyer une requête réseau
send_request() {
    local host="$1" port="$2" request="$3"
    valid_host "$host" || return 1
    valid_port "$port" || return 1
    printf '%s\n' "$request" | timeout 10s socat -t 5 - "TCP4:$host:$port,connect-timeout=2" || return 1 # évite qu'une instance qui ne répond pas soit bloquante
    return 0
}

# démarrer le serveur tcp
start_network() {
    command -v socat >/dev/null || return 1
    valid_port "$NETWORK_PORT" || return 1
    valid_host "$NETWORK_BIND" || return 1
    # EXEC lance un programme dont stdin/stdout sont reliés au socket.
    (cd -- "$PROJECT_DIR" && exec socat "TCP4-LISTEN:$NETWORK_PORT,bind=$NETWORK_BIND,reuseaddr,fork,max-children=8" 'EXEC:bash src/peer_handler.sh') \
        </dev/null >> "$PROJECT_DIR/data/network.log" 2>&1 &
    NETWORK_PID=$!
    sleep 0.1 # laisse le temps au serveur de démarrer

    # vérifie si le serveur a correctement démarré
    if ! kill -0 "$NETWORK_PID" 2>/dev/null; then
        # Récupérer le code de retour du processus terminé pour que le noyau le retire de la table des processus
        wait "$NETWORK_PID" 2>/dev/null
        NETWORK_PID=""
        return 1
    fi

    return 0
}

# Arrêter le serveur TCP
stop_network() {
    if [[ -n "$NETWORK_PID" ]]; then
        kill "$NETWORK_PID" 2>/dev/null
        wait "$NETWORK_PID" 2>/dev/null
        NETWORK_PID=""
    fi

    return 0
}

# Télécharge et vérifie le journal complet depuis un pair dans un sous-shell
fetch_journal() (
    local host="$1" port="$2" destination="$3" temp_dir
    local magic version type size hash extra actual

    temp_dir=$(mktemp -d) || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT

    # Détecter une erreur réseau même si head -c réussit en fin de flux
    set -o pipefail

    # Limiter la réception à 1 Mio (1048576) + 256 octets d'en-tête + 1 '\n'
    send_request "$host" "$port" 'VOTESHELL|1|GET_JOURNAL' | head -c 1048833 > "$temp_dir/response" || return 1

    # Séparer la 1re ligne (en-tête de 256 caractères max) du reste (contenu du journal)
    {
        IFS='|' read -r -n 256 magic version type size hash extra || return 1
        [[ "$magic" == VOTESHELL && "$version" == 1 && "$type" == JOURNAL && -z "$extra" ]] || return 1
        [[ "$size" =~ ^(0|[1-9][0-9]{0,6})$ && "$hash" =~ ^[0-9a-f]{64}$ ]] || return 1
        (( size <= 1048576 )) || return 1
        cat > "$temp_dir/journal" || return 1
    } < "$temp_dir/response"

    # Vérifier que la taille réelle et l'empreinte SHA-256 correspondent à l'en-tête
    actual=$(wc -c < "$temp_dir/journal") || return 1
    (( actual == size )) || return 1

    actual=$(sha256sum -- "$temp_dir/journal") || return 1
    actual=${actual%% *}
    [[ "$actual" == "$hash" ]] || return 1

    cp -- "$temp_dir/journal" "$destination" || return 1

    return 0
)

# Synchronise le journal local avec l'ensemble des pairs listés dans PEERS_FILE
sync_peers() (
    if (( $# != 0 )); then
        echo "Erreur: cette fonction ne prend aucun argument." >&2
        return 1
    fi

    if [[ ! -f "$PEERS_FILE" ]]; then
        echo "Aucun pair configuré."
        return 0
    fi

    local temp_dir host port
    local total=0 success=0

    temp_dir=$(mktemp -d) || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT

    echo "Récupération des journaux distants..."

    while IFS='|' read -r host port || [[ -n "$host" ]]; do
        [[ -n "$host" && "$host" != \#* ]] || continue

        (( total += 1 ))

        # Récupérer le journal distant
        if ! fetch_journal "$host" "$port" "$temp_dir/remote.log"; then
            echo "[ERREUR] $host:$port - Pair inaccessible ou transfert invalide." >&2
            continue
        fi

        # Fusionner le journal reçu
        if merge_journal "$temp_dir/remote.log" > /dev/null; then
            echo "[OK] $host:$port - Journal synchronisé."
            (( success += 1 ))
        else
            echo "[ERREUR] $host:$port - Fusion impossible." >&2
        fi

    done < "$PEERS_FILE"

    echo "Synchronisation : $success/$total pair(s)."

    (( success == total ))
)

SYNC_PID=""
# Lance la synchronisation périodique avec les pairs en arrière-plan
start_sync() {
    # Mémoriser le PID du processus principal pour s'arrêter automatiquement s'il disparaît
    local parent_pid="$BASHPID"

    (
        # Tant que le shell principal est actif, synchroniser toutes les 3 secondes
        while kill -0 "$parent_pid" 2>/dev/null; do
            sync_peers
            sleep 30
        done
    ) </dev/null >> "$PROJECT_DIR/data/network.log" 2>&1 &

    # Enregistrer le PID de la boucle d'arrière-plan pour pouvoir l'arrêter proprement
    SYNC_PID=$!

    return 0
}

# Arrête la boucle de synchronisation en arrière-plan
stop_sync() {
    if [[ -n "$SYNC_PID" ]]; then
        kill "$SYNC_PID" 2>/dev/null
        # Récupérer le code de retour pour éviter un processus zombie
        wait "$SYNC_PID" 2>/dev/null
        SYNC_PID=""
    fi

    return 0
}

# Envoyer un journal complet et attendre la confirmation du pair
push_journal() (
    local host="$1" port="$2" journal="$3"
    local size hash response

    valid_host "$host" || return 1
    valid_port "$port" || return 1

    # Calculer la taille et l'empreinte du journal
    size=$(wc -c < "$journal") || return 1
    (( size <= 1048576 )) || return 1
    hash=$(sha256sum -- "$journal") || return 1
    hash=${hash%% *}

    set -o pipefail

    # Envoyer l'en-tête puis le journal sur la même connexion
    response=$(
        {
            printf 'VOTESHELL|1|PUSH_JOURNAL|%s|%s\n' "$size" "$hash" && cat -- "$journal"
        } | timeout 35s socat -t 30 - "TCP4:$host:$port,connect-timeout=2"
    ) || return 1

    # Vérifier que le pair a accepté le journal
    if [[ "$response" == 'VOTESHELL|1|OK' ]]; then
        return 0
    fi

    return 1
)

# Diffuser une copie cohérente du journal à tous les pairs
broadcast_journal() (
    if (( "$#" != 0 )); then
        echo "Erreur: cette fonction ne prend aucun argument." >&2
        return 1
    fi

    if [[ ! -f "$PEERS_FILE" ]]; then
        echo "Aucun pair configuré."
        return 0
    fi

    local temp_dir lock_fd host port
    local total=0 success=0

    temp_dir=$(mktemp -d) || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT

    # Verrouiller le journal uniquement pendant sa copie
    exec {lock_fd}> "$EVENTS_FILE.lock" || return 1
    flock -s -w 3 "$lock_fd" || return 1

    cp -- "$EVENTS_FILE" "$temp_dir/events.log" || return 1

    exec {lock_fd}>&-

    echo "Diffusion du journal local..."

    # Envoyer la copie du journal à chaque pair
    while IFS='|' read -r host port || [[ -n "$host" ]]; do
        [[ -n "$host" && "$host" != \#* ]] || continue

        (( total += 1 ))

        if push_journal "$host" "$port" "$temp_dir/events.log"; then
            echo "[OK] $host:$port - Journal accepté."
            (( success += 1 ))
        else
            echo "[ERREUR] $host:$port - Diffusion impossible." >&2
        fi

    done < "$PEERS_FILE"

    echo "Diffusion : $success/$total pair(s)."

    (( success == total ))
)