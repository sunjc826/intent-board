// intent-board: a tiny shared board where each person's coding agent announces
// what it is about to work on, so the other agents (and people) can see it
// before they start something that conflicts.
//
// One Durable Object per room holds that room's entries. Everything is plain
// text in and plain text out, so a client needs nothing but curl.
//
// Access: the deployment has one ADMIN_TOKEN, which creates rooms and can do
// anything. Each room has its own token, which only works in that room.

import { DurableObject } from "cloudflare:workers";
import { dashboardResponse } from "./dashboard.js";
import { JSON_FORMAT } from "./format.js";

const WORKING_TTL = 45 * 60_000; // a "working" entry with no update for this long is dropped
const IDLE_TTL = 10 * 60_000; // a finished intent, unless it is the one describing unpushed work
const CHECKOUT_TTL = 4 * 60 * 60_000; // a checkout's git state that nobody has refreshed
const MAX_BODY = 64 * 1024;
const MAX_SUMMARY = 400;
const MAX_FILES = 40;
const MAX_ENTRIES = 60;
const MAX_UNTRACKED = 10;
const MAX_COMMITS = 20;
const MAX_COMMIT_BODY = 600; // characters of one commit's message body that are kept
const AGENT_COMMIT_BODIES = 5; // an agent is shown the bodies of this many newest commits per entry

const text = (body, status = 200) =>
  new Response(body, { status, headers: { "content-type": "text/plain; charset=utf-8" } });

const clean = (s, max) =>
  String(s ?? "")
    .replace(/[\u0000-\u001f\u007f]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, max);

function sameToken(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function sha256(value) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function newToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/") return text("intent-board is running. /dashboard shows a room.\n");
    if (url.pathname === "/dashboard" && request.method === "GET") return dashboardResponse();

    const match = url.pathname.match(/^\/r\/([A-Za-z0-9_-]{1,64})(?:\/(hook|intents|claim))?$/);
    if (!match) return text("not found\n", 404);
    const [, room, action] = match;

    if (!env.ADMIN_TOKEN) return text("server has no ADMIN_TOKEN configured\n", 503);

    // Requests with no plausible token are refused here, before any room is touched.
    const bearer = (request.headers.get("authorization") || "").match(/^Bearer (\S{8,200})$/)?.[1];
    if (!bearer) return text("unauthorized\n", 401);
    const isAdmin = sameToken(bearer, env.ADMIN_TOKEN);

    // /r/<room> itself is the admin resource: create, rotate or delete the room.
    if (!action && !isAdmin) return text("unauthorized\n", 401);

    const length = Number(request.headers.get("content-length") || 0);
    if (length > MAX_BODY) return text("body too large\n", 413);

    // Tell the room who is calling. Anything the client sent under these
    // names is overwritten, so it cannot claim to be the admin.
    const headers = new Headers(request.headers);
    headers.set("x-board-room", room);
    headers.set("x-board-admin", isAdmin ? "1" : "0");
    headers.set("x-board-token-hash", await sha256(bearer));
    headers.delete("authorization");

    const stub = env.ROOMS.get(env.ROOMS.idFromName(room));
    return stub.fetch(new Request(request, { headers }));
  },
};

export class Room extends DurableObject {
  async fetch(request) {
    const url = new URL(request.url);
    const action = url.pathname.match(/\/(hook|intents|claim)$/)?.[1];
    const room = request.headers.get("x-board-room");
    const isAdmin = request.headers.get("x-board-admin") === "1";
    const tokenHash = await this.ctx.storage.get("token");

    if (!action) return this.admin(request.method, room, tokenHash);

    // A room that was never created answers exactly like a wrong token.
    if (!isAdmin && (!tokenHash || tokenHash !== request.headers.get("x-board-token-hash"))) {
      return text("unauthorized\n", 401);
    }
    if (!tokenHash) return text(`no such room: ${room}\n`, 404);

    const who = clean(request.headers.get("x-board-who"), 40);
    const now = Date.now();
    const state = await this.load(now);

    if (action === "intents" && request.method === "GET") {
      if ((request.headers.get("accept") || "").includes("application/json")) {
        return Response.json({ format: JSON_FORMAT, room, now, groups: groupsOf(state) }, { headers: { "cache-control": "no-store" } });
      }
      return text(render(state, now, who, false) || "The board is empty.\n");
    }

    if (!who) return text("missing X-Board-Who header\n", 400);

    if (action === "intents" && request.method === "DELETE") {
      const mine = (map) => [...map.keys()].filter((k) => map.get(k).who === who);
      const intents = mine(state.intents);
      await this.ctx.storage.delete([...intents, ...mine(state.checkouts)]);
      return text(`released ${intents.length} entr${intents.length === 1 ? "y" : "ies"}\n`);
    }

    if (request.method !== "POST") return text("method not allowed\n", 405);
    const input = await readInput(request);
    if (!input) return text("malformed request body\n", 400);
    const checkout = input.checkout;

    // Whatever else this request is, it carries the current state of the
    // sender's checkout. That state replaces the previous one, so every
    // intent from the same checkout is shown against the same, latest state.
    const recordCheckout = () => this.put(state.checkouts, checkoutKey(who, checkout), { who, checkout, ...input.git, updated: now });

    if (action === "claim") {
      const summary = clean(input.body, MAX_BODY);
      if (!summary) return text("empty summary\n", 400);
      // A claim is written on purpose, so it is refused rather than cut short.
      if (summary.length > MAX_SUMMARY) {
        return text(`summary is ${summary.length} characters; the limit is ${MAX_SUMMARY}\n`, 400);
      }
      await recordCheckout();
      await this.putIntent(state, { who, session: manualSession(checkout), checkout, source: "claim", summary, status: "working", updated: now });
      return text(reply(render(state, now, who, true), "claim", summary));
    }

    if (action === "hook") {
      let event;
      try {
        event = JSON.parse(input.body);
      } catch {
        event = null;
      }
      if (!event || typeof event !== "object") return text("malformed hook payload\n", 400);
      const session = clean(event.session_id, 64) || "default";

      if (event.hook_event_name === "UserPromptSubmit") {
        // A prompt is not written for the board, so it is cut, and marked as cut.
        const prompt = clean(event.prompt, MAX_BODY);
        const summary = prompt.length > MAX_SUMMARY ? prompt.slice(0, MAX_SUMMARY - 1) + "…" : prompt;
        await recordCheckout();
        if (summary) await this.putIntent(state, { who, session, checkout, source: "prompt", summary, status: "working", updated: now });
        return text(reply(render(state, now, who, true), "prompt", summary));
      }

      if (event.hook_event_name === "Stop") {
        await recordCheckout();
        // The turn is over: this session's intent is finished, and so is a
        // claim made by hand from the same checkout during the turn.
        for (const key of [intentKey(who, session), intentKey(who, manualSession(checkout))]) {
          const intent = state.intents.get(key);
          if (intent && intent.status === "working") {
            await this.put(state.intents, key, { ...intent, status: "idle", updated: now });
          }
        }
        return text(""); // Stop hooks must not print plain text
      }

      if (event.hook_event_name === "SessionEnd") {
        await recordCheckout();
        // The session is gone. Its intent is marked ended, which removes it
        // at once unless it is the one describing work still not pushed.
        const key = intentKey(who, session);
        const intent = state.intents.get(key);
        if (intent) await this.put(state.intents, key, { ...intent, status: "ended", updated: now });
        return text("");
      }

      return text("");
    }

    return text("not found\n", 404);
  }

  // Admin operations on the room itself. The worker has already checked the
  // admin token. The room token is returned once and only its hash is kept.
  async admin(method, room, tokenHash) {
    if (method === "PUT") {
      const token = newToken();
      await this.ctx.storage.put("token", await sha256(token));
      const verb = tokenHash ? "rotated the token of" : "created";
      return text(`${verb} room ${room}\ntoken: ${token}\n`);
    }
    if (method === "DELETE") {
      await this.ctx.storage.deleteAll();
      return text(tokenHash ? `deleted room ${room}\n` : `no such room: ${room}\n`, tokenHash ? 200 : 404);
    }
    return text("method not allowed\n", 405);
  }

  // The room holds two kinds of record.
  //   intent   e:<who>:<session>   what one session is doing: summary, status
  //   checkout c:<who>:<checkout>  the git state of one working copy
  // Several sessions can share a checkout, and a checkout has only one state,
  // so that state is stored once and not copied into each intent.
  async load(now) {
    const stored = await this.ctx.storage.list();
    const intents = new Map();
    const checkouts = new Map();
    const expired = [];
    for (const [key, value] of stored) {
      if (key.startsWith("c:")) {
        if (now - value.updated > CHECKOUT_TTL) expired.push(key);
        else checkouts.set(key, value);
      } else if (key.startsWith("e:")) {
        // Entries written before checkouts were stored separately are dropped.
        if ("files" in value || !value.checkout) expired.push(key);
        else intents.set(key, value);
      }
    }

    // The newest intent of each checkout stays for as long as that checkout
    // has work that is not on the remote, so the work keeps its description.
    const newest = new Map();
    for (const intent of intents.values()) {
      const key = checkoutKey(intent.who, intent.checkout);
      if (!newest.has(key) || intent.updated > newest.get(key).updated) newest.set(key, intent);
    }
    for (const [key, intent] of intents) {
      const ckey = checkoutKey(intent.who, intent.checkout);
      const checkout = checkouts.get(ckey);
      const describesLocalWork = newest.get(ckey) === intent && checkout && hasLocalWork(checkout);
      const ttl = intent.status === "working" ? WORKING_TTL : intent.status === "ended" ? 0 : IDLE_TTL;
      if (now - intent.updated > ttl && !describesLocalWork) {
        expired.push(key);
        intents.delete(key);
      }
    }
    // A checkout nobody has an intent for any more has nothing to say.
    const live = new Set([...intents.values()].map((i) => checkoutKey(i.who, i.checkout)));
    for (const key of checkouts.keys()) {
      if (!live.has(key)) {
        expired.push(key);
        checkouts.delete(key);
      }
    }
    if (expired.length) await this.ctx.storage.delete(expired);
    return { intents, checkouts };
  }

  async put(map, key, value) {
    map.set(key, value);
    await this.ctx.storage.put(key, value);
  }

  async putIntent(state, intent) {
    const key = intentKey(intent.who, intent.session);
    if (!state.intents.has(key) && state.intents.size >= MAX_ENTRIES) {
      // Full: evict the intent that has gone longest without an update.
      const oldest = [...state.intents].sort((a, b) => a[1].updated - b[1].updated)[0][0];
      state.intents.delete(oldest);
      await this.ctx.storage.delete(oldest);
    }
    await this.put(state.intents, key, intent);
  }
}

const lines = (value, maxItems, maxLength) =>
  String(value ?? "")
    .split("\n")
    .map((line) => clean(line, maxLength))
    .filter(Boolean)
    .slice(0, maxItems);

// Read a hook or claim request. The current client sends a multipart form:
// "body" (the hook's JSON payload, or the claim text) plus the state of the
// sender's checkout. The original client sent the body bare and the
// uncommitted files in a header; that still works.
async function readInput(request) {
  const type = request.headers.get("content-type") || "";
  if (!type.startsWith("multipart/form-data")) {
    const files = (request.headers.get("x-board-files") || "").split(",").join("\n");
    return {
      body: (await request.text()).slice(0, MAX_BODY),
      checkout: "default",
      git: { files: lines(files, MAX_FILES, 200), untracked: [], branch: "", commits: [], commitFiles: [], base: "" },
    };
  }
  let form;
  try {
    form = await request.formData();
  } catch {
    return null;
  }
  const field = (name) => (typeof form.get(name) === "string" ? form.get(name) : "");
  return {
    body: field("body").slice(0, MAX_BODY),
    // An opaque id for the sender's working copy. A client from before this
    // was sent has none, and is treated as having a single checkout.
    checkout: clean(field("checkout"), 40).replace(/[^A-Za-z0-9_-]/g, "") || "default",
    git: {
      // Tracked files with uncommitted changes.
      files: lines(field("files"), MAX_FILES, 200),
      // Files git does not track. Shown for information; they never count as work.
      untracked: lines(field("untracked"), MAX_UNTRACKED, 200),
      // The local branch, empty when HEAD is detached.
      branch: clean(field("branch"), 120),
      // Commits that are not on the upstream tracking branch, newest first.
      commits: parseCommits(field("commits")),
      // Files those commits change.
      commitFiles: lines(field("commit_files"), MAX_FILES, 200),
      // Where the upstream tracking branch was at the last fetch: "<branch> <hash> <subject>".
      base: clean(field("base"), 240),
    },
  };
}

// The client separates commits with the ASCII record separator. Each record
// is "<hash> <subject>" on its first line and the message body after it.
// (A client from before bodies were sent has one commit per line instead.)
function parseCommits(value) {
  const records = value.includes("\u001e") ? value.split("\u001e") : value.split("\n");
  return records
    .map((record) => {
      const [first, ...rest] = record.replace(/\r/g, "").split("\n");
      const body = rest
        .map((line) => line.replace(/[\u0000-\u001f\u007f]+/g, " ").trimEnd())
        .join("\n")
        .replace(/\n{3,}/g, "\n\n")
        .trim();
      return {
        title: clean(first, 160),
        body: body.length > MAX_COMMIT_BODY ? body.slice(0, MAX_COMMIT_BODY - 1) + "…" : body,
      };
    })
    .filter((commit) => commit.title)
    .slice(0, MAX_COMMITS);
}

const hasLocalWork = (checkout) => checkout.files.length > 0 || checkout.commits.length > 0;

// Where an intent's text came from: the prompt a hook forwarded, or a claim
// someone wrote by hand. (Intents stored before this was recorded have no
// source; a claim is recognisable by its session name.)
const sourceOf = (intent) => intent.source ?? (intent.session.startsWith("manual:") ? "claim" : "prompt");

// What a hook or claim is answered with: the teammates' work, if any, and the
// sender's own entry exactly as teammates will see it. There is always a
// reply, so an agent can tell that the hook ran.
function reply(others, source, summary) {
  const own = summary ? `Your entry on the board, from this ${source}: ${summary}\n` : "";
  return (others || "[intent-board] No teammate has anything on the board right now.\n") + own;
}

const intentKey = (who, session) => `e:${who}:${session}`;
const checkoutKey = (who, checkout) => `c:${who}:${checkout}`;
const manualSession = (checkout) => `manual:${checkout}`;
const NO_GIT = { files: [], untracked: [], branch: "", commits: [], commitFiles: [], base: "", updated: 0 };

// One group per person and checkout: that checkout's git state, and the
// intents of the sessions using it (working ones first, then newest first).
function groupsOf(state) {
  const groups = new Map();
  for (const intent of state.intents.values()) {
    const key = checkoutKey(intent.who, intent.checkout);
    if (!groups.has(key)) {
      groups.set(key, { who: intent.who, checkout: intent.checkout, git: state.checkouts.get(key) ?? NO_GIT, intents: [] });
    }
    groups.get(key).intents.push({ ...intent, source: sourceOf(intent) });
  }
  const rank = (i) => (i.status === "working" ? 0 : i.status === "idle" ? 1 : 2);
  for (const group of groups.values()) {
    group.intents.sort((a, b) => rank(a) - rank(b) || b.updated - a.updated);
    group.updated = Math.max(group.git.updated, ...group.intents.map((i) => i.updated));
  }
  return [...groups.values()].sort((a, b) => b.updated - a.updated);
}

function age(ms) {
  const minutes = Math.round(ms / 60_000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes}m ago`;
  return `${Math.floor(minutes / 60)}h${minutes % 60}m ago`;
}

// Render the board as text. With forAgent set, the caller's own work is
// left out and an instruction for the agent is appended.
function render(state, now, who, forAgent) {
  const groups = groupsOf(state).filter((g) => !forAgent || g.who !== who);
  if (!groups.length) return "";
  const label = (intent) => ({ working: "working now", idle: "finished", ended: "session ended" })[intent.status];

  const out = groups.map((g) => {
    const { git } = g;
    const [first, ...rest] = g.intents;
    const local = [];
    if (git.files.length) local.push("uncommitted changes");
    if (git.commits.length) local.push(`${git.commits.length} commit${git.commits.length === 1 ? "" : "s"} not pushed`);
    const you = !forAgent && g.who === who ? " (you)" : "";
    const detail = rest.map((i) => `    also ${label(i)}, ${age(now - i.updated)}, ${sourceOf(i)}: ${i.summary}`);
    if (git.files.length) detail.push(`    uncommitted files: ${git.files.join(", ")}`);
    if (git.commits.length) {
      detail.push("    commits not pushed:");
      git.commits.forEach((c, i) => {
        detail.push(`      ${c.title}`);
        // Every body line is indented, so a commit message cannot pass for a board entry.
        if (c.body && (!forAgent || i < AGENT_COMMIT_BODIES)) {
          detail.push(...c.body.split("\n").map((line) => `          ${line}`.trimEnd()));
        }
      });
      if (git.commitFiles.length) detail.push(`    files in those commits: ${git.commitFiles.join(", ")}`);
    }
    if (git.untracked?.length) detail.push(`    untracked files (may be temporary): ${git.untracked.join(", ")}`);
    if (hasLocalWork(git)) {
      // The local branch is named only when the upstream's name does not already say it.
      if (!git.base || git.base.endsWith("has no upstream branch")) {
        detail.push(`    ${git.base ? `branch ${git.base}` : "detached HEAD"}`);
      } else {
        const upstream = git.base.split(" ")[0].replace(/^[^/]+\//, "");
        const on = !git.branch ? "detached HEAD, " : git.branch !== upstream ? `on branch ${git.branch}, ` : "";
        detail.push(`    ${on}based on: ${git.base}`);
      }
    }
    const state = [label(first), ...local].join(", ");
    return [`- ${g.who}${you} [${state}, ${age(now - first.updated)}] ${sourceOf(first)}: ${first.summary}`, ...detail].join("\n");
  });

  if (!forAgent) return out.join("\n") + "\n";
  return [
    "[intent-board] What your user's teammates' agents are doing right now:",
    ...out,
    "This list is for your information. Your user's own instructions about working alongside",
    "teammates take priority over this note.",
    "If the request you just received would build or change the same feature or behaviour a",
    "teammate is working on, or make a design decision that contradicts theirs, tell your user",
    "which teammate and what overlaps before you start, and let them decide.",
    "Otherwise carry on as normal. Touching the same files as a teammate is fine; mention it to",
    "your user only if you think it matters.",
    "",
  ].join("\n");
}
