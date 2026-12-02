import "./style.css";
import { api, ApiError, isConfigured, type ChunkStatus } from "./api";
import { type Chunk, takeChunks, type TakeMode } from "./chunker";

type LocalStatus = "sending" | ChunkStatus["status"];

interface Sent {
  seq: number;
  text: string;
  kind: Chunk["kind"];
  status: LocalStatus;
  note?: string | null;
}

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

const token = location.hash.replace(/^#/, "").trim();
const views = { landing: $("landing"), editor: $("editor"), expired: $("expired") };
const input = $<HTMLTextAreaElement>("input");
const queueList = $<HTMLOListElement>("queue");
const noteTitle = $("note-title");
const ipadDot = $("ipad-dot");
const ipadLabel = $("ipad-label");
const banner = $("banner");
const tidyToggle = $<HTMLInputElement>("tidy");
const sendButton = $<HTMLButtonElement>("send-now");
const counts = $("counts");
const expiresLabel = $("expires");

const seqKey = `ghost-ink-seq-${token.slice(0, 10)}`;
let nextSeq = 1;
let atLineStart = true;
const sent: Sent[] = [];
const outbox: Sent[] = [];
let sending = false;
let pauseTimer: number | undefined;
let pollTimer: number | undefined;
let tidyChain: Promise<void> = Promise.resolve();

function show(view: keyof typeof views) {
  for (const [name, el] of Object.entries(views)) el.hidden = name !== view;
}

function setBanner(text: string | null, tone: "info" | "warn" = "info") {
  banner.hidden = !text;
  banner.textContent = text ?? "";
  banner.dataset.tone = tone;
}

function setIpadOnline(online: boolean) {
  ipadDot.dataset.online = String(online);
  ipadLabel.textContent = online ? "iPad connected" : "Waiting for iPad…";
}

// ---------------------------------------------------------------------------
// Typing → chunks
// ---------------------------------------------------------------------------

function process(mode: TakeMode) {
  const before = input.value;
  if (tidyToggle.checked) {
    // With AI tidy-up on, whole paragraphs go out once a line is finished (or on "Send now").
    if (mode === "pause") return;
    const cut = mode === "flush" ? before.length : before.lastIndexOf("\n") + 1;
    if (cut <= 0 || !before.slice(0, cut).trim()) return;
    const paragraph = before.slice(0, cut);
    replaceInput(before, before.slice(cut));
    tidyChain = tidyChain.then(() => sendTidied(paragraph));
    return;
  }
  const result = takeChunks(before, atLineStart, mode);
  if (result.chunks.length === 0) return;
  atLineStart = result.atLineStart;
  replaceInput(before, result.rest);
  for (const chunk of result.chunks) enqueue(chunk);
}

/** Removes sent text from the front of the box without disturbing the cursor. */
function replaceInput(before: string, rest: string) {
  const removed = before.length - rest.length;
  if (removed <= 0) return;
  const start = Math.max(0, input.selectionStart - removed);
  const end = Math.max(0, input.selectionEnd - removed);
  input.value = rest;
  input.setSelectionRange(start, end);
}

async function sendTidied(paragraph: string) {
  const text = paragraph.trim();
  if (!text) return;
  let cleaned = text;
  try {
    setBanner("Tidying with AI…");
    cleaned = (await api.tidy(token, text)).text || text;
    setBanner(null);
  } catch (e) {
    setBanner(e instanceof ApiError ? e.message : "Couldn't tidy that; sending as typed.", "warn");
  }
  const result = takeChunks(cleaned + "\n", true, "flush");
  atLineStart = true;
  for (const chunk of result.chunks) enqueue(chunk);
}

function enqueue(chunk: Chunk) {
  const item: Sent = { seq: nextSeq++, text: chunk.text, kind: chunk.kind, status: "sending" };
  sessionStorage.setItem(seqKey, String(nextSeq));
  sent.push(item);
  outbox.push(item);
  render();
  void drain();
  schedulePoll(800);
}

// ---------------------------------------------------------------------------
// Sending (in order, with retries)
// ---------------------------------------------------------------------------

async function drain() {
  if (sending) return;
  sending = true;
  let delay = 1000;
  while (outbox.length > 0) {
    const item = outbox[0];
    try {
      const res = await api.send(token, item.seq, item.text, item.kind);
      item.status = item.status === "sending" ? "queued" : item.status;
      setIpadOnline(res.ipadOnline);
      outbox.shift();
      delay = 1000;
      setBanner(null);
      render();
    } catch (e) {
      const err = e instanceof ApiError ? e : new ApiError("Network error", 0);
      if (err.expired) {
        expire();
        break;
      }
      if (!err.retryable) {
        item.status = "failed";
        item.note = err.message;
        outbox.shift();
        render();
        continue;
      }
      setBanner(err.message, "warn");
      await new Promise((r) => setTimeout(r, delay));
      delay = Math.min(delay * 2, 15000);
    }
  }
  sending = false;
}

// ---------------------------------------------------------------------------
// Status from the iPad
// ---------------------------------------------------------------------------

function schedulePoll(ms: number) {
  window.clearTimeout(pollTimer);
  pollTimer = window.setTimeout(poll, ms);
}

async function poll() {
  try {
    const info = await api.status(token);
    setIpadOnline(info.ipadOnline);
    const bySeq = new Map(info.chunks.map((c) => [c.seq, c]));
    for (const item of sent) {
      const remote = bySeq.get(item.seq);
      if (remote) {
        item.status = remote.status;
        item.note = remote.note;
      }
    }
    render();
    const busy = sent.some((s) => s.status === "sending" || s.status === "queued" || s.status === "writing");
    schedulePoll(busy ? 1000 : 5000);
  } catch (e) {
    if (e instanceof ApiError && e.expired) return expire();
    schedulePoll(5000);
  }
}

// ---------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------

const STATUS_LABEL: Record<LocalStatus, string> = {
  sending: "Sending",
  queued: "Queued",
  writing: "Writing…",
  done: "On the page",
  skipped: "Skipped",
  failed: "Failed",
};

function render() {
  const recent = sent.slice(-60);
  queueList.replaceChildren(
    ...recent.map((item) => {
      const li = document.createElement("li");
      li.dataset.status = item.status;
      li.dataset.kind = item.kind;
      const text = document.createElement("span");
      text.className = "text";
      text.textContent = item.kind === "bullet" ? `• ${item.text}` : item.text;
      const pill = document.createElement("span");
      pill.className = "pill";
      pill.textContent = STATUS_LABEL[item.status];
      if (item.note) pill.title = item.note;
      li.append(text, pill);
      return li;
    }),
  );
  queueList.scrollTop = queueList.scrollHeight;
  const waiting = sent.filter((s) => s.status === "sending" || s.status === "queued").length;
  const done = sent.filter((s) => s.status === "done").length;
  counts.textContent = sent.length ? `${done} written · ${waiting} waiting` : "";
}

function expire() {
  show("expired");
  window.clearTimeout(pollTimer);
}

// ---------------------------------------------------------------------------
// Start
// ---------------------------------------------------------------------------

async function start() {
  if (!token) return show("landing");
  if (!isConfigured) {
    show("landing");
    setBanner("This companion page isn't connected to a Ghost Ink server yet.", "warn");
    return;
  }
  try {
    const info = await api.join(token);
    noteTitle.textContent = info.noteTitle || "Untitled";
    document.title = `Typing into ${info.noteTitle || "your notes"} · Ghost Ink`;
    expiresLabel.textContent = `Link expires ${new Date(info.expiresAt).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}`;
    nextSeq = Math.max(info.nextSeq, Number(sessionStorage.getItem(seqKey) ?? 1));
    atLineStart = true;
    setIpadOnline(info.ipadOnline);
    show("editor");
    input.focus();
    schedulePoll(1500);
  } catch (e) {
    if (e instanceof ApiError && e.expired) return expire();
    show("editor");
    setBanner(e instanceof Error ? e.message : "Couldn't connect.", "warn");
    window.setTimeout(start, 4000);
  }
}

input.addEventListener("input", () => {
  process("auto");
  window.clearTimeout(pauseTimer);
  pauseTimer = window.setTimeout(() => process("pause"), 1300);
});

input.addEventListener("keydown", (event) => {
  if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
    event.preventDefault();
    process("flush");
  }
});

sendButton.addEventListener("click", () => {
  process("flush");
  input.focus();
});

tidyToggle.addEventListener("change", () => {
  localStorage.setItem("ghost-ink-tidy", tidyToggle.checked ? "1" : "0");
});
tidyToggle.checked = localStorage.getItem("ghost-ink-tidy") === "1";

window.addEventListener("beforeunload", (event) => {
  if (outbox.length > 0 || input.value.trim()) event.preventDefault();
});

window.addEventListener("hashchange", () => location.reload());

void start();
