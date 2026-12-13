#!/bin/sh
# Hook for Codex and Claude Code (UserPromptSubmit and Stop).
# Forwards the hook's JSON payload to the intent board and prints the board's
# reply, which the harness adds to the agent's context.
# It never blocks the prompt. If the board cannot be reached or refuses the
# request, it prints one line on stderr and exits 1, which both harnesses show
# to the user as a non-blocking hook error. That keeps "the board is down"
# from looking like "nobody else is working".
# A checkout with no .board.env has not joined a board; the hook stays silent.

root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -f "$root/.board.env" ] && . "$root/.board.env"
[ -n "$BOARD_URL" ] && [ -n "$BOARD_TOKEN" ] && [ -n "$BOARD_ROOM" ] || exit 0
who=${BOARD_WHO:-$(git config user.name 2>/dev/null)}
who=${who:-$(id -un)}

# Files with uncommitted changes, so teammates can see what is in flight.
files=$(git -C "$root" status --porcelain 2>/dev/null | cut -c4- | head -n 40 | tr '\n' ',' | tr -d '\r"')

reply=$(curl --silent --show-error --max-time 5 \
  --write-out '\n%{http_code}' \
  --request POST "$BOARD_URL/r/$BOARD_ROOM/hook" \
  --header "Authorization: Bearer $BOARD_TOKEN" \
  --header "X-Board-Who: $who" \
  --header "X-Board-Files: $files" \
  --header "Content-Type: application/json" \
  --data-binary @- 2>&1) || {
  echo "intent-board: could not reach the board at $BOARD_URL; teammates' work is not being checked" >&2
  exit 1
}

status=$(printf '%s\n' "$reply" | tail -n 1)
body=$(printf '%s\n' "$reply" | sed '$d')
if [ "$status" != 200 ]; then
  reason=$(printf '%s\n' "$body" | head -n 1 | cut -c1-120)
  echo "intent-board: the board refused the request (HTTP $status: $reason); teammates' work is not being checked" >&2
  exit 1
fi
[ -n "$body" ] && printf '%s\n' "$body"
exit 0
