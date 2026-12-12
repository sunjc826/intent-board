#!/bin/sh
# Hook for Codex and Claude Code (UserPromptSubmit and Stop).
# Forwards the hook's JSON payload to the intent board and prints the board's
# reply, which the harness adds to the agent's context.
# It never fails and never blocks: if the board is unreachable or not
# configured, the agent carries on as if this hook did not exist.

root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -f "$root/.board.env" ] && . "$root/.board.env"
[ -n "$BOARD_URL" ] && [ -n "$BOARD_TOKEN" ] && [ -n "$BOARD_ROOM" ] || exit 0
who=${BOARD_WHO:-$(git config user.name 2>/dev/null)}
who=${who:-$(id -un)}

# Files with uncommitted changes, so teammates can see what is in flight.
files=$(git -C "$root" status --porcelain 2>/dev/null | cut -c4- | head -n 40 | tr '\n' ',' | tr -d '\r"')

curl --silent --show-error --max-time 5 \
  --request POST "$BOARD_URL/r/$BOARD_ROOM/hook" \
  --header "Authorization: Bearer $BOARD_TOKEN" \
  --header "X-Board-Who: $who" \
  --header "X-Board-Files: $files" \
  --header "Content-Type: application/json" \
  --data-binary @- 2>/dev/null
exit 0
