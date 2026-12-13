#!/bin/sh
# Checks bootstrap.sh against throwaway repositories. Needs no running board.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail=0
check() { # check <description> <command...>: passes when the command succeeds
  d=$1; shift
  if "$@" >/dev/null 2>&1; then echo "ok   $d"; else echo "FAIL $d"; fail=1; fi
}
count() { grep -c "$1" "$2" || true; }

# A fresh project.
git init -q "$work/fresh"
"$here/bootstrap.sh" "$work/fresh" > "$work/out1"
cd "$work/fresh"
check "scripts are installed and executable" test -x tools/board -a -x tools/board-hook.sh
check "Codex hooks are installed" grep -q SessionEnd .codex/hooks.json
check "Claude Code hooks are installed" grep -q UserPromptSubmit .claude/settings.json
check "AGENTS.md has the section" grep -q 'Team coordination: the intent board' AGENTS.md
check "CLAUDE.md links to AGENTS.md" test "$(readlink CLAUDE.md)" = AGENTS.md
check ".board.env is ignored" git check-ignore -q .board.env
check "nothing was committed" test -z "$(git log --oneline 2>/dev/null)"

# Running it again changes nothing.
cp -R "$work/fresh" "$work/before"
"$here/bootstrap.sh" "$work/fresh" > "$work/out2"
check "a second run reports everything current" test "$(grep -c current "$work/out2")" -eq 7
check "a second run changes no file" diff -r -x .git "$work/before" "$work/fresh"

# A project that already has its own agent files and hooks.
git init -q "$work/existing"
cd "$work/existing"
mkdir .claude
echo '# Our rules' > AGENTS.md
echo '# Claude rules' > CLAUDE.md
echo 'node_modules/' > .gitignore
cat > .claude/settings.json <<'JSON'
{"permissions": {"allow": ["Bash(npm test)"]},
 "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo mine"}]}]}}
JSON
"$here/bootstrap.sh" "$work/existing" > "$work/out3"
check "existing AGENTS.md content is kept" grep -q '# Our rules' AGENTS.md
check "a separate CLAUDE.md gets the section too" grep -q 'Team coordination' CLAUDE.md
check "a separate CLAUDE.md keeps its content" grep -q '# Claude rules' CLAUDE.md
check "existing .gitignore lines are kept" grep -qx 'node_modules/' .gitignore
check "the project's own hook is kept" grep -q 'echo mine' .claude/settings.json
check "the project's other settings are kept" grep -q 'npm test' .claude/settings.json
check "the board hooks are merged in" test "$(count board-hook.sh .claude/settings.json)" -eq 3
"$here/bootstrap.sh" "$work/existing" > /dev/null
check "merging twice adds nothing" test "$(count board-hook.sh .claude/settings.json)" -eq 3
check "the section is not added twice" test "$(count 'Team coordination' AGENTS.md)" -eq 1

# Upgrading the instructions: the board's section is replaced, the rest is kept.
cd "$work/existing"
sed -i.bak 's/tools\/board list/OUTDATED TEXT/' AGENTS.md && rm AGENTS.md.bak
echo '## Our own later section' >> AGENTS.md
"$here/bootstrap.sh" "$work/existing" > "$work/out4"
check "an outdated section is reported as updated" grep -q 'updated   AGENTS.md' "$work/out4"
check "the outdated text is gone" sh -c "! grep -q 'OUTDATED TEXT' AGENTS.md"
check "content before the section is kept" grep -q '# Our rules' AGENTS.md
check "content after the section is kept" grep -q '## Our own later section' AGENTS.md
check "the section is still there once" test "$(count 'Team coordination' AGENTS.md)" -eq 1
# A section from before the markers existed is found by its heading.
printf '# Old project\n\n## Team coordination: the intent board\n\nold wording\n\n## Something else\nkeep me\n' > CLAUDE.md
"$here/bootstrap.sh" "$work/existing" > /dev/null
check "an unmarked old section is replaced" sh -c "! grep -q 'old wording' CLAUDE.md"
check "what follows an unmarked old section is kept" grep -q 'keep me' CLAUDE.md
check "the replacement carries the markers" grep -q 'intent-board:start' CLAUDE.md

# Refusals.
mkdir "$work/plain"
check "a directory that is not a repository is refused" sh -c "! '$here/bootstrap.sh' '$work/plain'"
mkdir "$work/fresh/sub"
check "a subdirectory of a repository is refused" sh -c "! '$here/bootstrap.sh' '$work/fresh/sub'"
check "the intent-board repository itself is refused" sh -c "! '$here/bootstrap.sh' '$here'"

# Joining: the token comes from the environment or a prompt, never an argument.
cd "$work/fresh"
out=$(BOARD_TOKEN=test-token-123 tools/board join http://127.0.0.1:1 demo 2>&1 || true)
check "join writes .board.env" grep -qx 'BOARD_ROOM=demo' .board.env
check ".board.env is private" test "$(ls -l .board.env | cut -c1-10)" = "-rw-------"
check "join reports a board it cannot reach" sh -c "printf '%s' '$out' | grep -q 'did not accept'"
check "join without a token or a terminal is refused" sh -c "! tools/board join http://127.0.0.1:1 demo < /dev/null"
check "join refuses a bad room name" sh -c "! BOARD_TOKEN=x tools/board join http://127.0.0.1:1 'bad room'"

# The prompt must not show the token, even when it is sent the instant the
# prompt appears. Needs expect; skipped where that is not installed.
if command -v expect >/dev/null 2>&1; then
  rm -f .board.env
  shown=$(env -u BOARD_TOKEN TOK=typed-token-456 expect -c '
    set timeout 20
    spawn tools/board join http://127.0.0.1:1 demo
    expect "input is hidden"
    send -- "$env(TOK)\r"
    expect eof' 2>&1 || true)
  check "the prompt takes a typed token" grep -qx 'BOARD_TOKEN=typed-token-456' .board.env
  check "the typed token is not echoed" sh -c "! printf '%s' '$shown' | grep -q typed-token-456"
else
  echo "skip the prompt checks (expect is not installed)"
fi

# A project set up without the .gitignore rule: join ignores the file locally.
git init -q "$work/bare"
mkdir "$work/bare/tools"
cp "$here/tools/board" "$work/bare/tools/"
cd "$work/bare"
BOARD_TOKEN=test-token-123 tools/board join http://127.0.0.1:1 demo > /dev/null 2>&1 || true
check "join makes git ignore .board.env by itself" git check-ignore -q .board.env
check "it does so without touching a tracked file" test ! -e .gitignore
check "the token file does not show up as untracked" sh -c "! git status --porcelain | grep -q board.env"

exit $fail
