#!/usr/bin/env bash

EVENTS_FILE="$PROJECT_DIR/data/events.log"

init_storage() {
  mkdir -p -- "$(dirname -- "$EVENTS_FILE")"
  touch -- "$EVENTS_FILE"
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