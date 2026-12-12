# intent-board

A small shared board for teams where every person drives their own coding
agent (OpenAI Codex, Claude Code, or anything that can run `curl`) against the
same repository.

Git tells you about a conflict after two agents have both finished. This board
tells each agent what the others are doing *before* it starts:

1. When a person submits a prompt, a hook posts it to the board as that
   person's current intent.
2. The board replies with what everyone else's agent is working on, and the
   harness adds that reply to the agent's context.
3. If the new request overlaps with someone else's work, the agent stops and
   tells its user. Otherwise it carries on.
4. When the agent finishes a turn, the entry is marked finished and lists the
   files that still have uncommitted changes.

Nobody installs anything. The server is one Cloudflare Worker; the client is a
shell script that calls `curl`, committed to the team's own repository.

## What an agent sees

```
[intent-board] What your user's teammates' agents are doing right now:
- alice [working now, 2m ago]: add Google sign-in to the login page
    files: src/auth/session.ts, src/pages/login.tsx
- bob [finished, changes not committed yet, 14m ago]: move the score table to its own module
    files: src/db/schema.ts
Before you edit anything, compare the request you just received with the list above.
...
```

## Deploy the board (one person, once)

Needs a Cloudflare account; the free plan is enough.

```bash
cd worker
pnpm install
node_modules/.bin/wrangler login
node_modules/.bin/wrangler secret put BOARD_TOKEN   # any long random string; this is the team's shared token
node_modules/.bin/wrangler deploy
```

pnpm may report that it ignored the build scripts of `esbuild` and `workerd`.
Wrangler ran without them when this was tested; approve them or not as you
prefer.

`wrangler deploy` prints the URL. Share the URL and the token with the team
privately. Anyone holding the token can read and write every room on your
deployment.

## Add it to a project (one person, once per repository)

Copy these into the team's repository and commit them:

| From this repository | To the project | For |
|---|---|---|
| `tools/board-hook.sh`, `tools/board` | `tools/` | everyone |
| `samples/codex/.codex/hooks.json` | `.codex/hooks.json` | Codex |
| `samples/claude/.claude/settings.json` | `.claude/settings.json` (merge the `hooks` key if the file exists) | Claude Code |
| `samples/AGENTS.snippet.md` | append to `AGENTS.md` | agents without hooks, and as a reminder for the rest |

Add `.board.env` to the project's `.gitignore`.

## Join (each person)

Copy `samples/board.env.example` to `.board.env` in the project root and fill
in the URL, token and room. That is all; the next prompt is announced.

- **Codex** only loads a project's `.codex/hooks.json` once the project is
  trusted (`codex --trust`, or accept the trust prompt).
- **Claude Code** asks to approve project hooks the first time.
- The `tools/board` command, when an agent runs it itself, needs network
  access from the agent's shell (in Codex:
  `[sandbox_workspace_write] network_access = true`).

Status: the hook script and the server are tested end to end with simulated
hook payloads (`test/simulate.sh`). The hook wiring has not yet been confirmed
inside a live Codex or Claude Code session; send one prompt and run
`tools/board list` to check that your entry appears.

## Use it by hand

```bash
tools/board list
tools/board claim "rewriting the leaderboard query"
tools/board done
```

## What is sent

The hook sends the harness's hook payload to your board: the prompt text, the
session id, the working directory and transcript path. The board keeps the
first 400 characters of the prompt, your name, and the names of files with
uncommitted changes; it discards the rest. Teammates see what it keeps, so do
not paste secrets into prompts while the hook is on.

Entries expire by themselves: 45 minutes for work in progress with no new
prompt, 4 hours for finished work that still has uncommitted files, 10
minutes for finished work with a clean tree.

## API

All requests need `Authorization: Bearer <token>`. `<room>` is any name made
of letters, digits, `-` and `_`. Responses are plain text.

| Request | Purpose |
|---|---|
| `GET /r/<room>/intents` | Everyone's entries. |
| `POST /r/<room>/hook` | Body: a `UserPromptSubmit` or `Stop` hook payload. Headers: `X-Board-Who`, optional `X-Board-Files` (comma-separated). Replies with the other people's entries. |
| `POST /r/<room>/claim` | Body: a one-line description. Same headers. |
| `DELETE /r/<room>/intents` | Remove the entries of `X-Board-Who`. |

## Limits

- The board reports overlap; it does not lock files or stop an agent that
  ignores it. Two people whose ideas conflict still have to talk.
- An agent only sees the board when a prompt is submitted, not while it is in
  the middle of a long task.
- `X-Board-Who` is self-declared. The token is the only access control.

## Test locally

```bash
cd worker && pnpm install && node_modules/.bin/wrangler dev --port 8799 --var BOARD_TOKEN:dev-token
```

```bash
sh test/simulate.sh
```
