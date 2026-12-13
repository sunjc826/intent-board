#!/bin/sh
# Hook for Codex and Claude Code (UserPromptSubmit, Stop and SessionEnd).
# Forwards the hook's JSON payload to the intent board and prints the board's
# reply, which the harness adds to the agent's context.
# It never blocks the prompt. If the board cannot be reached or refuses the
# request, it prints one line on stderr and exits 1, which both harnesses show
# to the user as a non-blocking hook error. That keeps "the board is down"
# from looking like "nobody else is working".
# A checkout with no .board.env has not joined a board; the hook stays silent.

# This copy is installed in one repository and works only there. It reads
# its settings and the git state it reports from the repository that contains
# this file, and refuses to run when called from anywhere else, so it can
# never report on another folder of this machine. Settings come from that
# repository's .board.env alone, not from the environment.
self=$(cd "$(dirname "$0")" 2>/dev/null && pwd -P)
root=$(git -C "${self:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null)
here=$(git rev-parse --show-toplevel 2>/dev/null)
if [ -z "$root" ] || [ "$root" != "$here" ]; then
  echo "intent-board: this copy belongs to ${root:-no repository} and only runs from inside it" >&2
  exit 1
fi
unset BOARD_URL BOARD_TOKEN BOARD_ROOM BOARD_WHO
[ -f "$root/.board.env" ] && . "$root/.board.env"
[ -n "$BOARD_URL" ] && [ -n "$BOARD_TOKEN" ] && [ -n "$BOARD_ROOM" ] || exit 0
who=${BOARD_WHO:-$(git -C "$root" config user.name 2>/dev/null)}
who=${who:-$(id -un)}

# State of this checkout that teammates cannot see on the remote yet:
# uncommitted changes, commits that are not on the upstream tracking branch (hash,
# subject and message body, separated by the ASCII record separator), the
# files those commits change, and where that tracking branch was at the last
# fetch (it may itself be behind the remote).
# An opaque id for this working copy, so the board keeps one git state per
# checkout however many sessions use it. It is a checksum of the path; the
# path itself is not sent.
checkout=$(printf '%s' "$root" | cksum | cut -d' ' -f1)
# Only changes to files git already tracks count as uncommitted work. Files
# git does not track are sent separately, for information: a stray temporary
# file cannot be told apart from a new source file, so it must not count.
files=$(git -C "$root" status --porcelain --untracked-files=no 2>/dev/null | cut -c4- | head -n 40 | tr -d '\r"')
untracked=$(git -C "$root" status --porcelain 2>/dev/null | sed -n 's/^?? //p' | head -n 10 | tr -d '\r"')
branch=$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null)
upstream=$(git -C "$root" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)
if [ -n "$upstream" ]; then
  commits=$(git -C "$root" log --format='%x1e%h %s%n%b' -n 20 "$upstream..HEAD" 2>/dev/null | head -c 20000)
  commit_files=$(git -C "$root" diff --name-only "$upstream...HEAD" 2>/dev/null | head -n 40)
  base="$upstream $(git -C "$root" log -1 --format='%h %s' "$upstream" 2>/dev/null)"
else
  # No upstream: report the commits that are on no remote branch at all.
  commits=$(git -C "$root" log --format='%x1e%h %s%n%b' -n 20 HEAD --not --remotes 2>/dev/null | head -c 20000)
  commit_files=$(git -C "$root" log --format= --name-only -n 20 HEAD --not --remotes 2>/dev/null | sort -u | head -n 40)
  base="$(git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null) has no upstream branch"
fi

reply=$(curl --silent --show-error --max-time 5 \
  --write-out '\n%{http_code}' \
  --header "Authorization: Bearer $BOARD_TOKEN" \
  --header "X-Board-Who: $who" \
  --form 'body=<-' \
  --form-string "checkout=$checkout" \
  --form-string "files=$files" \
  --form-string "untracked=$untracked" \
  --form-string "branch=$branch" \
  --form-string "commits=$commits" \
  --form-string "commit_files=$commit_files" \
  --form-string "base=$base" \
  "$BOARD_URL/r/$BOARD_ROOM/hook" 2>&1) || {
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
