#!/bin/sh
# Simulates two people's agents against a local `wrangler dev` instance.
# Start the worker first:
#   cd worker && node_modules/.bin/wrangler dev --port 8799 --var BOARD_TOKEN:dev-token
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
room="sim-$$"
fail=0

check() { # check <description> <haystack> <needle>
  case "$2" in
    *"$3"*) echo "ok   $1" ;;
    *) echo "FAIL $1"; echo "     wanted: $3"; echo "     got:    $2"; fail=1 ;;
  esac
}
absent() {
  case "$2" in
    *"$3"*) echo "FAIL $1"; echo "     unwanted: $3"; fail=1 ;;
    *) echo "ok   $1" ;;
  esac
}

# Two clones of one project, one per person.
for person in alice bob; do
  mkdir -p "$work/$person/tools"
  cp "$here/tools/board-hook.sh" "$here/tools/board" "$work/$person/tools/"
  git -C "$work/$person" init -q
  git -C "$work/$person" config user.name "$person"
  git -C "$work/$person" config user.email "$person@example.invalid"
  git -C "$work/$person" commit -q --allow-empty -m init
  cat > "$work/$person/.board.env" <<EOF
BOARD_URL=http://127.0.0.1:8799
BOARD_TOKEN=dev-token
BOARD_ROOM=$room
EOF
done

hook() { # hook <person> <event> <session> <prompt>
  (cd "$work/$1" && printf '{"hook_event_name":"%s","session_id":"%s","cwd":"%s","prompt":"%s"}' \
    "$2" "$3" "$work/$1" "$4" | env -u BOARD_URL NO_PROXY=127.0.0.1 sh tools/board-hook.sh)
}

out=$(hook alice UserPromptSubmit s1 "add Google sign-in to the login page")
check "first person sees an empty board" "x${out}x" "xx"

echo "// wip" > "$work/alice/login.tsx"
out=$(hook bob UserPromptSubmit s2 "rewrite the login page with magic links")
check "second person sees the first person's intent" "$out" "alice [working now"
check "the intent text is shown" "$out" "add Google sign-in"
absent "a person does not see their own entry" "$out" "magic links"

out=$(hook alice Stop s1 "")
check "Stop prints nothing" "x${out}x" "xx"

out=$(hook bob UserPromptSubmit s2 "also add a logout button")
check "finished work shows uncommitted files" "$out" "changes not committed yet"
check "uncommitted file is listed" "$out" "login.tsx"

out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board list)
check "list shows both people" "$out" "bob [working now"
check "list marks the caller" "$out" "alice (you)"

out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board claim "pairing with bob on logout")
check "claim confirms" "$out" "claimed."

out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board done)
check "done releases entries" "$out" "released 2 entries"

code=$(curl -s -o /dev/null -w '%{http_code}' --noproxy '*' \
  -H "Authorization: Bearer wrong" "http://127.0.0.1:8799/r/$room/intents")
check "wrong token is refused" "$code" "401"

# Board unreachable: the hook must stay silent and succeed.
sed -i.bak 's/8799/8798/' "$work/bob/.board.env"
out=$(hook bob UserPromptSubmit s2 "anything"; echo "exit=$?")
check "unreachable board does not break the hook" "$out" "exit=0"

exit $fail
