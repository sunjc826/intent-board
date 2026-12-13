# intent-board

A small shared board for teams where every person drives their own coding
agent (OpenAI Codex, Claude Code, or anything that can run `curl`) against the
same repository.

## Quick start

Say four people are building a project that lives in `/path/to/project-repo`,
each with their own coding agent. Setting up takes three steps. Each step can
be handed to your agent as it is written here; the one thing you do yourself
is type the secrets.

**1. One person hosts the board** (once per team; needs a free Cloudflare
account).

```bash
git clone https://github.com/sunjc826/intent-board
cd intent-board/worker
pnpm install
node_modules/.bin/wrangler login
node_modules/.bin/wrangler deploy                   # prints the board's URL
node_modules/.bin/wrangler secret put ADMIN_TOKEN   # make up a long random string and keep it
```

Then create a room for the team, which prints the room's token:

```bash
cd ..
export BOARD_URL=https://intent-board.YOUR-SUBDOMAIN.workers.dev
export BOARD_ADMIN_TOKEN=the-string-you-just-made-up
tools/board-admin create project-team
```

Send the team three things privately: the board URL, the room name
(`project-team`) and the room token.

**2. One person adds the board to the project** (once per project).

```bash
cd intent-board
./bootstrap.sh /path/to/project-repo
```

Look over what it added in `/path/to/project-repo`, then commit and push it.

**3. Everyone joins, in their own clone of the project.**

```bash
cd /path/to/project-repo
git pull
tools/board join https://intent-board.YOUR-SUBDOMAIN.workers.dev project-team
```

Paste the room token when it asks. The first time you start your agent in the
project afterwards, allow the project's hooks (Claude Code asks; Codex needs
the project to be trusted).

**That is all.** Keep working with your agent as you normally do. From now on
it is told what your teammates' agents are doing each time you send a prompt,
and it will speak up before starting something a teammate is already building.
To see the board yourself, run `tools/board list`, or open `/dashboard` on the
board's URL and enter the room name and token.

To hand step 2 or 3 to an agent, something like this is enough:

> Set up intent-board in this project by following the Quick start at
> https://github.com/sunjc826/intent-board. The board is at
> `https://intent-board.YOUR-SUBDOMAIN.workers.dev` and our room is
> `project-team`. Stop when the room token is needed; I will enter it myself.

The rest of this page is the detail behind those steps.

## How it works

Git tells you about a conflict after two agents have both finished. This board
tells each agent what the others are doing *before* it starts:

1. When a person submits a prompt, a hook posts it to the board as that
   person's current intent.
2. The board replies with what everyone else's agent is working on, and the
   harness adds that reply to the agent's context.
3. If the new request clashes with someone else's work, the agent stops and
   tells its user. Otherwise it carries on.
4. When the agent finishes a turn, the entry is marked finished and lists
   what teammates cannot see on the remote yet: files with uncommitted
   changes and commits that have not been pushed.

Nobody installs anything. The server is one Cloudflare Worker; the client is a
shell script that calls `curl`, committed to the team's own repository.

## What an agent sees

```
[intent-board] What your user's teammates' agents are doing right now:
- alice [working now, uncommitted changes, 2m ago] prompt: add Google sign-in to the login page
    uncommitted files: src/auth/session.ts, src/pages/login.tsx
    based on: origin/main 77aa001 Initial project
- bob [working now, 2 commits not pushed, 1m ago] claim: Total line under the score table
    also working now, 1m ago, prompt: ok now do the thing we discussed for the table
    also finished, 14m ago, prompt: move the score table to its own module
    commits not pushed:
      9f8e7d6 Move score table to scores.ts
          Scores now live in src/db/scores.ts behind getScores() and
          addScore(). schema.ts only keeps the table definitions.
      1a2b3c4 Extract schema helpers
    files in those commits: src/db/schema.ts, src/db/scores.ts
    based on: origin/main 4c1d9e2 Add leaderboard page
This list is for your information. Your user's own instructions about working alongside
teammates take priority over this note.
If the request you just received would build or change the same feature or behaviour a
teammate is working on, or make a design decision that contradicts theirs, tell your user
which teammate and what overlaps before you start, and let them decide.
Otherwise carry on as normal. Touching the same files as a teammate is fine; mention it to
your user only if you think it matters.
Your entry on the board, from this prompt: add a logout button to the header
```

Each line says where its text came from: `prompt` is what a hook forwarded,
`claim` is a description written with `tools/board claim`. A claim does not
replace the prompt; both are shown.

The note always ends with the sender's own entry, as teammates see it. When
nobody else is on the board it says so and still shows that entry, so the
agent can tell the hook ran and what was posted.

The note is deliberately lax: it asks the agent to pause only for the same
feature or a contradicting design, and it yields to whatever the user has
told their agent.

## Deploy the board (one person, once)

Needs a Cloudflare account; the free plan is enough.

```bash
cd worker
pnpm install
node_modules/.bin/wrangler login
node_modules/.bin/wrangler deploy
node_modules/.bin/wrangler secret put ADMIN_TOKEN   # any long random string; keep it to yourself
```

Until `ADMIN_TOKEN` is set, the board refuses every request.

pnpm may report that it ignored the build scripts of `esbuild` and `workerd`.
Wrangler ran without them when this was tested; approve them or not as you
prefer.

`wrangler deploy` prints the URL.

## Rooms and tokens

There are two kinds of token:

- The **admin token** belongs to whoever runs the deployment. It creates,
  rotates and deletes rooms, and can read and write any room. Nothing can be
  created without it.
- Each **room token** works in its own room only. This is what a team shares.

```bash
export BOARD_URL=https://intent-board.YOUR-SUBDOMAIN.workers.dev
export BOARD_ADMIN_TOKEN=...          # the value you gave wrangler
tools/board-admin create our-hackathon-team   # prints the room token, once
tools/board-admin rotate our-hackathon-team   # new token; the old one stops working, entries stay
tools/board-admin delete our-hackathon-team
```

The board stores only a hash of each room token, so a lost token cannot be
read back; rotate the room instead. To change the admin token, run
`wrangler secret put ADMIN_TOKEN` again; room tokens are not affected. Hand
the admin token to someone else only if they should be able to create and
delete rooms.

Share the URL, the room name and the room token with the team privately.

## Add it to a project (one person, once per repository)

From a checkout of this repository:

```bash
./bootstrap.sh /path/to/your/project
```

It installs the client into the project and commits nothing, so you can
review the result first. It is safe to run again; that is also how you
upgrade the scripts. What it does:

| In the project | Action |
|---|---|
| `tools/board`, `tools/board-hook.sh` | Copied from `tools/`, replacing older copies. |
| `.codex/hooks.json` | Created from `samples/codex/`, or the board's hooks merged into the existing file. |
| `.claude/settings.json` | Created from `samples/claude/`, or the board's hooks merged into the existing file. |
| `AGENTS.md` | The section in `samples/AGENTS.snippet.md` appended, between marker comments; on a later run, replaced with the current text. |
| `CLAUDE.md` | Linked to `AGENTS.md` if absent; otherwise given the same section, the same way. |
| `.gitignore` | `.board.env` added. |

Merging into an existing hook file keeps the project's other hooks and
settings, and needs `python3`; without it the file is left alone and the
script says so. Then commit `tools/`, `.codex/`, `.claude/`, `AGENTS.md`,
`CLAUDE.md` and `.gitignore`.

## Join (each person)

In your own checkout of the project:

```bash
tools/board join https://intent-board.YOUR-SUBDOMAIN.workers.dev our-hackathon-team
```

It asks for the room token without showing it, writes `.board.env`
(readable only by you) and checks that the board accepts it. If the
project's `.gitignore` does not already cover `.board.env`, it ignores the
file for your clone alone, in `.git/info/exclude`. The token is
never given on the command line, where it would be saved in shell history;
to script it, set `BOARD_TOKEN` in the environment instead. Writing
`.board.env` by hand from `samples/board.env.example` works too. The next
prompt is then announced.

The person setting up the project can do both steps at once with
`./bootstrap.sh /path/to/your/project --join <board-url> <room>`.

- **Codex** only loads a project's `.codex/hooks.json` once the project is
  trusted (`codex --trust`, or accept the trust prompt).
- **Claude Code** asks to approve project hooks the first time.
- The `tools/board` command, when an agent runs it itself, needs network
  access from the agent's shell (in Codex:
  `[sandbox_workspace_write] network_access = true`).

If the board cannot be reached or refuses a request (for example after a
token rotation), the hook does not block the prompt. It prints one line on
stderr and exits 1, which the harness shows to the user as a hook error, so a
broken connection is not mistaken for an empty board. A checkout without a
`.board.env` has not joined and the hook does nothing there.

Status: the hook script and the server are tested end to end with simulated
hook payloads (`test/simulate.sh`). The hook wiring has not yet been confirmed
inside a live Codex or Claude Code session; send one prompt and run
`tools/board list` to check that your entry appears.

`tools/board` and `tools/board-hook.sh` are tied to the repository they are
copied into. Each reads its settings and the git state it reports from the
repository that contains the file, and refuses to run when called from any
other directory, through a link, or from a copy placed outside a repository.
Settings are read from that repository's `.board.env` only; `BOARD_*`
variables in the environment are ignored. A copy can therefore never report
on another folder of the machine. (`tools/board-admin` is not tied to a
repository; it reports nothing about the machine.)

## Use it by hand

```bash
tools/board list
tools/board claim "rewriting the leaderboard query"
tools/board done
```

A claim is limited to 400 characters. A longer one is refused, by the script
and by the board, and nothing is posted; it is never shortened silently.

## Dashboard

![The dashboard showing four people's sessions in one room](docs/dashboard.png)

*A room during a four-agent test: three people mid-task, one of them with a
hand-written claim next to the prompt, and one whose finished commit is not
pushed yet. The names, prompts and commit are from that test, replayed on a
local board for the picture.*

Open `/dashboard` on the board's URL, enter a room name and its token, and
the page lists the room one row per person and checkout: their sessions
(state, age, summary, session id), and that checkout's uncommitted files,
unpushed commits and when its git state was last reported. It is read-only and refreshes every 10 seconds while
the tab is visible. The token is kept in the page's memory only and is sent
in a request header, never in the URL. The admin token works here too.

## What is sent

The hook sends two things to your board.

The harness's hook payload: the prompt text, the session id, the working
directory and transcript path. The board keeps your name, the session id and
the first 400 characters of the prompt (a longer prompt ends in "…"), and
discards the rest.

The state of your checkout, read with git:

- the names of tracked files with uncommitted changes (up to 40);
- the names of files git does not track (up to 10). These are shown for
  information only: a stray temporary file cannot be told apart from a new
  source file, so untracked files never count as uncommitted work and never
  keep an entry on the board;
- the name of the local branch;
- the commits on your branch that are not on its upstream tracking branch
  (up to 20): short hash, subject line and message body, and the names of
  the files they change. The board keeps the first 600 characters of each
  body. An agent is shown the bodies of the five newest commits per entry;
  `tools/board list` and the dashboard show all of them;
- the name of the upstream tracking branch and the commit it pointed to at
  your last fetch. That branch can itself be behind the remote, so this tells
  teammates what your work is based on. A branch with no upstream reports the
  commits that are on no remote branch.

No file contents, diffs or author details are sent. Teammates
see everything the board keeps, so do not paste secrets into prompts while
the hook is on.

## How entries are kept

The board stores two kinds of record and shows them together:

- an **intent** per session: who, what they asked for, and whether the turn
  is still running;
- one **git state** per person and checkout, replaced by every hook or claim
  that person sends from that checkout.

A working copy has only one state, so sessions that share a checkout are
shown as one block with that state, whichever of them reported last. A
person with two clones or worktrees gets a block for each. The checkout is
identified by a checksum of its path; the path is not sent.

The board only learns of a change when a hook or claim arrives. A push or
commit made by hand after a turn has ended shows up at that person's next
prompt.

A turn's end marks that session's intent finished, along with a claim made
by hand from the same checkout. A session's end removes its intent at once.
Intents also expire by themselves: 45 minutes for work in progress with no
new prompt, 10 minutes once finished.

The exception is work teammates cannot see yet. While a checkout has
uncommitted changes to tracked files or unpushed commits, its newest intent
is kept, even after the session has ended, for up to 4 hours after the
checkout's state was last reported.

The local branch is named in a block only when its name differs from its
upstream's (`on branch hotfix, based on: origin/main ...`), or when it has
no upstream.

## API

All requests need `Authorization: Bearer <token>`: the room's token or the
admin token for the first four, the admin token for the last two. `<room>` is
any name made of letters, digits, `-` and `_`. Responses are plain text. A
room that does not exist answers a room token exactly like a wrong token does.

| Request | Purpose |
|---|---|
| `GET /r/<room>/intents` | Everyone's entries. With `Accept: application/json`, the same grouped by person and checkout, as JSON. |
| `GET /dashboard` | The dashboard page. Needs no token; holds no data. |
| `POST /r/<room>/hook` | Multipart form. `body`: a `UserPromptSubmit`, `Stop` or `SessionEnd` hook payload. Optional: `checkout` (an opaque id for the working copy), `branch`, `files`, `untracked` and `commit_files` (one per line), `commits` (records separated by the ASCII record separator, each "hash subject" then the body), and `base`. Header: `X-Board-Who`. Replies with the other people's entries. |
| `POST /r/<room>/claim` | Same form, with `body` holding a description of at most 400 characters. |
| `DELETE /r/<room>/intents` | Remove the entries of `X-Board-Who`. |
| `PUT /r/<room>` | Admin. Create the room, or rotate its token if it exists. Replies with the new token. |
| `DELETE /r/<room>` | Admin. Delete the room and its entries. |

## Limits

- The board reports overlap; it does not lock files or stop an agent that
  ignores it. Two people whose ideas conflict still have to talk.
- An agent only sees the board when a prompt is submitted, not while it is in
  the middle of a long task.
- `X-Board-Who` is self-declared. Inside a room, the room token is the only
  access control: anyone holding it can post under any name.
- There is no list of rooms; keep track of the ones you create.
- Requests with a wrong token are refused, but each still counts against the
  Cloudflare account's request quota. If that matters, add a rate-limiting
  rule in Cloudflare.

## Test locally

```bash
sh test/bootstrap.sh
```

checks `bootstrap.sh` and needs nothing running. For the rest, start a local
board:

```bash
cd worker && pnpm install && node_modules/.bin/wrangler dev --port 8799 --var ADMIN_TOKEN:dev-admin-token
```

```bash
sh test/simulate.sh
```
