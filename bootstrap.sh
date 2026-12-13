#!/bin/sh
# Set up a project to use an intent board, in one command.
#
#   ./bootstrap.sh <project-dir>
#       Install the client into the project: the scripts, the hook
#       configuration for Codex and Claude Code, the AGENTS.md section and the
#       .gitignore rule. One person does this once and commits the result.
#
#   ./bootstrap.sh <project-dir> --join <board-url> <room>
#       The same, and also write this checkout's .board.env. The room token is
#       asked for without echo, or taken from BOARD_TOKEN if that is set. It
#       is never taken from the command line, where it would land in shell
#       history. (Teammates who only have the project can run
#       `tools/board join <board-url> <room>` in it instead.)
#
# Safe to run again: it updates the scripts and its own section of the agent
# instructions, and leaves everything else that is already in place alone. It never commits, and it changes nothing outside
# <project-dir>.
set -eu

here=$(cd "$(dirname "$0")" && pwd -P)
usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

[ $# -ge 1 ] || usage
project=$(cd "$1" 2>/dev/null && pwd -P) || { echo "bootstrap: no such directory: $1" >&2; exit 1; }
shift
join_url= join_room=
if [ $# -gt 0 ]; then
  [ "$1" = "--join" ] && [ $# -eq 3 ] || usage
  join_url=$2 join_room=$3
fi

root=$(git -C "$project" rev-parse --show-toplevel 2>/dev/null) || {
  echo "bootstrap: $project is not inside a git repository" >&2; exit 1; }
[ "$root" = "$project" ] || { echo "bootstrap: give the repository's top directory: $root" >&2; exit 1; }
[ "$root" != "$here" ] || { echo "bootstrap: that is the intent-board repository itself" >&2; exit 1; }

say() { printf '  %-9s %s\n' "$1" "$2"; }
echo "Setting up $root"

# 1. The client scripts. These are always replaced, so running this again upgrades them.
mkdir -p "$root/tools"
for name in board board-hook.sh; do
  if [ -f "$root/tools/$name" ] && cmp -s "$here/tools/$name" "$root/tools/$name"; then
    say current "tools/$name"
  else
    [ -f "$root/tools/$name" ] && verb=updated || verb=added
    cp "$here/tools/$name" "$root/tools/$name"
    chmod +x "$root/tools/$name"
    say "$verb" "tools/$name"
  fi
done

# 2. Hook configuration. A file that does not exist is created. An existing
#    one is merged into: other hooks and settings in it are kept.
install_hooks() { # install_hooks <sample file> <path in project>
  sample=$1 target=$root/$2
  if [ ! -f "$target" ]; then
    mkdir -p "$(dirname "$target")"
    cp "$sample" "$target"
    say added "$2"
  elif command -v python3 >/dev/null 2>&1; then
    result=$(python3 - "$sample" "$target" <<'PY'
import json, sys
sample = json.load(open(sys.argv[1]))
try:
    target = json.load(open(sys.argv[2]))
except ValueError:
    print("invalid"); sys.exit(0)
hooks = target.setdefault("hooks", {})
changed = False
for event, groups in sample["hooks"].items():
    existing = hooks.setdefault(event, [])
    if "board-hook.sh" not in json.dumps(existing):
        existing.extend(groups)
        changed = True
if changed:
    with open(sys.argv[2], "w") as f:
        json.dump(target, f, indent=2)
        f.write("\n")
print("merged" if changed else "current")
PY
)
    if [ "$result" = invalid ]; then
      say SKIPPED "$2 is not valid JSON; add the hooks from $sample by hand"
    else
      say "$result" "$2"
    fi
  elif [ "$(grep -c 'board-hook.sh' "$target")" -ge 3 ]; then
    say current "$2"
  else
    say SKIPPED "$2 exists and python3 is not available to merge it; add the hooks from $sample by hand"
  fi
}
install_hooks "$here/samples/codex/.codex/hooks.json" .codex/hooks.json
install_hooks "$here/samples/claude/.claude/settings.json" .claude/settings.json

# 3. Instructions for the agents. Codex reads AGENTS.md and Claude Code reads
#    CLAUDE.md, so the section goes into both, unless one is a link to the other.
#    The section sits between two marker comments, and running this again
#    replaces what is between them with the current text. (A section added
#    before the markers existed is found by its heading instead.)
heading='## Team coordination: the intent board'
add_section() { # add_section <file in project>
  target=$root/$1
  if [ ! -f "$target" ]; then
    cp "$here/samples/AGENTS.snippet.md" "$target"
    say added "$1"
  elif grep -qF -e 'intent-board:start' -e "$heading" "$target"; then
    awk -v snippet="$here/samples/AGENTS.snippet.md" -v heading="$heading" '
      function emit(   line) { while ((getline line < snippet) > 0) print line; close(snippet) }
      /<!-- intent-board:start/ { emit(); marked = 1; next }
      /<!-- intent-board:end/   { marked = 0; next }
      marked { next }
      $0 == heading { emit(); legacy = 1; next }
      legacy && /^## / { legacy = 0 }
      legacy { next }
      { print }' "$target" > "$target.new"
    if cmp -s "$target" "$target.new"; then
      rm "$target.new"
      say current "$1"
    else
      mv "$target.new" "$target"
      say updated "$1"
    fi
  else
    printf '\n' >> "$target"
    cat "$here/samples/AGENTS.snippet.md" >> "$target"
    say extended "$1"
  fi
}
add_section AGENTS.md
if [ ! -e "$root/CLAUDE.md" ] && [ ! -L "$root/CLAUDE.md" ]; then
  ln -s AGENTS.md "$root/CLAUDE.md"
  say added "CLAUDE.md (link to AGENTS.md)"
elif [ "$(cd "$root" && readlink CLAUDE.md 2>/dev/null)" = AGENTS.md ]; then
  say current "CLAUDE.md (link to AGENTS.md)"
else
  add_section CLAUDE.md
fi

# 4. The file holding each person's token must never be committed.
if [ -f "$root/.gitignore" ] && grep -qxF '.board.env' "$root/.gitignore"; then
  say current ".gitignore"
else
  [ -f "$root/.gitignore" ] && [ -n "$(tail -c 1 "$root/.gitignore")" ] && printf '\n' >> "$root/.gitignore"
  echo '.board.env' >> "$root/.gitignore"
  say extended ".gitignore (.board.env)"
fi

# 5. Optionally join a board from this checkout.
if [ -n "$join_url" ]; then
  (cd "$root" && tools/board join "$join_url" "$join_room")
fi

cat <<NEXT

Done. Nothing was committed. Next:
  - Review and commit: tools/ .codex/ .claude/ AGENTS.md CLAUDE.md .gitignore
  - Each person joins from their own checkout:
        tools/board join <board-url> <room>
  - Codex loads the hooks once the project is trusted; Claude Code asks to
    approve them the first time.
NEXT
