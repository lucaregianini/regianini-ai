// Web UI. Plain JS, no dependencies (Markdown lives in markdown.js).
const $ = (id) => document.getElementById(id);
const APP_NAME = document.querySelector('meta[name="app-name"]').content;
const PREFIX = "localai-chat-";
const narrow = matchMedia("(max-width: 820px)");

let models = [];
let online = null; // null until the first check finishes
let currentModel = localStorage.getItem("ai-model") || ""; // these two belong to what's open, see dressModel()
let think = localStorage.getItem("localai-think") !== "off";
let standard = { model: currentModel, think }; // for a new chat or session: the last ones picked
let apiKey = localStorage.getItem("localai-key") || "";
const renamed = []; // [old, new] ids of files, see modernize()
let chats = loadChats();
let current = null; // the open chat, or null for a new one
// A temporary chat has `temporary` set and is only ever in `current`, never in `chats`, so nothing that saves, lists or syncs chats sees it.
let startsTemporary = false; // what a new chat will be
const drafts = new Map(); // chat id -> text not sent yet
const running = new Map(); // chat id -> AbortController
const views = new WeakMap(); // message -> its DOM parts

const icon = (name) => {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("class", "icon");
  svg.setAttribute("aria-hidden", "true");
  const use = document.createElementNS("http://www.w3.org/2000/svg", "use");
  use.setAttribute("href", "#i-" + name);
  svg.append(use);
  return svg;
};
const el = (tag, cls, ...children) => {
  const n = document.createElement(tag);
  if (cls) n.className = cls;
  if (tag === "button") n.type = "button";
  n.append(...children);
  return n;
};

// ---- Saved chats (one localStorage entry each; sync.js brings them to the person's other devices) ----
function loadChats() {
  const found = [];
  for (let i = 0; i < localStorage.length; i++) {
    const key = localStorage.key(i);
    if (!key.startsWith(PREFIX)) continue;
    try {
      const chat = JSON.parse(localStorage.getItem(key));
      if (!chat.id || !Array.isArray(chat.messages)) continue;
      // The page was closed while this answer was being written.
      for (const m of chat.messages) if (m.live) { m.live = false; m.stopped = true; }
      modernize(chat, key);
      found.push(chat);
    } catch { /* skip an entry we can't read, but leave it in place */ }
  }
  return found;
}
/** Older versions had other ids. Now a chat has the same one on every device. */
function modernize(chat, key) {
  if (IDENT.test(chat.id) && chat.messages.every((m) => m.id)) return;
  for (const m of chat.messages) {
    m.id ??= newID();
    for (const f of m.files || []) if (!IDENT.test(f.id)) { const old = f.id; f.id = newID(); renamed.push([old, f.id]); }
  }
  if (!IDENT.test(chat.id)) chat.id = newID();
  try { localStorage.setItem(PREFIX + chat.id, JSON.stringify(chat)); } catch { return; }
  if (key !== PREFIX + chat.id) localStorage.removeItem(key);
}
/** `isChange` is false for what came from the PC, or for an answer that's still being written. */
function saveChat(chat, isChange = true) {
  if (!chats.includes(chat)) return;
  if (isChange) Sync.touch(chat);
  store(chat);
}
function store(chat) {
  try {
    localStorage.setItem(PREFIX + chat.id, JSON.stringify(chat));
  } catch {
    toast("This browser’s storage is full. Delete old chats to save new ones.");
  }
}

// ---- Server ----
async function api(path, options = {}) {
  const headers = { ...options.headers };
  if (apiKey) headers.Authorization = "Bearer " + apiKey;
  let res;
  try {
    res = await fetch(path, { ...options, headers });
  } catch (err) {
    if (err.name === "AbortError") throw err;
    throw Object.assign(new Error(`Can’t reach your PC. Check that it’s on and ${APP_NAME} is running.`), { offline: true });
  }
  if (res.ok) return res;
  if (res.status === 401) {
    askForKey();
    throw Object.assign(new Error("Every device needs its own key. Get a code on your PC to connect this one."), { locked: true });
  }
  const body = await res.json().catch(() => ({}));
  throw new Error(explain(body.error || `The server answered with error ${res.status}.`));
}
function explain(message) {
  if (/cannot reach ollama/i.test(message)) return "Ollama isn’t running on your PC. Start it, then try again.";
  if (/not found/i.test(message) && /model/i.test(message)) return "This model isn’t on your PC anymore. Pick another one in the message box.";
  return message;
}

let checking = null;
function refresh() {
  return (checking ??= (async () => {
    try {
      const res = await api("/api/models", { signal: AbortSignal.timeout?.(8000) });
      models = (await res.json()).models || [];
      online = true;
      if (models.length && !models.some((m) => m.name === standard.model)) standard.model = models[0].name;
      setStatus("ok", "Online", null);
      if (!models.length) setStatus("down", "No models", ["No models yet", "Download one in Ollama on your PC, then try again."]);
    } catch (err) {
      online = false;
      const offline = err.offline || err.name === "TimeoutError";
      setStatus("down", offline ? "Can’t reach your PC" : /Ollama/.test(err.message) ? "Ollama is not running" : "Not connected",
        [offline ? "Can’t reach your PC" : err.locked ? "Connect this device" : "Not ready yet", offline ? `Check that it’s on and ${APP_NAME} is running.` : err.message]);
    }
    dressModel();
    renderModels();
    updateSend();
    checking = null;
  })());
}
function setStatus(state, text, notice) {
  $("status").dataset.state = state;
  $("dock").classList.toggle("asleep", state === "down");
  if (state === "down") openStats(false);
  if ($("status-text").textContent !== text) $("status-text").textContent = text;
  $("offline").hidden = !notice;
  if (notice) [$("offline-title").textContent, $("offline-text").textContent] = notice;
}

// ---- How busy the PC is, behind "Online" ----
let statsTimer = 0;
function openStats(open) {
  if (open === $("stats").classList.contains("open")) return;
  $("stats").classList.toggle("open", open);
  $("stats").inert = !open;
  $("status").setAttribute("aria-expanded", open);
  clearInterval(statsTimer);
  if (open) { loadStats(); statsTimer = setInterval(() => { if (!document.hidden) loadStats(); }, 2000); }
}
const gigabytes = (n) => (n / 2 ** 30).toFixed(1);
async function loadStats() {
  let s;
  try { s = await (await api("/api/stats")).json(); } catch { return; }
  $("stats-name").textContent = s.gpuName || "Your PC";
  $("stats-model").textContent = s.model ? `${s.model} is loaded` : "No model loaded";
  const rows = [
    ["Graphics card", s.gpu, s.gpu === undefined ? "" : `${s.gpu}%${s.gpuTemperature ? ` · ${s.gpuTemperature} °C` : ""}`],
    ["Video memory", (100 * s.vramUsed) / s.vramTotal, `${gigabytes(s.vramUsed)} of ${Math.round(s.vramTotal / 2 ** 30)} GB`],
    ["Memory", (100 * s.ramUsed) / s.ramTotal, `${gigabytes(s.ramUsed)} of ${Math.round(s.ramTotal / 2 ** 30)} GB`],
    ["Processor", s.cpu, `${s.cpu}%`],
  ].filter(([, share]) => Number.isFinite(share));
  const box = $("stats-rows");
  if (box.children.length !== rows.length) box.replaceChildren(...rows.map(([name]) => el("div", "stat", el("span", "", name), el("b", ""), el("i", "meter", el("i", "")))));
  rows.forEach(([, share, text], i) => {
    box.children[i].children[1].textContent = text;
    box.children[i].querySelector(".meter > i").style.transform = `scaleX(${Math.min(1, share / 100)})`;
    box.children[i].classList.toggle("full", share > 92 && i > 0);
  });
}
$("status").addEventListener("click", () => online && openStats(!$("stats").classList.contains("open")));

// ---- Models ----
function modelLabel(name) {
  const known = models.find((m) => m.name === name)?.label;
  return known || name.split("/").pop().replace(/:latest$/, "").replace(/-GGUF/i, "").replace(":", " ") || "No model";
}
// Every chat and session keeps its own model and Think First. A session's are on the PC as soon as something is sent.
const setups = () => { try { return JSON.parse(localStorage.getItem("localai-setups")) || {}; } catch { return {}; } };
const isTemporary = (key) => !!current?.temporary && current.id === key;
function keepSetup(key, setup) {
  if (isTemporary(key)) return void (current.setup = setup);
  const all = setups();
  if (setup) all[key] = setup; else delete all[key];
  for (const id of Object.keys(all)) if (!id.startsWith("code-") && !chats.some((c) => c.id === id)) delete all[id]; // chats that are gone
  try { localStorage.setItem("localai-setups", JSON.stringify(all)); } catch { /* full, which saving a chat reports */ }
}
function setupOf(key, otherwise) {
  const found = (isTemporary(key) ? current.setup : key && setups()[key]) || otherwise || standard;
  return models.length && !models.some((m) => m.name === found.model) ? { ...found, model: standard.model } : found; // it's not on the PC anymore
}
/** The model stays with this chat, whatever others use later. */
function settle(chat) { if (chat && !chat.temporary && standard.model && !setups()[chat.id]) keepSetup(chat.id, standard); }
const openKey = () => (Code.on ? Code.openID && "code-" + Code.openID : current?.id);
/** Shows the model of the chat or session that's open. */
function dressModel() {
  const { model, think: thinks } = setupOf(openKey(), Code.on && Code.setup);
  if (model !== currentModel) { currentModel = model; renderModels(); }
  if (thinks !== think) { think = thinks; drawThink(); }
}
function pickSetup(change) {
  standard = { model: currentModel, think, ...change };
  localStorage.setItem("ai-model", standard.model);
  localStorage.setItem("localai-think", standard.think ? "on" : "off");
  if (openKey()) keepSetup(openKey(), standard);
  dressModel();
}
function renderModels() {
  $("model-name").textContent = currentModel ? modelLabel(currentModel) : online === false ? "Offline" : "No model";
  if (currentModel && !models.length) $("model-name").textContent = online === false ? "Offline" : "Loading…";
  const menu = $("model-list");
  const hadFocus = menu.contains(document.activeElement);
  menu.replaceChildren();
  if (!models.length) menu.append(el("p", "", online ? "No models on your PC yet." : "Models appear here once your PC is reachable."));
  for (const m of models) {
    const info = m.about || [m.details?.parameter_size, m.size ? (m.size / 1e9).toFixed(1) + " GB" : ""].filter(Boolean).join(" · ");
    const b = el("button", "", el("span", "", modelLabel(m.name), el("small", "", info)), icon("check"));
    b.setAttribute("role", "option");
    b.setAttribute("aria-selected", m.name === currentModel);
    b.addEventListener("click", () => {
      pickSetup({ model: m.name });
      openMenu(false);
      $("model-button").focus();
    });
    menu.append(b);
  }
  if (hadFocus) menu.querySelector('[aria-selected="true"]')?.focus();
}
function openMenu(open) {
  $("model-menu").classList.toggle("open", open);
  $("model-menu").inert = !open;
  $("model-button").setAttribute("aria-expanded", open);
  if (open) $("model-menu").querySelector('[aria-selected="true"]')?.focus({ preventScroll: true });
}

// ---- Sidebar ----
const recents = el("h2", "", "Recents"), pinnedTitle = el("h2", "", "Pinned");
const rows = new Map(); // keep rows between renders so they don't replay their animation
const codingTitle = el("h2", "", "Work"), moreSessions = el("button", "text-btn more-sessions");
const FEW = 5;
let showsAllSessions = false;
moreSessions.addEventListener("click", () => { showsAllSessions = !showsAllSessions; renderChats(); });

/** Pinned chats, coding sessions, then the rest. All in one list. */
function renderChats() {
  const list = $("chats"), query = $("search").value.trim().toLowerCase();
  const match = (c) => Sync.isMine(c) && (!query || c.title.toLowerCase().includes(query) || c.messages.some((m) => m.content.toLowerCase().includes(query)));
  const mine = chats.filter(match).sort((a, b) => !!b.pinned - !!a.pinned || b.updated - a.updated);
  const pinned = mine.filter((c) => c.pinned), recent = mine.filter((c) => !c.pinned);
  const sessions = Code.list.filter((s) => !query || s.title.toLowerCase().includes(query) || s.folder.toLowerCase().includes(query));
  const nodes = [];
  if (pinned.length) nodes.push(pinnedTitle, ...pinned.map(chatRow));
  if (sessions.length) nodes.push(codingTitle, ...(query || showsAllSessions ? sessions : sessions.slice(0, FEW)).map(sessionRow));
  if (!query && sessions.length > FEW) {
    moreSessions.textContent = showsAllSessions ? "Show fewer" : `Show all ${sessions.length}`;
    nodes.push(moreSessions);
  }
  if (recent.length) nodes.push(recents, ...recent.map(chatRow));
  if (!nodes.length) nodes.push(el("p", "none", query ? "Nothing matches that." : "Your chats will show up here."));
  $("new-chat").toggleAttribute("aria-current", !Code.on && !current);
  if (nodes.length !== list.children.length || nodes.some((n, i) => n !== list.children[i])) {
    const focused = document.activeElement;
    list.replaceChildren(...nodes);
    if (list.contains(focused)) focused.focus({ preventScroll: true });
  }
}
function openChat(chat, options) { Code.enter(false); show(chat, options); }
function chatRow(chat) {
  let row = rows.get(chat.id);
  if (!row) {
    const open = el("button", "chat-open"), more = el("button", "chat-delete chat-more", icon("more"));
    const mine = () => chats.find((c) => c.id === chat.id);
    open.addEventListener("click", () => { openChat(mine()); if (narrow.matches) setSidebar(false); });
    open.addEventListener("dblclick", () => renameChat(mine()));
    more.addEventListener("click", () => openChatMenu(mine(), more));
    row = el("div", "chat-row", open, more);
    row.addEventListener("contextmenu", (e) => { e.preventDefault(); openChatMenu(mine(), more); });
    rows.set(chat.id, row);
  }
  row.children[0].textContent = row.children[0].title = chat.title;
  row.children[1].setAttribute("aria-label", "More for " + chat.title);
  row.children[1].setAttribute("aria-haspopup", "menu");
  row.toggleAttribute("aria-current", !Code.on && chat === current);
  const busy = running.has(chat.id) || Sync.isElsewhere(chat.id);
  row.classList.toggle("busy", busy);
  row.querySelector(".live")?.remove();
  if (busy) row.append(el("span", "live"));
  return row;
}
function sessionRow(s) {
  let row = rows.get(s.id);
  if (!row) {
    const open = el("button", "chat-open"), del = el("button", "chat-delete", icon("trash"));
    open.append(el("span", ""), el("small", ""));
    open.addEventListener("click", () => { Code.enter(true); Code.open(s.id); if (narrow.matches) setSidebar(false); });
    del.addEventListener("click", () => {
      if (!del.classList.contains("sure")) { del.classList.add("sure"); del.setAttribute("aria-label", "Tap again to delete"); setTimeout(() => del.classList.remove("sure"), 3000); return; }
      Code.remove(s);
    });
    row = el("div", "chat-row session", open, del);
    rows.set(s.id, row);
  }
  const [name, where] = row.children[0].children;
  name.textContent = s.title;
  where.textContent = s.state === "asking" ? "Needs OK" : s.state === "working" ? "Working…" : Code.base(s.folder);
  row.children[0].title = `${s.title}\n${Code.base(s.folder)} on ${s.computerName}`;
  if (!row.children[1].classList.contains("sure")) row.children[1].setAttribute("aria-label", "Delete " + s.title);
  row.dataset.state = s.state;
  row.toggleAttribute("aria-current", Code.on && s.id === Code.openID);
  return row;
}
function setSidebar(open, remember = true) {
  document.body.classList.toggle("closed", !open);
  document.querySelector(".page").inert = open && narrow.matches;
  if (remember && !narrow.matches) localStorage.setItem("localai-sidebar", open ? "open" : "closed");
}
function removeChat(chat) {
  running.get(chat.id)?.abort();
  chats = chats.filter((c) => c !== chat);
  localStorage.removeItem(PREFIX + chat.id);
  Sync.gone(chat);
  const wasOpen = chat === current;
  if (wasOpen) show(null); else renderChats();
  toast("Chat deleted", () => {
    Sync.back(chat);
    chats.push(chat);
    saveChat(chat);
    if (wasOpen && !current) show(chat); else renderChats();
  });
}

// ---- Pin, rename and share ----
let menuChat = null;
function openChatMenu(chat, from) {
  const menu = $("chat-menu");
  if (menuChat === chat) return closeChatMenu();
  menuChat = chat;
  $("chat-pin").lastChild.textContent = chat.pinned ? "Unpin" : "Pin";
  $("chat-share").hidden = !navigator.share;
  const box = from.getBoundingClientRect();
  const below = box.bottom + 260 < innerHeight;
  menu.style.top = (below ? box.bottom + 4 : box.top - menu.offsetHeight - 4) + "px";
  menu.style.left = Math.max(8, Math.min(box.right - 216, innerWidth - 232)) + "px";
  menu.style.transformOrigin = below ? "90% 0" : "90% 100%";
  menu.classList.add("open");
  menu.inert = false;
  $("chat-pin").focus({ preventScroll: true });
}
function closeChatMenu(refocus) {
  if (!menuChat) return;
  if (refocus) rows.get(menuChat.id)?.children[1].focus({ preventScroll: true });
  menuChat = null;
  $("chat-menu").classList.remove("open");
  $("chat-menu").inert = true;
}
function renameChat(chat) {
  const open = rows.get(chat.id).children[0], box = el("input", "chat-rename");
  box.value = chat.title;
  box.maxLength = 80;
  box.setAttribute("aria-label", "Chat name");
  open.hidden = true;
  open.after(box);
  box.focus();
  box.select();
  let isDone = false;
  const done = (keep) => {
    if (isDone) return;
    isDone = true;
    box.remove();
    open.hidden = false;
    const title = box.value.trim();
    if (!keep || !title || title === chat.title) return;
    Object.assign(chat, { title, named: true, titleAt: Date.now() });
    saveChat(chat);
    if (chat === current && !Code.on) document.title = `${title} – ${APP_NAME}`;
    renderChats();
  };
  box.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.isComposing) done(true); else if (e.key === "Escape") { e.stopPropagation(); done(false); } });
  box.addEventListener("blur", () => done(true));
}
/** The chat as text anyone can read. Only what was said, not the thinking. */
const asShared = (chat) => `# ${chat.title}\n\n` + chat.messages.filter((m) => m.content || m.files?.length)
  .map((m) => `**${m.role === "user" ? Sync.me?.name || "Me" : APP_NAME}:** ${(m.files || []).map((f) => `[${f.name}] `).join("")}${m.content}`).join("\n\n");
for (const [id, does] of [
  ["chat-pin", (chat) => { chat.pinned = !chat.pinned; chat.pinnedAt = Date.now(); saveChat(chat); renderChats(); }],
  ["chat-name", renameChat],
  ["chat-share", (chat) => navigator.share({ title: chat.title, text: asShared(chat) }).catch(() => {})],
  ["chat-copy", async (chat) => { await copyText(asShared(chat), $("chat-copy")); toast("Chat copied. Paste it anywhere."); }],
  ["chat-file", (chat) => {
    const link = el("a", "");
    link.href = URL.createObjectURL(new Blob([asShared(chat)], { type: "text/markdown" }));
    link.download = (chat.title.replace(/[^\p{L}\p{N} _-]/gu, "").trim() || "Chat") + ".md";
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 10000);
  }],
  ["chat-remove", removeChat],
]) $(id).addEventListener("click", () => { const chat = menuChat; closeChatMenu(true); does(chat); });

let toastTimer, toastUndo;
function toast(text, undo) {
  clearTimeout(toastTimer);
  toastUndo = undo;
  $("toast-text").textContent = text;
  $("toast-action").textContent = undo ? "Undo" : "Dismiss";
  $("toast").classList.add("show");
  $("toast").inert = false;
  toastTimer = setTimeout(hideToast, 7000);
}
function hideToast() { $("toast").classList.remove("show"); $("toast").inert = true; }

// ---- Sky, and the head behind the message box ----
const calm = matchMedia("(prefers-reduced-motion: reduce)");
function paintSky() {
  const hour = new Date().getHours();
  document.documentElement.dataset.sky = hour < 5 || hour > 21 ? "night" : hour < 12 ? "morning" : hour < 18 ? "day" : "evening";
}
const buddy = $("buddy");
const pulse = (node, cls, ms) => { node.classList.remove(cls); void node.offsetWidth; node.classList.add(cls); setTimeout(() => node.classList.remove(cls), ms); };
function lookAt(x, y) { // where on the screen; the eyes move a few units that way
  const box = buddy.getBoundingClientRect();
  const dx = x - (box.left + box.width / 2), dy = y - (box.top + box.height / 2), far = Math.hypot(dx, dy) || 1;
  const reach = Math.min(1, far / 160);
  buddy.style.setProperty("--gx", (dx / far) * 7 * reach + "px");
  buddy.style.setProperty("--gy", (dy / far) * 4 * reach + "px");
  buddy.style.setProperty("--tilt", (dx / far) * 5 * reach + "deg");
}
const caretCopy = el("div", "caret-copy");
caretCopy.setAttribute("aria-hidden", "true");
document.body.append(caretCopy);
function lookAtText() {
  const i = $("input"), box = i.getBoundingClientRect(), style = getComputedStyle(i);
  // A textarea doesn't say where its cursor is, so the same text is laid out the same way in a hidden copy.
  for (const name of ["font", "letterSpacing", "lineHeight", "padding", "border", "boxSizing", "tabSize"]) caretCopy.style[name] = style[name];
  caretCopy.style.width = i.clientWidth + "px";
  const caret = document.createElement("span");
  caret.textContent = "\u200b";
  caretCopy.replaceChildren(i.value.slice(0, i.selectionStart), caret, i.value.slice(i.selectionStart));
  lookAt(box.left + caret.offsetLeft, box.top + caret.offsetTop + caret.offsetHeight / 2 - i.scrollTop);
}
document.addEventListener("selectionchange", () => { if (document.activeElement === $("input") && $("input").value) lookAtText(); });
addEventListener("pointermove", (e) => {
  if (calm.matches || e.pointerType === "touch") return;
  document.querySelector(".sky").style.setProperty("--px", (e.clientX / innerWidth - 0.5).toFixed(3));
  lookAt(e.clientX, e.clientY);
}, { passive: true });
function hop() { pulse($("dock"), "hop", 760); pulse($("dock"), "happy", 1100); }
buddy.addEventListener("click", hop);
(function blink() {
  setTimeout(() => { if (!document.hidden && !calm.matches) pulse(buddy, "blink", 130); blink(); }, 2500 + Math.random() * 4500);
})();
function celebrate() { pulse($("dock"), "celebrate", 1300); hop(); }

// ---- Thread ----
let stick = true; // follow the answer unless the reader scrolled up
const scroller = $("scroller");
function toBottom() { scroller.scrollTop = scroller.scrollHeight; }
function updateLatest() {
  const show = !stick && (Code.on ? !!Code.openID : !!current);
  $("to-latest").classList.toggle("show", show);
  $("to-latest").inert = !show;
}
scroller.addEventListener("scroll", () => {
  stick = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 48;
  updateLatest();
}, { passive: true });

function setHome(home) {
  paintSky();
  dressTemporary();
  $("empty").hidden = !home;
  document.body.classList.toggle("home", home);
}

/** Runs when something else opens. Nothing of the temporary chat stays behind. */
function endTemporary() {
  spoken = spoken.filter((job) => !job.parcel?.temporary && !isTemporary(job.key)); // on its way there
  if (!current?.temporary) return;
  running.get(current.id)?.abort();
  drafts.delete(current.id);
  for (const m of current.messages) for (const f of m.files || []) kept.delete(f.id);
}
/** Whether the next chat is a temporary one. What you already typed stays. */
function startTemporary(on) {
  if (!on) spoken = spoken.filter((job) => !job.parcel?.temporary);
  startsTemporary = on;
  dressTemporary();
  updateSend();
}
function dressTemporary() {
  const isOpen = !!current?.temporary, on = !Code.on && (current ? isOpen : startsTemporary), b = $("temporary");
  b.hidden = Code.on || (!!current && !isOpen);
  b.setAttribute("aria-pressed", on);
  $("temporary-text").hidden = !on;
  $("foot").textContent = on && isOpen ? "Temporary chat. It’s gone when you leave it." : "Runs on your PC. It can make mistakes.";
  Sync.greet();
}

function show(chat, { focus = !narrow.matches } = {}) {
  drafts.set(current?.id, $("input").value);
  if (chat !== current) endTemporary();
  if (chat || current) startsTemporary = false;
  current = chat;
  settle(chat);
  dressModel();
  $("input").value = drafts.get(chat?.id) || "";
  $("thread").replaceChildren(...(chat ? chat.messages.map((m) => buildMessage(chat, m)) : []));
  setHome(!chat);
  document.title = chat ? `${chat.title} – ${APP_NAME}` : APP_NAME;
  stick = true;
  autoGrow();
  toBottom();
  updateLatest();
  renderChats();
  updateSend();
  Sync.followCurrent();
  if (focus) $("input").focus();
}

/** A whole picture, never cropped, that opens large when clicked. */
function photoButton(name, className) {
  const b = el("button", "photo " + className);
  b.type = "button";
  b.disabled = true; // until there is a picture to open
  b.setAttribute("aria-label", "Open " + name);
  b.addEventListener("click", () => openPhoto(b.firstChild, name));
  return b;
}
function showIn(b, jpeg) {
  const picture = el("img", "");
  picture.alt = "";
  picture.src = "data:image/jpeg;base64," + jpeg;
  b.replaceChildren(picture);
  b.disabled = false;
}

let photoFrom = null;
/** Where the small picture is, seen from the large one, so it grows out of it and shrinks back. */
function photoStart() {
  const a = photoFrom.getBoundingClientRect(), b = $("photo-large").getBoundingClientRect();
  if (!a.width || !b.width || matchMedia("(prefers-reduced-motion: reduce)").matches) return { opacity: 0 };
  return { transform: `translate(${a.x + a.width / 2 - b.x - b.width / 2}px, ${a.y + a.height / 2 - b.y - b.height / 2}px) scale(${a.width / b.width})` };
}
async function openPhoto(picture, name) {
  photoFrom = picture;
  $("photo-large").src = picture.src;
  $("photo-large").alt = name;
  await $("photo-large").decode().catch(() => {});
  if ($("photo").open) return;
  $("photo").showModal();
  $("photo-large").animate([photoStart(), {}], { duration: 320, easing: "cubic-bezier(0.2, 0.9, 0.3, 1)" });
}
async function closePhoto() {
  if (!$("photo").open || $("photo").classList.contains("leaving")) return;
  $("photo").classList.add("leaving");
  await $("photo-large").animate([{}, photoStart()], { duration: 200, easing: "ease-in", fill: "forwards" }).finished.catch(() => {});
  $("photo").close();
  $("photo").classList.remove("leaving");
  for (const a of $("photo-large").getAnimations()) a.cancel();
}

function bubble(text, files, enter) {
  const root = el("div", "msg user" + (enter ? " enter" : ""));
  if (files?.length) {
    root.append(el("div", "sent-files", ...files.map((f) => {
      if (f.kind !== "photo") return el("span", "file-chip", icon("file"), el("span", "", f.name));
      const photo = photoButton(f.name, "sent-photo");
      (f.contents ? f.contents() : Sync.contents(f)).then((c) => { if (c?.images) showIn(photo, c.images[0]); }).catch(() => {});
      return photo;
    })));
  }
  if (text) root.append(el("div", "bubble", text));
  return root;
}

function buildMessage(chat, m, enter = false) {
  if (m.role === "user") return bubble(m.content, m.files, enter);

  const v = { root: el("article", "msg assistant" + (enter ? " enter" : "")) };
  v.root.setAttribute("aria-label", APP_NAME);
  v.thinkLabel = el("span");
  v.thinkHead = el("button", "think-head", icon("think"), v.thinkLabel, icon("chevron"));
  v.thinkHead.lastChild.classList.add("chevron");
  v.thinkText = el("div", "think-text");
  v.thinking = el("div", "thinking", v.thinkHead, el("div", "think-body", el("div", "", v.thinkText)));
  v.thinkHead.addEventListener("click", () => { v.open = !v.open; drawMessage(chat, m); });
  v.waitText = el("span");
  v.waiting = el("div", "waiting", v.waitText);
  v.searches = el("div", "searches");
  v.body = el("div", "md");
  v.stopped = el("p", "stopped", "You stopped this answer.");
  v.errorText = el("span");
  const again = el("button", "glass pill", "Try again");
  again.addEventListener("click", () => regenerate(chat, m));
  v.error = el("div", "error", v.errorText, again);
  v.error.setAttribute("role", "alert");
  const copy = el("button", "", icon("copy"), icon("check")), redo = el("button", "", icon("retry"));
  copy.setAttribute("aria-label", "Copy answer"); copy.title = "Copy answer";
  copy.addEventListener("click", () => copyText(m.content, copy));
  redo.setAttribute("aria-label", "Answer again"); redo.title = "Answer again";
  redo.addEventListener("click", () => regenerate(chat, m));
  v.copy = copy;
  v.redo = redo;
  v.actions = el("div", "actions", copy, redo);
  v.root.append(v.thinking, v.searches, v.waiting, v.body, v.stopped, v.error, v.actions);
  views.set(m, v);
  drawMessage(chat, m);
  return v.root;
}

const seconds = (ms) => { const s = Math.max(1, Math.round(ms / 1000)); return s < 60 ? s + "s" : `${Math.floor(s / 60)}m ${s % 60}s`; };

function drawMessage(chat, m) {
  const v = views.get(m);
  if (!v) return;
  const isThinking = m.live && !!m.thinking && !m.content;
  v.thinking.hidden = !m.thinking;
  v.thinking.classList.toggle("live", isThinking);
  v.thinking.classList.toggle("open", !!v.open);
  v.thinkHead.setAttribute("aria-expanded", !!v.open);
  v.thinkLabel.textContent = isThinking ? `Thinking… ${seconds(Date.now() - m.thinkStart)}` : m.thinkMs ? `Thought for ${seconds(m.thinkMs)}` : "Thoughts";
  if (v.open && v.thinkText.textContent !== m.thinking) {
    const t = v.thinkText, follow = t.scrollHeight - t.scrollTop - t.clientHeight < 32;
    t.textContent = m.thinking;
    if (follow && m.live) t.scrollTop = t.scrollHeight;
  }
  v.waiting.hidden = !m.live || !!m.thinking || !!m.content;
  v.waitText.textContent = Date.now() - m.started > 6000 ? "Still working on it. After a break, the first answer can take a minute." : "Getting started…";
  const searches = m.searches || [];
  while (v.searches.children.length < searches.length) v.searches.append(el("div", "search-line", icon("globe"), el("span", "", searches[v.searches.children.length])));
  [...v.searches.children].forEach((line, i) => line.classList.toggle("live", !!m.live && !m.content && i === searches.length - 1));
  Markdown.render(v.body, m.content);
  v.stopped.hidden = !m.stopped;
  v.error.hidden = !m.error;
  v.errorText.textContent = m.error || "";
  v.copy.hidden = !m.content;
  v.redo.hidden = chat.messages[chat.messages.length - 1] !== m || !!m.error;
  v.actions.hidden = v.copy.hidden && v.redo.hidden;
  v.root.classList.toggle("done", !m.live);
}

// ---- Asking ----
const hereKey = () => (Code.on ? (Code.openID ? "code-" + Code.openID : "code") : current?.id); // which message box is open, as in `drafts`
function send() {
  if ($("send").disabled || (current && !Code.on && running.has(current.id))) return;
  if (recording?.recorder.state === "recording") { // done talking: it's sent once it's written down
    Object.assign(recording, { key: hereKey(), parcel: pack() });
    return recording.recorder.stop();
  }
  const job = writingHere();
  if (job) { job.parcel = pack(); return updateSend(); }
  const key = hereKey(), parcel = pack();
  deliver(parcel.text, parcel, key);
}
/** Takes what's in the message box, with the choices made for it. */
function pack() {
  const parcel = { text: $("input").value.trim(), temporary: !Code.on && !current && startsTemporary, files: pending, setup: { model: currentModel, think }, start: Code.start };
  $("input").value = "";
  setPending([]);
  autoGrow(); updateSend();
  return parcel;
}
function putBack({ text, files }, key) {
  if (text) addWords(text, key, true);
  if (files.length) setPending([...files, ...pending]);
  autoGrow(); updateSend();
}
function deliver(text, parcel, key) {
  // A new chat or session opens when it's sent, unless you went on with something else.
  const isHere = () => hereKey() === key && !$("input").value.trim() && !pending.length;
  if (key?.startsWith("code")) {
    return Code.send(text, parcel.files, { id: key.slice(5), setup: parcel.setup, ...parcel.start, isHere }).then((ok) => { if (!ok) putBack({ text, files: parcel.files }, key); });
  }
  ask(text, parcel.files, isTemporary(key) ? current : key && chats.find((c) => c.id === key), parcel.setup, key ? !Code.on && current?.id === key : isHere(), parcel.temporary);
}
function ask(text, attached, chat, setup, opens, temporary) {
  const files = attached.map((f) => ({ id: f.id, name: f.name, kind: f.kind }));
  for (const f of attached) {
    kept.set(f.id, { text: f.text, images: f.images });
    if (!temporary && !chat?.temporary) Files.save(f.id, kept.get(f.id)).catch(() => toast("This browser can’t keep files. They work until you close this page."));
  }
  if (!chat && temporary) { // it always opens, because there is no other way back to it
    current = chat = { id: newID(), temporary, setup, title: "Temporary chat", messages: [] };
    startsTemporary = false;
    opens = !Code.on;
    if (opens) { document.title = `${chat.title} – ${APP_NAME}`; setHome(false); }
  }
  if (!chat) {
    chat = { id: newID(), owner: Sync.me?.id, title: (text || files[0].name).replace(/\s+/g, " ").slice(0, 60), messages: [] };
    chats.push(chat);
    keepSetup(chat.id, setup);
    if (opens) {
      current = chat;
      document.title = `${chat.title} – ${APP_NAME}`;
      setHome(false);
    }
  }
  const before = chat.messages[chat.messages.length - 1];
  const message = { id: newID(), role: "user", content: text, started: Date.now() };
  if (files.length) message.files = files;
  chat.messages.push(message);
  if (opens) {
    if (before) drawMessage(chat, before);
    $("thread").append(buildMessage(chat, message, true));
  }
  answer(chat);
}

function regenerate(chat, m) {
  if (running.has(chat.id) || chat.messages[chat.messages.length - 1] !== m) return;
  chat.messages = chat.messages.slice(0, -1);
  views.get(m)?.root.remove();
  answer(chat);
}

const kept = new Map(); // file contents used since this page opened, also when the database can't keep them
/** A message the way the model gets it: with its files' text in front, and its pictures. */
async function forModel({ role, content, files = [] }) {
  const contents = await Promise.all(files.map(async (f) => ({ name: f.name, ...((await Sync.contents(f).catch(() => null)) || { text: "(This file is no longer on this device.)" }) })));
  const out = { role, content: [...contents.map(asText).filter(Boolean), content].join("\n\n") };
  const images = contents.flatMap((c) => c.images || []);
  if (images.length) out.images = images;
  return out;
}

/** Swaps the first words of the question for a proper title, once the first answer is there. */
/* The start of an answer without formatting marks, for a notification. */
function brief(text) {
  const lines = text.slice(0, 4000).replace(/^```[^]*?(^```|$(?![^]))/gm, "").split("\n").map((l) => l.trim()).filter((l) => l && !/^(#|\||-{3,}|\*{3,})/.test(l));
  const plain = lines.map((l) => l.replace(/^([-*>+]|\d+\.)\s+(\[[ x]\]\s+)?/i, "• ")).join(" ")
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/\*\*|__|`|~~/g, "").replace(/(?<!\w)[*_](\S[^*_]*?)[*_](?!\w)/g, "$1").trim();
  return plain.length > 220 ? plain.slice(0, 220).replace(/\s+\S*$/, "") + "…" : plain;
}

async function nameChat(chat) {
  const first = chat.messages[0];
  try {
    const { title } = await (await api("/api/title", { method: "POST", body: JSON.stringify({ model: setupOf(chat.id).model, text: `${first.content}\n${(first.files || []).map((f) => f.name).join(", ")}` }) })).json();
    if (!title || !chats.includes(chat)) return;
    if (chat.named) return; // got a name in the meantime
    Object.assign(chat, { title, named: true, titleAt: Date.now() });
    saveChat(chat);
    if (chat === current && !Code.on) document.title = `${title} – ${APP_NAME}`;
    renderChats();
  } catch { /* keeps the first words */ }
}

async function answer(chat) {
  const asked = chat.messages.filter((m) => m.content || m.files), setup = setupOf(chat.id);
  const m = { id: newID(), role: "assistant", content: "", thinking: "", live: true, started: Date.now() };
  chat.messages.push(m);
  chat.updated = Date.now();
  await receive(chat, m, async (signal) => {
    const last = asked[asked.length - 1];
    const body = { model: setup.model, messages: await Promise.all(asked.map(forModel)) };
    if (Sync.active() && !chat.temporary) Object.assign(body, { chat: chat.id, reply: m.id, after: last.id, typed: last.content, named: !!chat.named }); // it then goes on when this page is closed
    if (!setup.think) body.think = false; // left out otherwise, so models that can't think still work
    return api("/api/chat", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body), signal });
  });
}

/** Shows an answer that the PC is already writing, from its beginning. */
async function follow(chat) {
  let res;
  const ask = (signal) => api("/api/chat/follow", { method: "POST", body: JSON.stringify({ chat: chat.id }), signal });
  try { res = await ask(); } catch { return Sync.soon(); }
  if (running.has(chat.id)) return res.body.cancel();
  const last = chat.messages[chat.messages.length - 1];
  if (last?.role === "assistant") chat.messages = chat.messages.slice(0, -1); // the part that was here before the page closed
  const m = { id: last?.role === "assistant" ? last.id : newID(), role: "assistant", content: "", thinking: "", live: true, started: Date.now() };
  chat.messages.push(m);
  if (chat === current) $("thread").replaceChildren(...chat.messages.slice(0, -1).map((x) => buildMessage(chat, x)));
  await receive(chat, m, async () => res);
}

async function receive(chat, m, ask) {
  const controller = new AbortController();
  running.set(chat.id, controller);
  if (chat === current) $("thread").append(buildMessage(chat, m, true));
  stick = true;
  toBottom();
  saveChat(chat);
  if (Sync.active()) Sync.now(); // so the question is there when the answer is
  renderChats();
  updateSend();

  let frame = 0, saved = Date.now();
  const draw = () => {
    frame = 0;
    if (chat !== current) return;
    drawMessage(chat, m);
    if (stick) toBottom(); else updateLatest();
  };
  const queue = () => { frame ||= requestAnimationFrame(draw); };
  const clock = setInterval(queue, 1000);

  let finished = false;
  const read = async (res) => {
    const reader = res.body.getReader(), decoder = new TextDecoder();
    controller.signal.addEventListener("abort", () => reader.cancel().catch(() => {}));
    let buffer = "";
    const take = (line) => {
      if (!line.trim()) return;
      let part;
      try { part = JSON.parse(line); } catch { return; }
      if (part.error) throw Object.assign(new Error(explain(part.error)), { final: true });
      if (part.reply) Object.assign(m, { id: part.reply, started: part.started });
      if (part.search) (m.searches ??= []).push(part.search);
      if (part.message?.thinking) {
        m.thinkStart ??= Date.now();
        m.thinking += part.message.thinking;
      }
      if (part.message?.content) {
        if (m.thinking && !m.thinkMs) m.thinkMs = Date.now() - m.thinkStart;
        m.content += part.message.content;
      }
      if (part.done) finished = true;
    };
    for (;;) {
      const { done, value } = await reader.read();
      if (controller.signal.aborted) throw new DOMException("", "AbortError");
      buffer += done ? decoder.decode() : decoder.decode(value, { stream: true });
      const lines = buffer.split("\n");
      buffer = lines.pop();
      lines.forEach(take);
      if (done) { take(buffer); break; }
      queue();
      if (Date.now() - saved > 2000) { saved = Date.now(); saveChat(chat, false); }
    }
  };
  try {
    try { await read(await ask(controller.signal)); } catch (err) {
      if (err.name === "AbortError" || err.final || !Sync.active()) throw err;
      finished = false;
    }
    for (let tries = 0; !finished && Sync.active() && tries < 3; tries++) { // the line dropped, but the PC goes on
      await new Promise((r) => setTimeout(r, 1500));
      if (controller.signal.aborted) throw new DOMException("", "AbortError");
      let res;
      try { res = await api("/api/chat/follow", { method: "POST", body: JSON.stringify({ chat: chat.id }), signal: controller.signal }); } catch (err) { if (err.name === "AbortError") throw err; continue; }
      Object.assign(m, { content: "", thinking: "", searches: undefined, thinkStart: undefined, thinkMs: undefined });
      try { await read(res); } catch (err) { if (err.name === "AbortError" || err.final) throw err; }
    }
    if (!finished) throw new Error("The connection dropped before the answer was finished.");
    if (!m.content) throw new Error("The model finished without writing an answer.");
  } catch (err) {
    if (err.name === "AbortError") {
      m.stopped = true;
      if (Sync.active() && !chat.temporary) Sync.post("chat/stop", { chat: chat.id }).catch(() => {});
    } else {
      m.error = err instanceof TypeError ? "The connection dropped before the answer was finished." : err.message;
      refresh();
    }
  } finally {
    clearInterval(clock);
    if (chat === current && !m.stopped && !m.error && m.content) celebrate();
    cancelAnimationFrame(frame);
    if (m.thinking && !m.thinkMs) m.thinkMs = Date.now() - m.thinkStart;
    m.live = false;
    running.delete(chat.id);
    chat.updated = Date.now();
    saveChat(chat);
    draw();
    renderChats();
    updateSend();
    const naming = !chat.temporary && !chat.named && !m.error && !m.stopped ? nameChat(chat) : Promise.resolve();
    naming.then(() => { // so the notification has the chat's name
      if (!m.stopped && (chats.includes(chat) || chat === current)) Tell.say(chat.title, m.error ? "Your question didn’t get an answer." : chat.temporary ? "Your answer is ready." : brief(m.content), chat.id, () => openChat(chat));
    });
  }
}

function updateSend() {
  const busy = Code.on ? Code.busy : !!current && running.has(current.id), b = $("send");
  $("dock").classList.toggle("busy", busy);
  b.dataset.mode = busy ? "stop" : "send";
  b.setAttribute("aria-label", busy ? "Stop answering" : "Send message");
  const isSpeaking = recording?.recorder.state === "recording", isWriting = !!writingHere();
  if (!isSpeaking) micState(isWriting ? "working" : "idle");
  const waiting = onTheWay();
  if (waiting.length !== drawnWaiting.length || waiting.some((job, i) => job !== drawnWaiting[i])) { drawPending(); autoGrow(); }
  const ready = isSpeaking || isWriting ? pending.every((f) => f.state === "ready") : pending.length && !Code.on ? pending.every((f) => f.state === "ready") : !!$("input").value.trim() && pending.every((f) => f.state === "ready");
  b.disabled = !busy && (!ready || !currentModel);
}

// ---- Photos and files ----
let pending = [];
function setPending(list) { pending = list; drawPending(); }
let drawnWaiting = [];
/** Spoken messages on their way. You can type, or leave, in the meantime. */
function drawWaiting() {
  drawnWaiting = onTheWay();
  return drawnWaiting.map((job) => (job.row ??= (() => {
    const x = el("button", "", icon("close"));
    x.setAttribute("aria-label", "Don’t send it");
    x.addEventListener("click", () => takeBack(job));
    return el("div", "search-line live spoken", icon("mic"), el("span", "", "Writing it down, then sending"), x);
  })()));
}
function drawPending() {
  const waiting = drawWaiting();
  $("files").hidden = !pending.length && !waiting.length;
  $("files").replaceChildren(...pending.map((f) => {
    const x = el("button", "", icon("close"));
    x.setAttribute("aria-label", "Remove " + f.name);
    x.addEventListener("click", () => { setPending(pending.filter((p) => p !== f)); autoGrow(); updateSend(); });
    const isPhoto = f.kind === "photo" && f.images;
    if (isPhoto) showIn(f.button ??= photoButton(f.name, ""), f.images[0]);
    const chip = isPhoto ? el("div", "photo-chip", f.button, x) : el("div", "file-chip " + f.state, icon("file"), el("span", "", f.name, el("small", "", f.state === "reading" ? "Reading…" : f.note || "")), x);
    if (!f.shown) { f.shown = true; chip.classList.add("enter"); }
    return chip;
  }), ...waiting);
}
async function addFiles(list) {
  for (const file of [...list].slice(0, 10 - pending.length)) {
    const f = { id: newID(), name: file.name || "Photo", state: "reading", kind: file.type.startsWith("image/") ? "photo" : "file" };
    setPending([...pending, f]);
    updateSend();
    try {
      if (file.size > BIGGEST_FILE) throw new Error(`${f.name} is too big. The limit is 20 MB.`);
      if (f.kind === "photo") f.images = [await smallerPhoto(file).catch(() => { throw new Error(`${f.name} can’t be opened. Try a JPEG or PNG.`); })];
      else {
        const read = await (await api("/api/attach", { method: "POST", body: file })).json();
        Object.assign(f, read);
      }
      f.state = "ready";
    } catch (err) {
      pending = pending.filter((p) => p !== f);
      toast(err.message);
    }
    drawPending(); autoGrow(); updateSend();
  }
}
$("photo").addEventListener("click", closePhoto);
$("photo").addEventListener("cancel", (e) => { e.preventDefault(); closePhoto(); });
$("attach").addEventListener("click", () => $("file-input").click());
$("file-input").addEventListener("change", (e) => { addFiles(e.target.files); e.target.value = ""; $("input").focus(); });
$("input").addEventListener("paste", (e) => { if (e.clipboardData.files.length) { e.preventDefault(); addFiles(e.clipboardData.files); } });
addEventListener("dragover", (e) => { if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); $("dock").classList.add("dropping"); } });
addEventListener("dragleave", (e) => { if (!e.relatedTarget) $("dock").classList.remove("dropping"); });
addEventListener("drop", (e) => { e.preventDefault(); $("dock").classList.remove("dropping"); addFiles(e.dataTransfer.files); });

/** Loads the model while the question is still being written. */
let warmed = { model: "", at: 0 };
function warm(speech = false) {
  if (!speech && warmed.model === currentModel && Date.now() - warmed.at < 300000) return;
  // The graphics card holds one model. Loading another now would hold up what's being written.
  const others = [...Code.list.filter((s) => s.state !== "idle").map((s) => s.model), ...[...running.keys()].map((id) => setupOf(id).model)];
  if (!speech && others.some((name) => name !== currentModel)) return;
  warmed = { model: currentModel, at: Date.now() };
  api("/api/warm", { method: "POST", body: JSON.stringify({ model: currentModel, speech }) }).catch(() => {});
}

// ---- Copy (the clipboard API only exists on https and localhost) ----
async function copyText(text, button) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const area = el("textarea");
    area.value = text;
    area.style.cssText = "position:fixed;opacity:0";
    document.body.append(area);
    area.select();
    const ok = document.execCommand("copy");
    area.remove();
    button.focus({ preventScroll: true });
    if (!ok) return toast("Copying didn’t work. Select the text and copy it instead.");
  }
  const isCode = "copyCode" in button.dataset;
  button.classList.add("copied");
  if (isCode) button.textContent = "Copied";
  setTimeout(() => { button.classList.remove("copied"); if (isCode) button.textContent = "Copy"; }, 1600);
}

// ---- Connecting this device with a code from the PC ----
let keyDismissed = false;
function askForKey() { if (!keyDismissed && !$("key-dialog").open) $("key-dialog").showModal(); }
const deviceName = () => {
  const ua = navigator.userAgent;
  const kind = [["iPhone", /iPhone/], ["iPad", /iPad/], ["Android", /Android/], ["Mac", /Mac OS/], ["Windows PC", /Windows/]].find(([, r]) => r.test(ua))?.[0] || "Computer";
  const app = [["Edge", /Edg/], ["Firefox", /Firefox/], ["Chrome", /Chrome|CriOS/], ["Safari", /Safari/]].find(([, r]) => r.test(ua))?.[0] || "browser";
  return `${kind}, ${app}`;
};
$("key-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const error = $("key-error");
  error.hidden = true;
  try {
    const res = await api("/api/pair", { method: "POST", body: JSON.stringify({ code: $("key-input").value, name: deviceName() }) });
    apiKey = (await res.json()).key;
  } catch (err) {
    error.textContent = err.message;
    error.hidden = false;
    $("key-input").select();
    return;
  }
  localStorage.setItem("localai-key", apiKey);
  $("key-input").value = "";
  $("key-dialog").close();
  await checking;
  refresh();
});
$("key-cancel").addEventListener("click", () => $("key-dialog").close());
$("key-dialog").addEventListener("close", () => { keyDismissed = !apiKey; });

// ---- Phones and Macs (only on the PC itself) ----
let waitingForDevice = 0, family = { people: [], pc: "" };
/** Says whose device it is. That person's chats, name and memory then show up on it. */
function personPicker(chosen, label, change) {
  const s = el("select", "", ...[["", "Nobody"], ...family.people.map((p) => [p.id, p.name.split(" ")[0]])].map(([value, text]) => Object.assign(el("option", "", text), { value })));
  s.value = chosen || "";
  s.setAttribute("aria-label", label);
  s.addEventListener("change", async () => { try { await change(s.value); } catch (err) { s.value = chosen || ""; showCodeError(err); } });
  return s;
}
const ago = (seconds) => {
  const days = Math.floor((Date.now() / 1000 - seconds) / 86400);
  return days < 1 ? "Used today" : days === 1 ? "Used yesterday" : `Used ${days} days ago`;
};
async function loadDevices() {
  const [{ devices, remote }, who] = await Promise.all([api("/api/devices").then((r) => r.json()), api("/api/people").then((r) => r.json()).catch(() => ({ people: [], pc: "" }))]);
  family = who;
  $("devices-pc").hidden = !who.people.length;
  $("devices-pc").replaceChildren(el("span", "", "This PC", el("small", "", "Whose chats it shows")), personPicker(who.pc, "Who uses this PC", (person) => Sync.post("people/pc", { person }).then(Sync.now)));
  $("devices-text").textContent = devices.length ? `These can use your AI${remote ? ", at home and away" : ""}. Work lets a device change files and run commands on your computers. It only shows up on devices where it’s on.`
    : "Only this PC can use your AI right now. Add your phone or Mac with a one-time code.";
  $("devices-list").replaceChildren(...devices.sort((a, b) => b.seen - a.seen).map((d) => {
    const b = el("button", "", "Remove");
    b.setAttribute("aria-label", "Remove " + d.name);
    b.addEventListener("click", async () => {
      if (!b.classList.contains("sure")) { b.classList.add("sure"); b.textContent = "Tap to remove"; return; }
      try { await api("/api/devices/remove", { method: "POST", body: JSON.stringify({ id: d.id }) }); await loadDevices(); } catch (err) { showCodeError(err); }
    });
    const code = el("button", "code-switch", el("span", "", "Work"), el("i", "switch"));
    code.setAttribute("role", "switch");
    code.setAttribute("aria-checked", d.code);
    code.setAttribute("aria-label", `${d.name} may use Work`);
    code.addEventListener("click", async () => {
      const on = code.getAttribute("aria-checked") !== "true";
      code.setAttribute("aria-checked", on);
      try { await api("/api/devices/allow", { method: "POST", body: JSON.stringify({ id: d.id, code: on }) }); } catch (err) { code.setAttribute("aria-checked", !on); showCodeError(err); }
    });
    const tools = el("div", "device-tools", code, b);
    if (who.people.length) tools.prepend(personPicker(d.person, `Who uses ${d.name}`, (person) => Sync.post("devices/person", { id: d.id, person })));
    return el("li", "", el("span", "", d.name, el("small", "", d.open ? ago(d.seen) + " · In a browser, so chats stay on it" : ago(d.seen))), tools);
  }));
  return devices;
}
const showCodeError = (err) => { $("devices-text").textContent = err.message; };
function showCode(on) {
  $("devices-main").hidden = on;
  $("devices-code").hidden = !on;
  if (!on) { clearInterval(waitingForDevice); waitingForDevice = 0; $("code").textContent = ""; }
}
$("devices-button").addEventListener("click", async () => {
  if (narrow.matches) setSidebar(false);
  showCode(false);
  $("devices").showModal();
  $("devices-add").focus({ preventScroll: true });
  try { await loadDevices(); } catch (err) { showCodeError(err); }
});
$("devices-add").addEventListener("click", async () => {
  try {
    const before = new Set((await loadDevices()).map((d) => d.id));
    let end = 0;
    const getCode = async (person) => {
      const { code, seconds } = await Sync.post("devices/code", { person });
      $("code").textContent = code;
      end = Date.now() + seconds * 1000;
    };
    await getCode(family.pc);
    $("code-person").hidden = !family.people.length;
    $("code-person").replaceChildren(el("span", "", "Whose is it?"), personPicker(family.pc, "Whose device is it", getCode));
    showCode(true);
    waitingForDevice = setInterval(async () => {
      const devices = await loadDevices().catch(() => []);
      const added = devices.find((d) => !before.has(d.id));
      if (!waitingForDevice || (!added && Date.now() < end)) return;
      showCode(false);
      $("devices-text").textContent = added ? `${added.name} is connected.` : "The code ran out. Add the device again to get a new one.";
    }, 2000);
  } catch (err) { showCodeError(err); }
});
$("code-cancel").addEventListener("click", () => { showCode(false); $("devices-add").focus(); });
$("devices-close").addEventListener("click", () => $("devices").close());
$("devices").addEventListener("close", () => {
  if (waitingForDevice) api("/api/devices/cancel", { method: "POST" }).catch(() => {});
  showCode(false);
});

// ---- Speaking a message. The recording goes to your PC, is turned into text there and is not kept. ----
const MAX_SPEECH = 170; // seconds, a little under the server's limit
let recording = null, isAskingForMic = false;
let placeholder = "";
function micState(state) {
  const b = $("mic");
  b.dataset.state = state;
  b.setAttribute("aria-label", { idle: "Speak your message", listening: "Stop and write it down", working: "Writing down what you said" }[state]);
  placeholder ||= $("input").placeholder;
  $("input").placeholder = { idle: placeholder, listening: "Listening…", working: "Writing it down…" }[state];
  if (state === "idle") Code.placeholder();
}
async function startSpeaking() {
  if (isAskingForMic) return; // a second tap would leave the first recording running
  isAskingForMic = true;
  warm(true);
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true } });
  } catch (err) {
    return toast(err.name === "NotFoundError" ? "No microphone found. Plug one in, then try again." : "The microphone is off for this app. Allow it in your PC’s privacy settings.");
  } finally {
    isAskingForMic = false;
  }
  const audio = new AudioContext(), meter = audio.createAnalyser(), recorder = new MediaRecorder(stream), parts = [];
  audio.createMediaStreamSource(stream).connect(meter);
  const wave = new Float32Array(meter.fftSize);
  const mine = (recording = { recorder, cancelled: false, key: hereKey(), parcel: null });
  let frame = 0;
  const draw = () => {
    meter.getFloatTimeDomainData(wave);
    const loud = Math.sqrt(wave.reduce((sum, x) => sum + x * x, 0) / wave.length);
    $("mic").style.setProperty("--level", Math.min(1, loud * 6).toFixed(2));
    frame = requestAnimationFrame(draw);
  };
  if (!calm.matches) draw();
  const limit = setTimeout(() => recorder.stop(), MAX_SPEECH * 1000);
  recorder.ondataavailable = (e) => parts.push(e.data);
  recorder.onstop = async () => {
    clearTimeout(limit);
    cancelAnimationFrame(frame);
    $("mic").style.setProperty("--level", 0);
    stream.getTracks().forEach((t) => t.stop());
    if (mine.cancelled) { audio.close(); recording = null; micState("idle"); return updateSend(); }
    recording = null;
    micState("idle");
    writeDown(async () => {
      try { return await toWav(await audio.decodeAudioData(await new Blob(parts).arrayBuffer())); } finally { audio.close(); }
    }, mine);
  };
  recorder.start();
  micState("listening");
  updateSend();
}
/** 16 kHz mono WAV, the only thing the server accepts. */
async function toWav(sound) {
  const rate = 16000, offline = new OfflineAudioContext(1, Math.max(1, Math.ceil(sound.duration * rate)), rate), source = offline.createBufferSource();
  source.buffer = sound;
  source.connect(offline.destination);
  source.start();
  const samples = (await offline.startRendering()).getChannelData(0), view = new DataView(new ArrayBuffer(44 + samples.length * 2));
  const word = (at, text) => [...text].forEach((c, i) => view.setUint8(at + i, c.charCodeAt(0)));
  word(0, "RIFF"); view.setUint32(4, 36 + samples.length * 2, true); word(8, "WAVEfmt ");
  view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
  view.setUint32(24, rate, true); view.setUint32(28, rate * 2, true); view.setUint16(32, 2, true); view.setUint16(34, 16, true);
  word(36, "data"); view.setUint32(40, samples.length * 2, true);
  samples.forEach((x, i) => view.setInt16(44 + i * 2, Math.max(-1, Math.min(1, x)) * 32767, true));
  return view.buffer;
}
// What you said and the PC is writing down: {key, parcel}. It goes on when you open another chat.
// With a parcel, Send was pressed, and it's sent as soon as it's written. Without one the words go to the message box.
let spoken = [];
const writingHere = () => spoken.find((job) => job.key === hereKey() && !job.parcel);
const onTheWay = () => spoken.filter((job) => job.key === hereKey() && job.parcel);
const isWorkingOn = (key) => (key?.startsWith("code") ? Code.list.some((s) => "code-" + s.id === key && s.state !== "idle") : running.has(key));
async function writeDown(sound, { key, parcel }) {
  const job = { key, parcel };
  spoken.push(job);
  updateSend();
  let text = "", problem = "";
  try {
    const body = await sound();
    for (let attempt = 1; ; attempt++) { // you may be somewhere else by now, so a short interruption shouldn't lose it
      try { ({ text } = await (await api("/api/transcribe", { method: "POST", headers: { "X-Language": $("language").value }, body })).json()); break; } catch (err) { if (attempt === 3) throw err; }
      await new Promise((r) => setTimeout(r, 2000));
    }
    if (!text) problem = "I didn’t hear anything. Try again a bit closer to the microphone.";
  } catch (err) {
    problem = err.name === "EncodingError" ? "That was too short. Tap, speak, then tap again." : err.message;
  }
  while (!problem && job.parcel && spoken.includes(job) && isWorkingOn(key)) await new Promise((r) => setTimeout(r, 400)); // one answer at a time
  if (!spoken.includes(job)) return; // taken back
  spoken = spoken.filter((x) => x !== job);
  updateSend();
  if (problem) { if (job.parcel) putBack(job.parcel, key); return toast(problem); }
  if (job.parcel) deliver([job.parcel.text, text].filter(Boolean).join(" "), job.parcel, key); else addWords(text, key);
}
function takeBack(job) {
  spoken = spoken.filter((x) => x !== job);
  putBack(job.parcel, job.key);
}
/** Adds to a message box, after what's already typed or before it. */
function addWords(text, key, isFirst = false) {
  const join = (typed = "") => (isFirst ? [text, typed.trim()] : [typed.trimEnd(), text]).filter(Boolean).join(" ");
  if (key !== hereKey()) return void drafts.set(key, join(drafts.get(key)));
  const i = $("input");
  i.value = join(i.value);
  i.focus();
  i.setSelectionRange(i.value.length, i.value.length);
  autoGrow(); updateSend(); lookAtText();
}
$("mic").addEventListener("click", () => {
  if (!recording) { if (!writingHere()) startSpeaking(); }
  else if (recording.recorder.state === "recording") recording.recorder.stop();
});
$("language").value = localStorage.getItem("localai-language") || "auto";
$("language").addEventListener("change", (e) => localStorage.setItem("localai-language", e.target.value));

/** What this page can do depends on the server and on where it is open. */
async function learnAbilities() {
  try {
    const about = await (await api("/api/health")).json();
    $("devices-button").hidden = !about.pc;
    $("modes").hidden = !about.pc;
    if (about.pc) Code.load(); // sessions started from a phone or Mac count too
    // Browsers only give the microphone to pages on this computer or over https.
    const canSpeak = about.speech && !!navigator.mediaDevices?.getUserMedia && "MediaRecorder" in window;
    $("mic").hidden = !canSpeak;
    $("language-row").hidden = !canSpeak;
  } catch { /* offline: refresh() says so, and this runs again later */ }
}

// ---- Input ----
let grown = "", growing = [];
function autoGrow() {
  const i = $("input");
  const box = $("composer");
  const parts = [...box.children].filter((n) => n.offsetWidth), where = () => { const b = box.getBoundingClientRect(); return parts.map((n) => { const r = n.getBoundingClientRect(); return [r.left - b.left, r.top - b.top]; }); };
  const before = { height: box.offsetHeight, text: i.offsetHeight, inset: parseFloat(getComputedStyle(i).paddingLeft), at: where() };
  box.classList.remove("tall");
  i.style.height = "44px";
  if (innerWidth <= 560 || pending.length || drawnWaiting.length || i.value.includes("\n") || i.scrollHeight > 46) box.classList.add("tall");
  i.style.height = Math.min(i.scrollHeight, 220) + "px";
  const shape = box.classList.contains("tall") + i.style.height;
  if (shape === grown) return; // the same size, so a growth under way goes on
  const isFirst = !grown;
  grown = shape;
  for (const a of growing) a.cancel();
  growing = [];
  if (isFirst || calm.matches || document.hidden) return;
  // The box, its text and its buttons go from where they were to where they are now, together.
  const after = { height: box.offsetHeight, text: i.offsetHeight, inset: parseFloat(getComputedStyle(i).paddingLeft), at: where() };
  const move = (node, from, to) => growing.push(node.animate([from, to], { duration: 220, easing: "cubic-bezier(0.22, 0.8, 0.3, 1)" }));
  move(box, { height: before.height + "px" }, { height: after.height + "px" });
  parts.forEach((n, k) => {
    const x = before.at[k][0] - after.at[k][0] + (n === i ? before.inset - after.inset : 0), y = before.at[k][1] - after.at[k][1];
    if (x || y) move(n, { transform: `translate(${x}px, ${y}px)` }, { transform: "none" });
  });
  if (after.text > before.text) move(i, { clipPath: `inset(0 0 ${after.text - before.text}px 0)` }, { clipPath: "inset(0)" }); // the new line shows as its room opens
}
new ResizeObserver(() => {
  document.documentElement.style.setProperty("--dock-h", $("dock").offsetHeight + "px");
  if (stick && (current || Code.on)) toBottom();
}).observe($("dock"));

function drawThink() { $("think").setAttribute("aria-checked", think); $("think-label").hidden = !think; }
$("think").addEventListener("click", () => {
  pickSetup({ think: !think });
});
$("composer").addEventListener("submit", (e) => {
  e.preventDefault();
  if (Code.busy) Code.stop();
  else if (!Code.on && current && running.has(current.id)) running.get(current.id).abort();
  else send();
});
$("input").addEventListener("input", () => { autoGrow(); updateSend(); lookAtText(); warm(); });
$("input").addEventListener("focus", lookAtText);
$("input").addEventListener("keydown", (e) => {
  if (e.key === "Enter" && !e.shiftKey && !e.isComposing) { e.preventDefault(); send(); }
});
$("ideas").addEventListener("click", (e) => {
  const b = e.target.closest("button");
  if (!b) return;
  $("input").value = b.dataset.prompt;
  $("input").focus();
  $("input").setSelectionRange(b.dataset.prompt.length, b.dataset.prompt.length);
  autoGrow(); updateSend(); lookAtText();
});
$("thread").addEventListener("click", (e) => {
  const b = e.target.closest("[data-copy-code]");
  if (b) copyText(b.closest(".code").querySelector("pre").textContent, b);
});
const newChat = () => { startsTemporary = false; if (narrow.matches) setSidebar(false); openChat(null, { focus: true }); };
$("new-chat").addEventListener("click", newChat);
$("new-chat-top").addEventListener("click", newChat);
$("temporary").addEventListener("click", () => {
  if (current) return toast("This chat isn’t saved or synced. It’s gone when you open another one.");
  startTemporary(!startsTemporary);
  $("input").focus();
});
$("mode-chat").addEventListener("click", () => openChat(null, { focus: true }));
$("mode-code").addEventListener("click", () => { Code.enter(true); Code.open(null); });
$("open-sidebar").addEventListener("click", () => { setSidebar(true); $("close-sidebar").focus({ preventScroll: true }); });
$("close-sidebar").addEventListener("click", () => { setSidebar(false); $("open-sidebar").focus({ preventScroll: true }); });
$("search").addEventListener("input", renderChats);
$("search").addEventListener("keydown", (e) => { if (e.key === "Escape" && $("search").value) { e.stopPropagation(); $("search").value = ""; renderChats(); } });
$("scrim").addEventListener("click", () => setSidebar(false));
$("to-latest").addEventListener("click", () => {
  stick = true;
  scroller.scrollTo({ top: scroller.scrollHeight, behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" });
});
$("toast-action").addEventListener("click", () => { hideToast(); toastUndo?.(); });
$("model-button").addEventListener("click", () => openMenu(!$("model-menu").classList.contains("open")));
$("offline-retry").addEventListener("click", async (e) => {
  const button = e.currentTarget;
  button.textContent = "Checking…";
  keyDismissed = false;
  learnAbilities();
  await Promise.all([refresh(), new Promise((r) => setTimeout(r, 400))]);
  button.textContent = "Try again";
});
document.addEventListener("click", (e) => {
  if (!e.target.closest("#model-menu, #model-button")) openMenu(false);
  if (!e.target.closest("#stats, #status")) openStats(false);
  if (!e.target.closest("#chat-menu, .chat-more")) closeChatMenu();
});
document.addEventListener("keydown", (e) => {
  if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === "k") { e.preventDefault(); setSidebar(true); $("search").select(); return; }
  if (e.key === "Escape" && recording?.recorder.state === "recording") { recording.cancelled = true; recording.recorder.stop(); return; }
  if (e.key === "Escape") {
    if (menuChat) closeChatMenu(true);
    else if ($("stats").classList.contains("open")) { openStats(false); $("status").focus(); }
    else if ($("model-menu").classList.contains("open")) { openMenu(false); $("model-button").focus(); }
    else if (narrow.matches) setSidebar(false);
  }
  const options = [...(menuChat ? $("chat-menu") : $("model-menu")).querySelectorAll("button:not([hidden])")];
  const at = options.indexOf(document.activeElement);
  if (at >= 0 && (e.key === "ArrowDown" || e.key === "ArrowUp")) {
    e.preventDefault();
    options[(at + (e.key === "ArrowDown" ? 1 : -1) + options.length) % options.length].focus();
  }
});
// Another tab saved or deleted a chat.
addEventListener("storage", (e) => {
  if (!e.key?.startsWith(PREFIX)) return;
  const id = e.key.slice(PREFIX.length);
  if (running.has(id)) return;
  const old = chats.find((c) => c.id === id);
  const fresh = e.newValue ? JSON.parse(e.newValue) : null;
  chats = chats.filter((c) => c !== old);
  if (fresh) for (const m of fresh.messages) if (m.live) { m.live = false; m.stopped = true; }
  if (fresh) chats.push(fresh);
  if (old && old === current && !Code.on) show(fresh, { focus: false }); else renderChats();
});
narrow.addEventListener("change", () => setSidebar(!narrow.matches && localStorage.getItem("localai-sidebar") !== "closed", false));
addEventListener("online", refresh);
addEventListener("resize", () => requestAnimationFrame(autoGrow));
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
