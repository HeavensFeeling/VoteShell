#!/usr/bin/env bash

EVENTS_FILE="$PROJECT_DIR/data/events.log"

init_storage() {
    mkdir -p -- "$(dirname -- "$EVENTS_FILE")" || return 1
    touch -- "$EVENTS_FILE" "$PEERS_FILE" || return 1
}

append_event() {
  local event="$1"
  local journal="${2:-$EVENTS_FILE}"

  if [[ -z "$event" ]]; then
    echo "Erreur : événement vide." >&2
    return 1
  fi

  if [[ ! -f "$journal" ]]; then
    echo "Erreur : journal inexistant : $journal" >&2
    return 1
  fi

  printf '%s\n' "$event" >> "$journal"
}

clear_journal() (
    if (( "$#" != 0 )); then
        echo "Erreur: cette fonction ne prend aucun argument." >&2
        return 1
    fi

    local confirmation lock_fd

    echo "Attention : tous les événements locaux seront supprimés."

    read -r -p "Confirmer la suppression (o/n) [n] : " confirmation || return 1

    if [[ "$confirmation" != "o" && "$confirmation" != "O" ]]; then
        echo "Suppression annulée."
        return 0
    fi

    # Verrouiller le journal avant de le vider
    exec {lock_fd}> "$EVENTS_FILE.lock" || return 1
    flock -x "$lock_fd" || return 1

    if ! > "$EVENTS_FILE"; then
        echo "Erreur : impossible de vider le journal." >&2
        return 1
    fi

    echo "Journal local vidé avec succès."
    return 0
)