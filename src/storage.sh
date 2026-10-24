#!/usr/bin/env bash

EVENTS_FILE="$PROJECT_DIR/data/events.log"

init_storage() {
  mkdir -p -- "$(dirname -- "$EVENTS_FILE")"
  touch -- "$EVENTS_FILE"
}

append_event() {
  local event="$1" # prend le premier paramètre passer a la fonction et le stock dans une variable temporaire
  printf '%s\n' "$event" >> "$EVENTS_FILE"
}