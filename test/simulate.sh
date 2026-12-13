#!/bin/sh
# Simulates two people's agents against a local `wrangler dev` instance.
# Start the worker first:
#   cd worker && node_modules/.bin/wrangler dev --port 8799 --var ADMIN_TOKEN:dev-admin-token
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

url=http://127.0.0.1:8799
admin() { BOARD_URL=$url BOARD_ADMIN_TOKEN=dev-admin-token NO_PROXY=127.0.0.1 sh "$here/tools/board-admin" "$@"; }
status() { # status <token> <path> [curl args]: print the HTTP status
  t=$1; p=$2; shift 2
  curl -s -o /dev/null -w '%{http_code}' --noproxy '*' -H "Authorization: Bearer $t" "$@" "$url$p"
}

out=$(admin create "$room")
check "admin creates a room" "$out" "created room $room"
token=$(printf '%s\n' "$out" | sed -n 's/^token: //p')
other=$(admin create "$room-other" | sed -n 's/^token: //p')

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
BOARD_TOKEN=$token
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

check "wrong token is refused" "$(status wrong-token-000 "/r/$room/intents")" "401"
check "another room's token is refused" "$(status "$other" "/r/$room/intents")" "401"
check "a room that does not exist looks the same" "$(status "$token" "/r/$room-nope/intents")" "401"
check "a room token cannot administer" "$(status "$token" "/r/$room" -X PUT)" "401"
check "a client cannot claim to be admin" "$(status wrong-token-000 "/r/$room/intents" -H 'X-Board-Admin: 1')" "401"
check "the admin token can read any room" "$(status dev-admin-token "/r/$room/intents")" "200"

out=$(admin rotate "$room")
check "admin rotates a room token" "$out" "rotated the token of room $room"
check "the old token stops working" "$(status "$token" "/r/$room/intents")" "401"
new=$(printf '%s\n' "$out" | sed -n 's/^token: //p')
out=$(curl -s --noproxy '*' -H "Authorization: Bearer $new" "$url/r/$room/intents")
check "the new token works and entries survive rotation" "$out" "bob [working now"

out=$(curl -s --noproxy '*' -H "Authorization: Bearer $new" -H 'Accept: application/json' "$url/r/$room/intents")
check "the JSON view lists entries" "$out" '"who":"bob"'
check "the dashboard page needs no token" "$(curl -s -o /dev/null -w '%{http_code}' --noproxy '*' "$url/dashboard")" "200"
check "the dashboard page holds no data" "$(curl -s --noproxy '*' "$url/dashboard" | grep -c 'bob' || true)" "0"

check "admin deletes a room" "$(admin delete "$room")" "deleted room $room"
check "a deleted room refuses its token" "$(status "$new" "/r/$room/intents")" "401"
admin delete "$room-other" > /dev/null

# Failures must be visible on stderr, exit 1, and put nothing on stdout.
bad=$(cd "$work/bob" && printf 'not json' | NO_PROXY=127.0.0.1 sh tools/board-hook.sh 2>&1 >/dev/null && echo "exit=0" || echo "exit=$?")
check "a deleted room is reported to the user" "$bad" "refused the request (HTTP 401: unauthorized)"
check "a refused request exits 1" "$bad" "exit=1"
out=$(hook bob UserPromptSubmit s2 "anything" 2>/dev/null || true)
check "a refused request prints nothing for the agent" "x${out}x" "xx"

fresh=$(admin create "$room-fresh" | sed -n 's/^token: //p')
code=$(printf 'not json' | curl -s -o /dev/null -w '%{http_code}' --noproxy '*' -X POST \
  -H "Authorization: Bearer $fresh" -H 'X-Board-Who: bob' --data-binary @- "$url/r/$room-fresh/hook")
check "a malformed payload gets 400" "$code" "400"
code=$(printf 'null' | curl -s -o /dev/null -w '%{http_code}' --noproxy '*' -X POST \
  -H "Authorization: Bearer $fresh" -H 'X-Board-Who: bob' --data-binary @- "$url/r/$room-fresh/hook")
check "a null payload gets 400" "$code" "400"
admin delete "$room-fresh" > /dev/null

sed -i.bak 's/8799/8798/' "$work/bob/.board.env"
bad=$(hook bob UserPromptSubmit s2 "anything" 2>&1 >/dev/null && echo "exit=0" || echo "exit=$?")
check "an unreachable board is reported to the user" "$bad" "could not reach the board"
check "an unreachable board exits 1" "$bad" "exit=1"

rm "$work/bob/.board.env"
out=$(hook bob UserPromptSubmit s2 "anything" 2>&1 && echo "exit=0" || echo "exit=$?")
check "a checkout that has not joined stays silent" "$out" "exit=0"
absent "a checkout that has not joined prints no warning" "$out" "intent-board"

exit $fail
