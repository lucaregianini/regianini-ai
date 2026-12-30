// Coding sessions: the AI works in a folder on this PC. The sessions live on the server (coding.py),
// so a phone or Mac shows and steers the same ones. Only shown on the PC itself.
const Code = (() => {
  let on = false, info = { computers: [], sessions: [] }, session = null, items = new Map(), rev = 0, run = 0;
  let folder = localStorage.getItem("localai-folder") || "", mode = localStorage.getItem("localai-code-mode") || "ask"; // the last one picked
  let lastHome = "";
  let sent = null; // the pictures of the last message, so they show at once
  /** Whether this is the message just sent, and not an older one with the same words. */
  function isSent(item) {
    if (sent && !sent.item && sent.text === item.text && !sent.older.has(item.id)) sent.item = item.id;
    return sent?.item === item.id;
  }
  /** What was attached to a message. The PC keeps the pictures with the session. */
  function attached(item) {
    const id = session.id, here = isSent(item) ? sent.images : [];
    return (item.names || []).map((name, k) => {
      const n = item.photos?.[k] ?? -1;
      if (n < 0) return { name };
      const contents = async () => ({ images: [here[n] || (await (await api(`/api/code/session?id=${id}${item.id}${n.toString(16).padStart(2, "0")}`)).json()).image] });
      return { name, kind: "photo", contents };
    });
  }
  const nodes = new Map(); // item id -> its DOM parts
  const MODES = { // coding.py decides what each one lets through
    ask: ["Ask First", "You approve every step"],
    auto: ["Auto", "Asks only when it’s risky"],
    full: ["Full Access", "Never asks, can reach your whole PC"],
  };
  const OLD = { edits: ["Edits Files", "Changes go through, commands ask"] }; // after “Allow all edits”
  const thread = () => $("code-thread");
  const base = (path) => path.split(/[\\/]/).filter(Boolean).pop() || path;
  const post = (path, body) => api("/api/code/" + path, { method: "POST", body: JSON.stringify(body) }).then((r) => r.json());
  const pc = () => info.computers.find((c) => c.mine);
  const fail = (err) => toast(err.message);

  const unseen = () => document.hidden || !document.hasFocus();
  const states = new Map(); // session id -> its state last time
  /** Notices what happened in any session, for a notification on this computer. */
  function notice(s) {
    const old = states.get(s.id);
    states.set(s.id, s.state);
    if (!old || old === s.state || (s.state !== "asking" && s.state !== "idle")) return;
    Tell.say(s.title, s.last || (s.state === "asking" ? "Needs your OK." : "Finished."), s.id, () => { enter(true); open(s.id); });
  }
  async function load() {
    try { info = await (await api("/api/code")).json(); } catch { return; }
    info.sessions.forEach(notice);
    renderChats();
    if (on && !session) drawHome();
  }

  function enter(yes) {
    if (yes === on) return;
    drafts.set(on ? (session ? "code-" + session.id : "code") : current?.id, $("input").value);
    on = yes;
    document.body.classList.toggle("coding", on);
    $("modes").dataset.mode = on ? "code" : "chat";
    for (const [id, active] of [["mode-chat", !on], ["mode-code", on]]) $(id).setAttribute("aria-pressed", active);
    $("thread").hidden = on;
    thread().hidden = !on;
    run++; // ends the watching of an open session
    if (on) { $("input").value = ""; open(null); load(); } else { session = null; $("input").value = drafts.get(current?.id) || ""; show(current); }
    dressComposer();
  }

  function dressComposer() {
    dressModel();
    $("code-mode").hidden = !on;
    $("input").placeholder = on ? (session ? "Say what to do next" : "What should I build or fix?") : placeholder || $("input").dataset.placeholder;
    const now = session ? session.mode : mode, [name, about] = MODES[now] || OLD[now] || MODES.ask;
    $("code-mode").dataset.mode = now;
    $("code-mode-name").textContent = name;
    $("code-mode").title = about;
    $("code-mode").setAttribute("aria-label", "Permissions: " + name);
    for (const row of $("mode-menu").children) row.setAttribute("aria-selected", row.dataset.mode === now);
  }

  async function open(id) {
    if (session) drafts.set("code-" + session.id, $("input").value); else if (id) drafts.set("code", $("input").value);
    session = id ? info.sessions.find((s) => s.id === id) : null;
    items = new Map(); nodes.clear(); rev = 0;
    thread().replaceChildren();
    $("input").value = drafts.get(id ? "code-" + id : "code") || "";
    setHome(!id);
    if (!id) drawHome();
    document.title = session ? `${session.title} – ${APP_NAME}` : APP_NAME;
    stick = true;
    dressComposer(); autoGrow(); renderChats(); updateSend(); updateLatest();
    if (!narrow.matches) $("input").focus();
    if (id) watch(id, ++run); else run++;
  }

  async function watch(id, mine) {
    while (mine === run) {
      try {
        const res = await (await api(`/api/code/session?id=${id}&after=${rev}&wait=${unseen() ? "2&away=1" : 20}`)).json();
        if (mine !== run) return;
        session = res.session;
        notice(session);
        rev = res.rev;
        const wasBusy = $("dock").classList.contains("busy");
        for (const item of res.items) { items.set(item.id, item); draw(item); }
        if (wasBusy && session.state === "idle" && res.items.at(-1)?.kind !== "error") celebrate();
        const i = info.sessions.findIndex((s) => s.id === id);
        if (i >= 0) info.sessions[i] = session; else info.sessions.unshift(session);
        document.title = `${session.title} – ${APP_NAME}`;
        dressComposer(); renderChats(); updateSend();
        if (stick) toBottom(); else updateLatest();
      } catch (err) {
        if (mine !== run) return;
        if (/gone/.test(err.message)) { load(); return open(null); }
        await new Promise((r) => setTimeout(r, 2000));
      }
    }
  }

  const ICONS = { list: "folder", read: "book", search: "search", web: "search", edit: "pen", run: "code" };
  function draw(item) {
    let n = nodes.get(item.id);
    if (!n) {
      n = { root: el("div", "") };
      nodes.set(item.id, n);
      thread().append(n.root);
      if (item.kind === "user") n.root.replaceWith(n.root = bubble(item.text, attached(item), true));
      else if (item.kind === "say") n.root.className = "md step-say";
      else if (item.kind === "think") { n.root.className = "waiting step-think"; n.root.append(el("span", "", "Thinking…")); }
      else if (item.kind === "note") n.root.append(el("p", "stopped", item.text));
      else if (item.kind === "error") { n.root.className = "error"; n.root.setAttribute("role", "alert"); n.root.append(el("span", "", item.text)); }
      else if (item.kind === "tool") buildTool(item, n);
    }
    if (item.kind === "say") Markdown.render(n.root, item.text);
    if (item.kind === "think") n.root.hidden = item.state !== "live";
    if (item.kind === "tool") drawTool(item, n);
  }

  function buildTool(item, n) {
    n.root.className = "step";
    n.state = el("span", "step-state");
    n.title = el("span", "step-title", item.title);
    n.head = el("button", "step-head", icon(ICONS[item.tool] || "code"), n.title);
    if (item.plus || item.minus) n.head.append(el("span", "plus", "+" + item.plus), el("span", "minus", "−" + item.minus));
    n.head.append(n.state);
    n.body = el("div", "step-body");
    if (item.diff !== undefined) {
      const pre = el("pre", "diff");
      for (const line of item.diff.split("\n")) pre.append(el("span", line[0] === "+" ? "add" : line[0] === "-" ? "del" : line.startsWith("@@") ? "at" : "", (line.startsWith("@@") ? "⋯" : line) + "\n"));
      n.body.append(pre);
    }
    if (item.command) {
      n.title.textContent = item.command.split("\n")[0];
      n.title.classList.add("mono");
      n.body.append(el("pre", "command", item.command));
      n.note = el("p", "step-note", "Runs with your Windows account, so it can reach more than this folder. Allow it only if it looks right.");
      n.body.append(n.note);
      n.output = el("pre", "output");
      n.body.append(n.output);
    }
    n.head.disabled = !n.body.childNodes.length;
    n.head.addEventListener("click", () => { n.open = !n.root.classList.contains("open"); drawTool(items.get(item.id), n); });
    const yes = el("button", "primary pill", "Allow"), always = el("button", "glass pill", item.tool === "edit" ? "Allow all edits" : item.tool === "web" ? "Always search" : "Always this one"), no = el("button", "glass pill", "Don’t");
    const answer = (allow, all) => { n.ask.inert = true; post("answer", { id: session.id, item: item.id, allow, always: all }).catch(fail).finally(() => { n.ask.inert = false; }); };
    yes.addEventListener("click", () => answer(true, false));
    always.addEventListener("click", () => answer(true, true));
    no.addEventListener("click", () => answer(false, false));
    n.ask = el("div", "step-ask", yes, always, no);
    n.undo = el("button", "text-btn step-undo", "Undo");
    n.undo.addEventListener("click", () => post("undo", { id: session.id, item: item.id }).catch(fail));
    n.root.append(n.head, n.body, n.ask, n.undo);
  }

  const STATES = { running: "Working…", asking: "Needs your OK", done: "", failed: "Didn’t work", refused: "Not allowed", stopped: "Stopped", undone: "Undone" };
  function drawTool(item, n) {
    const asking = item.state === "asking";
    n.root.dataset.state = item.state;
    n.state.textContent = STATES[item.state] ?? "";
    n.root.classList.toggle("open", asking || !!n.open);
    n.head.setAttribute("aria-expanded", asking || !!n.open);
    n.ask.hidden = !asking;
    n.undo.hidden = !item.canUndo;
    if (n.note) n.note.hidden = !asking || session?.computer !== "pc";
    if (n.output) { n.output.textContent = item.output || ""; n.output.hidden = !item.output; }
    if (asking && !n.asked) { n.asked = true; pulse($("dock"), "hop", 760); }
  }

  // ----- Starting one -----
  function drawHome() {
    $("greeting").textContent = "What are we building?";
    const folders = pc()?.folders || [];
    if (!folders.includes(folder)) folder = folders[0] || "";
    const drawn = JSON.stringify([folders, folder]);
    if (drawn === lastHome) return updateSend(); // drawing it again would replay how it comes in
    lastHome = drawn;
    $("folders").replaceChildren(...folders.slice(0, 6).map((path) => {
      const b = el("button", "", icon("folder"), base(path));
      b.title = path;
      b.setAttribute("aria-pressed", path === folder);
      b.addEventListener("click", () => { folder = path; localStorage.setItem("localai-folder", path); drawHome(); $("input").focus(); });
      return b;
    }), (() => {
      const b = el("button", "", icon("plus"), folders.length ? "Another folder" : "Open a folder");
      b.addEventListener("click", pickFolder);
      return b;
    })());
    $("folder-text").textContent = folder ? `Works in ${folder}` : "Pick the folder it should work in.";
    updateSend();
  }
  function pickFolder() {
    if (window.chrome?.webview) return window.chrome.webview.postMessage("pick-folder");
    $("folder-error").hidden = true;
    $("folder-dialog").showModal();
  }
  async function addFolder(path) {
    folder = (await post("folder", { path })).folder;
    localStorage.setItem("localai-folder", folder);
    await load();
    $("input").focus();
  }
  window.chrome?.webview?.addEventListener("message", (e) => { if (e.data) addFolder(e.data).catch(fail); });

  /** Adds to the session with this id, or starts one in the folder. */
  async function send(text, files, { id, setup, folder, mode, isHere }) {
    const extra = { text, ...setup, files: files.map(asText).join("\n\n"), images: files.flatMap((f) => f.images || []), names: files.map((f) => f.name), photos: [] };
    let count = 0;
    for (const f of files) { extra.photos.push(f.kind === "photo" ? count : -1); count += f.images?.length || 0; }
    if ((session?.id || "") === id) sent = { text: text.trim(), images: extra.images, older: new Set(items.keys()) };
    try {
      if (id) {
        await post("say", { id, ...extra });
        const s = session?.id === id ? session : info.sessions.find((x) => x.id === id) || { id };
        Object.assign(s, { model: extra.model, think: extra.think });
        const kept = setups()["code-" + s.id];
        if (kept?.model === s.model && kept.think === s.think) keepSetup("code-" + s.id, null); // the PC has it now
        return true;
      }
      if (!folder) { pickFolder(); return false; }
      const made = await post("new", { computer: pc().id, folder, mode, ...extra });
      info.sessions.unshift(made);
      if (isHere()) open(made.id); else renderChats();
      return true;
    } catch (err) { fail(err); return false; }
  }

  function remove(s) {
    post("delete", { id: s.id }).then(() => {
      info.sessions = info.sessions.filter((x) => x.id !== s.id);
      if (session?.id === s.id) open(null); else renderChats();
    }).catch(fail);
  }

  function openModes(open, back) {
    $("mode-menu").classList.toggle("open", open);
    $("mode-menu").inert = !open;
    $("code-mode").setAttribute("aria-expanded", open);
    if (open) ($("mode-menu").querySelector('[aria-selected="true"]') || $("mode-menu").firstChild).focus({ preventScroll: true }); else if (back) $("code-mode").focus();
  }
  function choose(next) {
    openModes(false, true);
    mode = next;
    localStorage.setItem("localai-code-mode", next);
    if (session) {
      const s = session, old = s.mode;
      s.mode = next;
      post("mode", { id: s.id, mode: next }).catch((err) => { s.mode = old; dressComposer(); fail(err); });
    }
    dressComposer();
  }
  for (const [key, [name, about]] of Object.entries(MODES)) {
    const row = el("button"), words = el("span", "", name), tick = $("model-button").querySelector("svg").cloneNode(true);
    tick.setAttribute("class", "icon");
    tick.firstElementChild.setAttribute("href", "#i-check");
    words.append(el("small", "", about));
    row.type = "button"; row.dataset.mode = key; row.setAttribute("role", "option");
    row.append(words, tick);
    row.addEventListener("click", () => choose(key));
    $("mode-menu").append(row);
  }
  $("code-mode").addEventListener("click", () => openModes(!$("mode-menu").classList.contains("open")));
  document.addEventListener("click", (e) => { if (!e.target.closest("#mode-menu, #code-mode")) openModes(false); });
  $("mode-menu").addEventListener("keydown", (e) => {
    const rows = [...$("mode-menu").children], at = rows.indexOf(document.activeElement), step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
    if (e.key === "Escape") { e.stopPropagation(); openModes(false, true); }
    if (step) { e.preventDefault(); e.stopPropagation(); rows[(at + step + rows.length) % rows.length].focus(); }
  });
  $("folder-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    try { await addFolder($("folder-input").value.trim()); $("folder-dialog").close(); } catch (err) { $("folder-error").textContent = err.message; $("folder-error").hidden = false; }
  });
  $("folder-cancel").addEventListener("click", () => $("folder-dialog").close());
  setInterval(() => { if (!$("modes").hidden) load(); }, 5000);

  return {
    get on() { return on; },
    get busy() { return on && !!session && session.state !== "idle"; },
    get list() { return info.sessions; },
    get openID() { return session?.id; },
    get start() { return { folder, mode }; },
    get setup() { return session && { model: session.model, think: session.think }; },
    base, load, enter, open, send, remove, dressComposer, placeholder: () => dressComposer(),
    stop: () => session && post("stop", { id: session.id }).catch(fail),
  };
})();
