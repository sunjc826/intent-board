// A read-only page for people: enter a room name and its token, see what is
// on the board. The token stays in the page's memory; it is sent only in the
// Authorization header of requests to this same board, never in a URL.

import { JSON_FORMAT } from "./format.js";

export function dashboardResponse() {
  const nonce = crypto.randomUUID().replace(/-/g, "");
  return new Response(page(nonce), {
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "referrer-policy": "no-referrer",
      "x-content-type-options": "nosniff",
      "content-security-policy": [
        "default-src 'none'",
        `script-src 'nonce-${nonce}'`,
        `style-src 'nonce-${nonce}'`,
        "connect-src 'self'",
        "form-action 'none'",
        "frame-ancestors 'none'",
        "base-uri 'none'",
      ].join("; "),
    },
  });
}

const page = (nonce) => `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>intent-board</title>
<style nonce="${nonce}">
  :root {
    color-scheme: light dark;
    --bg: #fafaf8; --panel: #fff; --text: #1c1c1a; --muted: #6b6b66; --line: #e2e2dc;
    --accent: #2f5fd0; --working: #1a7f4b; --dirty: #a35a00; --done: #6b6b66; --error: #b3261e;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg: #161615; --panel: #1f1f1d; --text: #ecece8; --muted: #9c9c95; --line: #33332f;
      --accent: #8fb0ff; --working: #5fd39a; --dirty: #f0b25a; --done: #9c9c95; --error: #ff8a80;
    }
  }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--text);
    font: 15px/1.5 system-ui, -apple-system, "Segoe UI", sans-serif; }
  main { max-width: 1180px; margin: 0 auto; padding: 32px 20px 64px; }
  h1 { font-size: 20px; margin: 0 0 4px; }
  .sub { color: var(--muted); margin: 0 0 24px; }
  form { display: flex; flex-wrap: wrap; gap: 12px; align-items: end;
    background: var(--panel); border: 1px solid var(--line); border-radius: 10px; padding: 16px; }
  label { display: grid; gap: 4px; font-size: 13px; color: var(--muted); flex: 1 1 200px; }
  input[type=text], input[type=password] { font: inherit; color: var(--text); background: var(--bg);
    border: 1px solid var(--line); border-radius: 6px; padding: 8px 10px; width: 100%; }
  input:focus-visible, button:focus-visible { outline: 2px solid var(--accent); outline-offset: 1px; }
  button { font: inherit; font-weight: 600; color: #fff; background: var(--accent); border: 0;
    border-radius: 6px; padding: 9px 16px; cursor: pointer; }
  @media (prefers-color-scheme: dark) { button { color: #10131c; } }
  .bar { display: flex; flex-wrap: wrap; gap: 16px; align-items: center; justify-content: space-between;
    margin: 20px 0 8px; color: var(--muted); font-size: 13px; min-height: 24px; }
  .bar label { display: flex; flex: none; align-items: center; gap: 6px; }
  .error { color: var(--error); }
  .scroll { overflow-x: auto; border: 1px solid var(--line); border-radius: 10px; background: var(--panel); }
  table { border-collapse: collapse; width: 100%; min-width: 900px; }
  th, td { text-align: left; vertical-align: top; padding: 10px 12px; border-bottom: 1px solid var(--line); }
  tr:last-child td { border-bottom: 0; }
  th { font-size: 12px; font-weight: 600; color: var(--muted); text-transform: uppercase; letter-spacing: .04em; }
  td.who { font-weight: 600; white-space: nowrap; }
  td.when { white-space: nowrap; color: var(--muted); font-variant-numeric: tabular-nums; }
  .state { white-space: nowrap; font-weight: 600; }
  .state.working { color: var(--working); } .state.dirty { color: var(--dirty); } .state.done { color: var(--done); }
  .files, .session { font: 12px/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; color: var(--muted);
    overflow-wrap: anywhere; }
  .files { min-width: 210px; }
  .files div { color: var(--text); }
  .files span { display: block; }
  .files .base { margin-top: 4px; }
  .intent + .intent { margin-top: 10px; padding-top: 10px; border-top: 1px dashed var(--line); }
  .sessions { min-width: 260px; }
  .files .body { white-space: pre-wrap; margin: 2px 0 8px 12px; }
  .empty { padding: 28px; text-align: center; color: var(--muted); }
  [hidden] { display: none !important; }
</style>
</head>
<body>
<main>
  <h1>intent-board</h1>
  <p class="sub">See what is on a room's board. Read-only.</p>

  <form id="form" autocomplete="off">
    <label>Room name <input id="room" type="text" required pattern="[A-Za-z0-9_\\-]{1,64}" spellcheck="false"></label>
    <label>Room token <input id="token" type="password" required autocomplete="off"></label>
    <button type="submit">Show board</button>
  </form>

  <div class="bar">
    <span id="status" role="status"></span>
    <label><input id="auto" type="checkbox" checked> Refresh every 10 seconds</label>
  </div>

  <div class="scroll" id="result" hidden>
    <table>
      <thead><tr><th>Who</th><th>Sessions</th><th>Uncommitted files</th><th>Commits not pushed</th><th>Git state read</th></tr></thead>
      <tbody id="rows"></tbody>
    </table>
    <div class="empty" id="empty" hidden>The board is empty.</div>
  </div>
</main>
<script nonce="${nonce}">
  const FORMAT = ${JSON_FORMAT}; // the shape of the JSON view this page understands
  const $ = (id) => document.getElementById(id);
  let current = null; // { room, token } once a board has loaded
  let timer = null;

  const cell = (row, text, className) => {
    const td = row.insertCell();
    if (className) td.className = className;
    td.textContent = text;
    return td;
  };

  function age(ms) {
    const minutes = Math.round(ms / 60000);
    if (minutes < 1) return "just now";
    if (minutes < 60) return minutes + "m ago";
    return Math.floor(minutes / 60) + "h" + (minutes % 60) + "m ago";
  }

  function show(data) {
    const rows = $("rows");
    rows.replaceChildren();
    // One row per person and checkout: its sessions, and its one git state.
    for (const g of data.groups) {
      const git = g.git;
      const local = git.files.length > 0 || git.commits.length > 0;
      const row = rows.insertRow();
      cell(row, g.who, "who");

      const sessions = cell(row, "", "sessions");
      for (const i of g.intents) {
        const block = sessions.appendChild(document.createElement("div"));
        block.className = "intent";
        const kind = i.status === "working" ? "working" : local ? "dirty" : "done";
        const label = i.status === "ended" ? "Session ended, not pushed"
          : { working: "Working now", dirty: "Finished, not pushed", done: "Finished" }[kind];
        const state = block.appendChild(document.createElement("span"));
        state.className = "state " + kind;
        state.textContent = label;
        const when = block.appendChild(document.createElement("span"));
        when.className = "when";
        when.textContent = " · " + age(data.now - i.updated);
        when.title = new Date(i.updated).toLocaleString();
        block.appendChild(document.createElement("div")).textContent = i.summary;
        const id = block.appendChild(document.createElement("div"));
        id.className = "session";
        id.textContent = i.source === "claim" ? "claim, written by hand" : "prompt, session " + i.session;
      }

      const files = cell(row, "", "files");
      if (git.files.length) for (const f of git.files) files.appendChild(document.createElement("div")).textContent = f;
      else files.textContent = "none";
      if ((git.untracked || []).length) {
        files.appendChild(document.createElement("span")).textContent = "untracked: " + git.untracked.join(", ");
      }

      const pending = cell(row, "", "files");
      if (git.commits.length) {
        for (const c of git.commits) {
          pending.appendChild(document.createElement("div")).textContent = c.title;
          if (c.body) {
            const body = pending.appendChild(document.createElement("span"));
            body.textContent = c.body;
            body.className = "body";
          }
        }
        if (git.commitFiles.length) {
          pending.appendChild(document.createElement("span")).textContent = "files: " + git.commitFiles.join(", ");
        }
      } else pending.textContent = "none";
      if (git.base && local) {
        const base = pending.appendChild(document.createElement("span"));
        // As in the text view: the local branch is named only when the
        // upstream's name does not already say it.
        if (git.base.endsWith("has no upstream branch")) {
          base.textContent = "branch " + git.base;
        } else {
          const ref = git.base.split(" ")[0];
          const upstream = ref.slice(ref.indexOf("/") + 1);
          const on = !git.branch ? "detached HEAD, " : git.branch !== upstream ? "on branch " + git.branch + ", " : "";
          base.textContent = on + "based on " + git.base;
        }
        base.className = "base";
      }

      const read = cell(row, git.updated ? age(data.now - git.updated) : "never", "when");
      if (git.updated) read.title = new Date(git.updated).toLocaleString();
    }
    $("result").hidden = false;
    $("empty").hidden = data.groups.length > 0;
    rows.parentElement.hidden = data.groups.length === 0;
  }

  function fail(message) {
    $("status").textContent = message;
    $("status").className = "error";
  }

  async function load(room, token) {
    let response;
    try {
      response = await fetch("/r/" + encodeURIComponent(room) + "/intents", {
        headers: { authorization: "Bearer " + token, accept: "application/json" },
        cache: "no-store",
      });
    } catch {
      return fail("Could not reach the board.");
    }
    if (response.status === 401) {
      current = null;
      $("result").hidden = true;
      return fail("Refused: the room name or the token is wrong.");
    }
    if (!response.ok) return fail("The board answered with HTTP " + response.status + ".");
    const data = await response.json();
    // A tab left open across an update of the board still runs the old page.
    if (data.format !== FORMAT) return fail("The board has been updated since this page was loaded. Reload the page.");
    current = { room, token };
    try {
      show(data);
    } catch (error) {
      return fail("Could not display the board (" + error.message + "). Try reloading the page.");
    }
    const n = data.groups.reduce((sum, g) => sum + g.intents.length, 0);
    $("status").className = "";
    $("status").textContent = "Room " + room + ": " + n + (n === 1 ? " session" : " sessions") +
      ", loaded " + new Date().toLocaleTimeString();
  }

  function schedule() {
    clearInterval(timer);
    if ($("auto").checked) {
      timer = setInterval(() => {
        if (current && !document.hidden) load(current.room, current.token);
      }, 10000);
    }
  }

  $("form").addEventListener("submit", (event) => {
    event.preventDefault();
    load($("room").value.trim(), $("token").value.trim());
  });
  $("auto").addEventListener("change", schedule);
  document.addEventListener("visibilitychange", () => {
    if (current && !document.hidden && $("auto").checked) load(current.room, current.token);
  });
  schedule();
</script>
</body>
</html>
`;
