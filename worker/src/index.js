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

const WORKING_TTL = 45 * 60_000; // a "working" entry with no update for this long is dropped
const IDLE_DIRTY_TTL = 4 * 60 * 60_000; // finished, but has uncommitted files or unpushed commits
const IDLE_CLEAN_TTL = 10 * 60_000; // finished, and everything is pushed
const MAX_BODY = 64 * 1024;
const MAX_SUMMARY = 400;
const MAX_FILES = 40;
const MAX_ENTRIES = 60;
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
    const entries = await this.load(now);

    if (action === "intents" && request.method === "GET") {
      if ((request.headers.get("accept") || "").includes("application/json")) {
        const list = [...entries.values()]
          .map((e) => ({ ...e, commits: commitsOf(e), commitFiles: commitFilesOf(e) }))
          .sort((a, b) => b.updated - a.updated);
        return Response.json({ room, now, entries: list }, { headers: { "cache-control": "no-store" } });
      }
      return text(render(entries, now, who, false) || "The board is empty.\n");
    }

    if (!who) return text("missing X-Board-Who header\n", 400);

    if (action === "intents" && request.method === "DELETE") {
      const mine = [...entries.keys()].filter((k) => entries.get(k).who === who);
      await this.ctx.storage.delete(mine);
      return text(`released ${mine.length} entr${mine.length === 1 ? "y" : "ies"}\n`);
    }

    if (request.method !== "POST") return text("method not allowed\n", 405);
    const input = await readInput(request);
    if (!input) return text("malformed request body\n", 400);
    const git = input.git;

    if (action === "claim") {
      const summary = clean(input.body, MAX_BODY);
      if (!summary) return text("empty summary\n", 400);
      // A claim is written on purpose, so it is refused rather than cut short.
      if (summary.length > MAX_SUMMARY) {
        return text(`summary is ${summary.length} characters; the limit is ${MAX_SUMMARY}\n`, 400);
      }
      const session = clean(request.headers.get("x-board-session"), 64) || "manual";
      await this.save(entries, { who, session, summary, ...git, status: "working", updated: now });
      const others = render(entries, now, who, true);
      return text(`claimed.\n${others}`);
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
      const key = entryKey(who, session);

      if (event.hook_event_name === "UserPromptSubmit") {
        // A prompt is not written for the board, so it is cut, and marked as cut.
        const prompt = clean(event.prompt, MAX_BODY);
        const summary = prompt.length > MAX_SUMMARY ? prompt.slice(0, MAX_SUMMARY - 1) + "…" : prompt;
        if (summary) {
          await this.save(entries, { who, session, summary, ...git, status: "working", updated: now });
        }
        return text(render(entries, now, who, true));
      }

      if (event.hook_event_name === "Stop") {
        const entry = entries.get(key);
        if (entry) {
          await this.save(entries, { ...entry, ...git, status: "idle", updated: now });
        }
        return text(""); // Stop hooks must not print plain text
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

  // Read every entry, dropping the ones that have expired.
  async load(now) {
    const stored = await this.ctx.storage.list({ prefix: "e:" });
    const entries = new Map();
    const expired = [];
    for (const [key, entry] of stored) {
      const ttl = entry.status === "working" ? WORKING_TTL : hasLocalWork(entry) ? IDLE_DIRTY_TTL : IDLE_CLEAN_TTL;
      if (now - entry.updated > ttl) expired.push(key);
      else entries.set(key, entry);
    }
    if (expired.length) await this.ctx.storage.delete(expired);
    return entries;
  }

  async save(entries, entry) {
    const key = entryKey(entry.who, entry.session);
    if (!entries.has(key) && entries.size >= MAX_ENTRIES) {
      // Full: evict the entry that has gone longest without an update.
      const oldest = [...entries].sort((a, b) => a[1].updated - b[1].updated)[0][0];
      entries.delete(oldest);
      await this.ctx.storage.delete(oldest);
    }
    entries.set(key, entry);
    await this.ctx.storage.put(key, entry);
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
      git: { files: lines(files, MAX_FILES, 200), commits: [], commitFiles: [], base: "" },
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
    git: {
      // Files with uncommitted changes.
      files: lines(field("files"), MAX_FILES, 200),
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

// Entries stored by earlier versions have no commits, or commits as plain strings.
const commitsOf = (e) => (e.commits ?? []).map((c) => (typeof c === "string" ? { title: c, body: "" } : c));
const commitFilesOf = (e) => e.commitFiles ?? [];
const hasLocalWork = (e) => e.files.length > 0 || commitsOf(e).length > 0;

const entryKey = (who, session) => `e:${who}:${session}`;

function age(ms) {
  const minutes = Math.round(ms / 60_000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes}m ago`;
  return `${Math.floor(minutes / 60)}h${minutes % 60}m ago`;
}

// Render the board as text. With forAgent set, the caller's own entries are
// left out and an instruction for the agent is appended.
function render(entries, now, who, forAgent) {
  const rows = [...entries.values()]
    .filter((e) => !forAgent || e.who !== who)
    .sort((a, b) => b.updated - a.updated);
  if (!rows.length) return "";

  const out = rows.map((e) => {
    const commits = commitsOf(e);
    const local = [];
    if (e.files.length) local.push("uncommitted changes");
    if (commits.length) local.push(`${commits.length} commit${commits.length === 1 ? "" : "s"} not pushed`);
    const state = [e.status === "working" ? "working now" : "finished", ...local].join(", ");
    const you = !forAgent && e.who === who ? " (you)" : "";
    const detail = [];
    if (e.files.length) detail.push(`    uncommitted files: ${e.files.join(", ")}`);
    if (commits.length) {
      detail.push("    commits not pushed:");
      commits.forEach((c, i) => {
        detail.push(`      ${c.title}`);
        // Every body line is indented, so a commit message cannot pass for a board entry.
        if (c.body && (!forAgent || i < AGENT_COMMIT_BODIES)) {
          detail.push(...c.body.split("\n").map((line) => `          ${line}`.trimEnd()));
        }
      });
      if (commitFilesOf(e).length) detail.push(`    files in those commits: ${commitFilesOf(e).join(", ")}`);
    }
    if (e.base && hasLocalWork(e)) detail.push(`    based on: ${e.base}`);
    return [`- ${e.who}${you} [${state}, ${age(now - e.updated)}]: ${e.summary}`, ...detail].join("\n");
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
