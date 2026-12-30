// The person using this page: their name, memory and settings, and the same chats on all their devices.
// The PC keeps nothing of this itself; it lives on the family's Home Assistant machine (see docs/ARCHITECTURE.md).
const Sync = (() => {
  const saved = (key, otherwise) => { try { return JSON.parse(localStorage.getItem(key)) ?? otherwise; } catch { return otherwise; } };
  let me = saved("localai-person", null); // {id, name}; what was known last time, so the greeting is there at once
  let about = null, limited = false, busy = null, again = false, timer = 0;
  let deleted = saved("localai-deleted", []); // [{id, owner}] still to be told to the PC
  let elsewhere = new Set(); // chats being answered that this page isn't following
  const post = (path, body) => api("/api/" + path, { method: "POST", body: JSON.stringify(body) }).then((r) => r.json());

  const active = () => !!me && !limited;
  const isMine = (chat) => !chat.owner || chat.owner === me?.id;
  const revKey = () => "localai-rev-" + me.id;

  function learn(found) {
    const old = me?.id;
    me = found.person || null;
    limited = !!found.limited;
    about = active() ? found : null;
    localStorage.setItem("localai-person", JSON.stringify(me));
    if (old !== me?.id && current && !isMine(current)) show(null);
    greet();
    $("person-button").hidden = !active();
    $("person-name").textContent = me?.name || "";
    $("person-letter").textContent = (me?.name || "").slice(0, 1);
    if ($("person").open) drawPerson();
  }
  function greet() {
    if (Code.on) return;
    const hour = new Date().getHours(), name = me?.name ? ", " + me.name : "";
    $("greeting").textContent = startsTemporary && !current ? "Temporary chat" : hour < 5 || hour > 22 ? `Up late${name}?` : (hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening") + name;
  }

  /** A chat the way every app understands it. An answer that is still being written stays out. */
  const forAll = (chat) => ({
    id: chat.id, title: chat.title, titleAt: chat.titleAt || 0, named: !!chat.named, pinned: !!chat.pinned, pinnedAt: chat.pinnedAt || 0, updated: Math.round(chat.updated || 0),
    messages: chat.messages.filter((m) => !m.live).map((m) => ({
      id: m.id, role: m.role, content: m.content, started: Math.round(m.started || 0), thinking: m.thinking || "", thinkMs: Math.round(m.thinkMs || 0), stopped: !!m.stopped, error: m.error || "",
      searches: m.searches || [], files: (m.files || []).map(({ id, name, kind }) => ({ id, name, kind })),
    })),
  });

  function adopt(chat, fresh, rev) {
    const before = JSON.stringify(forAll(chat));
    Object.assign(chat, fresh, { owner: me.id, rev, dirty: false });
    for (const m of chat.messages) for (const f of m.files || []) f.up = true;
    store(chat);
    if (chat === current && !Code.on && JSON.stringify(forAll(chat)) !== before) redraw(chat);
  }
  function redraw(chat) {
    const at = scroller.scrollTop, end = stick;
    $("thread").replaceChildren(...chat.messages.map((m) => buildMessage(chat, m)));
    document.title = `${chat.title} – ${APP_NAME}`;
    if (end) toBottom(); else scroller.scrollTop = at;
  }

  async function push(chat) {
    for (const m of chat.messages) for (const f of m.files || []) {
      if (f.up) continue;
      const contents = kept.get(f.id) || (await Files.load(f.id).catch(() => null));
      if (contents) await post("files/save", { id: f.id, contents });
      f.up = true;
    }
    const edits = chat.edits, out = await post("chats/save", { chat: forAll(chat), base: chat.rev || 0, restore: !!chat.restore });
    chat.restore = false;
    if (out.deleted) return forget(chat);
    chat.rev = out.rev;
    if (chat.edits === edits && !running.has(chat.id)) adopt(chat, out.chat, out.rev);
    else store(chat);
  }
  function forget(chat) {
    if (running.has(chat.id)) return;
    chats = chats.filter((c) => c !== chat);
    localStorage.removeItem(PREFIX + chat.id);
    if (chat === current && !Code.on) show(null, { focus: false });
  }

  async function round() {
    learn(await (await api("/api/me")).json());
    if (!active()) return renderChats();
    for (const d of deleted.filter((d) => d.owner === me.id)) {
      await post("chats/delete", { id: d.id });
      deleted = deleted.filter((x) => x !== d);
      localStorage.setItem("localai-deleted", JSON.stringify(deleted));
    }
    for (const chat of chats.filter((c) => !c.owner)) { chat.owner = me.id; chat.dirty = true; }
    for (const chat of chats.filter((c) => c.owner === me.id && c.dirty)) {
      try { await push(chat); } catch (err) { if (err.offline || err.locked) throw err; } // one that can't be saved doesn't hold up the others
    }
    for (let more = true; more;) {
      const part = await (await api("/api/chats?after=" + (localStorage.getItem(revKey()) || 0))).json();
      for (const { id, rev, chat: fresh, deleted: gone } of part.chats) {
        const chat = chats.find((c) => c.id === id && c.owner === me.id);
        if (deleted.some((d) => d.id === id)) continue;
        if (gone) { if (chat && !chat.dirty) forget(chat); } else if (!chat) { const made = { id, messages: [] }; chats.push(made); adopt(made, fresh, rev); } else if (!chat.dirty && !running.has(id) && chat.rev !== rev) adopt(chat, fresh, rev);
      }
      localStorage.setItem(revKey(), part.rev);
      more = part.more;
      elsewhere = new Set(part.running.filter((id) => !running.has(id)));
    }
    renderChats();
    followCurrent();
  }

  /** Now, or as soon as the current round is done. Problems wait for the next round. */
  function now() {
    clearTimeout(timer);
    if (busy) { again = true; return busy; }
    return (busy = round().catch(() => {}).finally(() => { busy = null; if (again) { again = false; now(); } }));
  }
  function soon() { clearTimeout(timer); timer = setTimeout(now, 400); }

  /** The open chat is being answered, but this page isn't showing it: it was started elsewhere, or before a reload. */
  function followCurrent() {
    if (current && !Code.on && elsewhere.has(current.id) && !running.has(current.id)) { elsewhere.delete(current.id); follow(current); }
  }

  // ---- You ----
  function drawPerson() {
    if (!about) return;
    if (document.activeElement !== $("person-call")) $("person-call").value = about.callMe || me.name;
    if (document.activeElement !== $("person-rules")) $("person-rules").value = about.instructions;
    $("person-memory").setAttribute("aria-checked", about.memoryOn);
    $("person-phone").setAttribute("aria-checked", about.notify);
    $("person-here").setAttribute("aria-checked", Tell.on);
    $("person-here").hidden = !Tell.possible;
    $("memories").hidden = !about.memoryOn;
    $("memories-text").textContent = about.memories.length ? "What it knows about you" : "Nothing yet. It picks up lasting things you mention in chats, like your work or your dog’s name.";
    $("memories-clear").hidden = about.memories.length < 2;
    $("memories-list").replaceChildren(...about.memories.toReversed().map((m) => {
      const b = el("button", "", icon("close"));
      b.setAttribute("aria-label", "Forget: " + m.text);
      b.addEventListener("click", () => change("me/forget", { id: m.id }, () => { about.memories = about.memories.filter((x) => x !== m); }));
      return el("li", "", el("span", "", m.text), b);
    }));
  }
  /** Shows the change at once, and takes it back if it didn't work. */
  async function change(path, body, meanwhile) {
    const before = structuredClone(about);
    meanwhile?.();
    drawPerson();
    $("person-error").hidden = true;
    try { learn(await post(path, body)); } catch (err) {
      about = before;
      drawPerson();
      $("person-error").textContent = err.message;
      $("person-error").hidden = false;
    }
  }
  $("person-button").addEventListener("click", () => { if (narrow.matches) setSidebar(false); sure(false); $("person-error").hidden = true; drawPerson(); $("person").showModal(); $("person-close").focus({ preventScroll: true }); });
  $("person-close").addEventListener("click", () => $("person").close());
  $("person-call").addEventListener("change", (e) => change("me", { callMe: e.target.value }));
  $("person-rules").addEventListener("change", (e) => change("me", { instructions: e.target.value }));
  $("person-memory").addEventListener("click", () => change("me", { memoryOn: !about.memoryOn }, () => { about.memoryOn = !about.memoryOn; }));
  $("person-phone").addEventListener("click", () => change("me", { notify: !about.notify }, () => { about.notify = !about.notify; }));
  $("person-here").addEventListener("click", async () => { await Tell.set(!Tell.on); drawPerson(); });
  const sure = (on) => { $("memories-clear").classList.toggle("sure", on); $("memories-clear").textContent = on ? "Tap again to forget everything" : "Forget everything"; };
  $("memories-clear").addEventListener("click", (e) => {
    if (!e.target.classList.contains("sure")) return sure(true);
    sure(false);
    change("me/forget", { all: true }, () => { about.memories = []; });
  });

  return {
    now, soon, greet, isMine, active, post, followCurrent,
    get me() { return me; },
    isElsewhere: (id) => elsewhere.has(id),
    /** Before a change is saved. */
    touch(chat) { chat.owner ??= me?.id; chat.edits = (chat.edits || 0) + 1; chat.dirty = true; if (active()) soon(); },
    gone(chat) { if (!chat.owner) return; deleted.push({ id: chat.id, owner: chat.owner }); localStorage.setItem("localai-deleted", JSON.stringify(deleted)); now(); },
    back(chat) { deleted = deleted.filter((d) => d.id !== chat.id); localStorage.setItem("localai-deleted", JSON.stringify(deleted)); chat.restore = true; for (const m of chat.messages) for (const f of m.files || []) f.up = false; },
    /** What's inside a photo or file: from here, or from the family's store the first time. */
    async contents(file) {
      const here = kept.get(file.id) || (await Files.load(file.id).catch(() => null));
      if (here || !active()) return here;
      const { contents } = await (await api("/api/files?id=" + file.id)).json();
      if (contents) { kept.set(file.id, contents); Files.save(file.id, contents).catch(() => {}); }
      return contents;
    },
  };
})();

// ---- A notification on this computer, when nobody is looking at the page ----
const Tell = (() => {
  const isApp = !!window.chrome?.webview; // the Windows app allows them by itself
  const possible = "Notification" in window && isSecureContext;
  let wanted = localStorage.getItem("localai-tell") ?? (isApp ? "on" : "off");
  const on = () => possible && wanted === "on" && Notification.permission === "granted";
  if (isApp && possible && wanted === "on" && Notification.permission === "default") Notification.requestPermission().catch(() => {});
  return {
    possible,
    get on() { return on(); },
    async set(yes) {
      if (yes && Notification.permission !== "granted" && (await Notification.requestPermission()) !== "granted") return toast("Notifications are blocked for this page. Allow them in your browser’s settings.");
      localStorage.setItem("localai-tell", (wanted = yes ? "on" : "off"));
    },
    say(title, text, tag, open) {
      if (!on() || (!document.hidden && document.hasFocus())) return;
      const n = new Notification(title || APP_NAME, { body: text, tag });
      n.onclick = () => { window.chrome?.webview?.postMessage("show"); window.focus(); n.close(); open(); };
    },
  };
})();
