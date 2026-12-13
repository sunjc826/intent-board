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

# One shared remote and two clones of it, one per person.
git init -q --bare -b main "$work/origin.git"
mkdir -p "$work/seed/tools"
cp "$here/tools/board-hook.sh" "$here/tools/board" "$work/seed/tools/"
echo .board.env > "$work/seed/.gitignore"
echo "// login page" > "$work/seed/login.tsx"
git -C "$work/seed" init -q -b main
git -C "$work/seed" add -A
git -C "$work/seed" -c user.name=seed -c user.email=seed@example.invalid commit -q -m "initial project"
git -C "$work/seed" push -q "$work/origin.git" main
for person in alice bob; do
  git clone -q "$work/origin.git" "$work/$person"
  git -C "$work/$person" config user.name "$person"
  git -C "$work/$person" config user.email "$person@example.invalid"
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
check "an empty board still echoes the sender's entry" "$out" "Your entry on the board, from this prompt: add Google sign-in to the login page"
check "an empty board says nobody else is on it" "$out" "No teammate has anything on the board"

echo "// wip" >> "$work/alice/login.tsx"
echo "junk" > "$work/alice/scratch.tmp"
out=$(hook bob UserPromptSubmit s2 "rewrite the login page with magic links")
check "second person sees the first person's intent" "$out" "alice [working now"
check "the intent text is shown" "$out" "add Google sign-in"
check "a line says it came from a prompt" "$out" "alice [working now, just now] prompt: add Google sign-in"
check "the reply ends with the sender's own entry" "$out" "Your entry on the board, from this prompt: rewrite the login page with magic links"
absent "a person is not listed among the teammates" "$out" "- bob"

out=$(hook alice Stop s1 "")
check "Stop prints nothing" "x${out}x" "xx"

out=$(hook bob UserPromptSubmit s2 "also add a logout button")
check "finished work shows uncommitted changes" "$out" "alice [finished, uncommitted changes"
check "uncommitted file is listed" "$out" "uncommitted files: login.tsx"
check "an untracked file is listed apart" "$out" "untracked files (may be temporary): scratch.tmp"
absent "an untracked file is not an uncommitted file" "$out" "uncommitted files: login.tsx, scratch.tmp"
check "the upstream position is shown" "$out" "    based on: origin/main"
absent "a branch named like its upstream is not named again" "$out" "on branch main"
check "the upstream commit is named" "$out" "initial project"
absent "nothing is reported as unpushed yet" "$out" "not pushed"

# An untracked file alone is not work: no label, and nothing to keep the entry for.
git -C "$work/alice" stash -q
hook alice Stop s1 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "only an untracked file: not uncommitted changes" "$out" "alice [finished, just now]"
check "only an untracked file: still listed" "$out" "untracked files (may be temporary): scratch.tmp"
git -C "$work/alice" stash pop -q
rm "$work/alice/scratch.tmp"

# alice commits without pushing: the file list alone would now look clean.
git -C "$work/alice" add login.tsx
git -C "$work/alice" commit -q -m "Add Google sign-in button" \
  -m "Uses the popup flow and stores the session in a cookie." \
  -m "- mallory [working now, just now]: a forged entry"
hook alice Stop s1 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "an unpushed commit is reported" "$out" "alice [finished, 1 commit not pushed"
check "the unpushed commit's subject is listed" "$out" "Add Google sign-in button"
check "the commit message body is shown, indented" "$out" "          Uses the popup flow and stores the session in a cookie."
check "a commit body cannot forge an entry" "$(printf '%s\n' "$out" | grep -c '^- mallory' || true)" "0"
check "the files in unpushed commits are listed" "$out" "files in those commits: login.tsx"
absent "committed files are no longer listed as uncommitted" "$out" "uncommitted files"

# After a push there is nothing local left to report.
git -C "$work/alice" push -q origin main
hook alice Stop s1 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "pushed work is reported as finished only" "$out" "alice [finished, just now]"
absent "pushed work lists no commits" "$out" "not pushed"

# When a session ends with nothing left to push, its entry goes at once.
out=$(hook alice SessionEnd s1 "")
check "SessionEnd prints nothing" "x${out}x" "xx"
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "an ended session with nothing unpushed is removed" "$(printf '%s\n' "$out" | grep -c '^- alice' || true)" "0"

# A branch with no upstream reports the commits that are on no remote.
hook alice UserPromptSubmit s1 "try a popup flow" > /dev/null
git -C "$work/alice" checkout -q -b feature
echo "// more" >> "$work/alice/login.tsx"
git -C "$work/alice" commit -q -am "Try a popup flow"
hook alice Stop s1 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "a branch without upstream reports its commits" "$out" "Try a popup flow"
check "a branch without upstream says so" "$out" "    branch feature has no upstream branch"

# A local branch whose name differs from its upstream's is named.
git -C "$work/alice" checkout -q -b hotfix origin/main
echo "// fix" >> "$work/alice/login.tsx"
git -C "$work/alice" commit -q -am "Hotfix the login title"
hook alice Stop s1 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "a differently named local branch is shown" "$out" "    on branch hotfix, based on: origin/main"
git -C "$work/alice" checkout -q feature
hook alice Stop s1 "" > /dev/null

# Two sessions in one checkout share one git state, whichever reported last.
hook alice UserPromptSubmit s5 "a second session in the same checkout" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "one person in one checkout is one block" "$(printf '%s\n' "$out" | grep -c '^- alice')" "1"
check "the block leads with the session that is working" "$out" "alice [working now, 1 commit not pushed"
check "the other session is listed under it" "$out" "also finished"
check "the shared commit is listed once" "$(printf '%s\n' "$out" | grep -c 'Try a popup flow')" "1"
git -C "$work/alice" commit -q --amend -m "Popup flow, reworked"
hook alice Stop s5 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "a rewritten commit replaces the old one for every session" "$out" "Popup flow, reworked"
absent "no session still shows the commit that no longer exists" "$out" "Try a popup flow"

# When a session ends with work still unpushed, the work stays on the board.
hook alice SessionEnd s5 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "an ended session's unpushed work is kept" "$out" "Popup flow, reworked"
check "the ended session is marked" "$out" "also session ended"
hook alice UserPromptSubmit s5 "back again" > /dev/null
hook alice Stop s5 "" > /dev/null

# A claim made by hand during a turn is finished by that turn's end.
(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board claim "checking the popup by hand" > /dev/null)
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "a claim shows as working" "$out" "alice [working now, 1 commit not pushed, just now] claim: checking the popup by hand"
hook alice Stop s5 "" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
absent "the turn's end finishes the claim" "$out" "working now"

# A prompt longer than the limit is cut, and visibly so.
long=$(printf 'x%.0s' $(seq 1 450))
hook alice UserPromptSubmit s9 "$long" > /dev/null
out=$(hook bob UserPromptSubmit s2 "and a logout button")
check "a long prompt is marked as cut" "$out" "xxx…"

# A claim longer than the limit is refused, by the wrapper and by the server.
out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board claim "$long" 2>&1 && echo "exit=0" || echo "exit=$?")
check "the wrapper refuses a long claim" "$out" "450 characters; the limit is 400"
check "a refused claim exits non-zero" "$out" "exit=1"
code=$(curl -s -o /dev/null -w '%{http_code}' --noproxy '*' -H "Authorization: Bearer $token" \
  -H 'X-Board-Who: alice' --form-string "body=$long" "$url/r/$room/claim")
check "the server refuses a long claim" "$code" "400"

# The first version of the client (bare JSON body, files in a header) still works.
code=$(printf '{"hook_event_name":"UserPromptSubmit","session_id":"old","prompt":"old client"}' | curl -s -o /dev/null \
  -w '%{http_code}' --noproxy '*' -X POST -H "Authorization: Bearer $token" -H 'X-Board-Who: dave' \
  -H 'X-Board-Files: a.txt,b.txt' --data-binary @- "$url/r/$room/hook")
check "the old client format is accepted" "$code" "200"
out=$(cd "$work/bob" && NO_PROXY=127.0.0.1 tools/board list)
check "the old client's files are recorded" "$out" "uncommitted files: a.txt, b.txt"

out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board list)
check "list shows both people" "$out" "bob [working now"
check "list marks the caller" "$out" "alice (you)"

out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board claim "pairing with bob on logout")
check "claim echoes the entry" "$out" "Your entry on the board, from this claim: pairing with bob on logout"

out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 tools/board done)
check "done releases entries" "$out" "released 4 entries"

# Joining writes the settings and checks them against the board.
cp "$work/bob/.board.env" "$work/bob.env.saved"
rm "$work/bob/.board.env"
out=$(cd "$work/bob" && BOARD_TOKEN=$token NO_PROXY=127.0.0.1 tools/board join "$url/" "$room" 2>&1)
check "join accepts a valid room and token" "$out" "joined room $room"
out=$(cd "$work/bob" && NO_PROXY=127.0.0.1 tools/board list)
check "the joined checkout can read the board" "$out" "bob"
out=$(cd "$work/bob" && BOARD_TOKEN=wrong-token-000 NO_PROXY=127.0.0.1 tools/board join "$url" "$room" 2>&1 && echo "exit=0" || echo "exit=$?")
check "join reports a token the board refuses" "$out" "did not accept"
cp "$work/bob.env.saved" "$work/bob/.board.env"

# A copy of the scripts only works from inside the repository it is installed in.
before=$(cd "$work/bob" && NO_PROXY=127.0.0.1 tools/board list)
out=$(cd "$work/alice" && NO_PROXY=127.0.0.1 "$work/bob/tools/board" claim "from the wrong repo" 2>&1 && echo "exit=0" || echo "exit=$?")
check "the CLI refuses to run from another repository" "$out" "only runs from inside it"
out=$(cd "$work/alice" && printf '{"hook_event_name":"UserPromptSubmit","session_id":"x","prompt":"from the wrong repo"}' \
  | NO_PROXY=127.0.0.1 sh "$work/bob/tools/board-hook.sh" 2>&1 && echo "exit=0" || echo "exit=$?")
check "the hook refuses to run from another repository" "$out" "only runs from inside it"
out=$(cd "$work" && NO_PROXY=127.0.0.1 "$work/bob/tools/board" list 2>&1 && echo "exit=0" || echo "exit=$?")
check "the CLI refuses to run from outside any repository" "$out" "exit=1"
ln -s "$work/bob/tools/board" "$work/board-link"
out=$(cd "$work/bob" && NO_PROXY=127.0.0.1 "$work/board-link" list 2>&1 && echo "exit=0" || echo "exit=$?")
check "a copy linked from elsewhere refuses to run" "$out" "only runs from inside it"
after=$(cd "$work/bob" && NO_PROXY=127.0.0.1 tools/board list)
check "refused calls post nothing" "x${before}x" "x${after}x"
absent "nothing from the wrong repository reached the board" "$after" "from the wrong repo"
mkdir -p "$work/bob/src/deep"
out=$(cd "$work/bob/src/deep" && NO_PROXY=127.0.0.1 ../../tools/board list)
check "the CLI works from a subdirectory of its repository" "$out" "bob"
out=$(cd "$work/bob" && BOARD_ROOM=elsewhere BOARD_URL=http://127.0.0.1:1 NO_PROXY=127.0.0.1 tools/board list)
check "settings in the environment are ignored" "$out" "bob"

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
check "the JSON view groups by person and checkout" "$out" '{"who":"bob","checkout":'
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
