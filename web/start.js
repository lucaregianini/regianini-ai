// Runs last, when every part of the page is there.
document.querySelector(".dock").style.transition = "none"; // no slide on first load
setSidebar(!narrow.matches && localStorage.getItem("localai-sidebar") !== "closed", false);
drawThink();
show(null);
requestAnimationFrame(() => requestAnimationFrame(() => { document.querySelector(".dock").style.transition = ""; }));
Promise.all(renamed.map(([from, to]) => Files.rename(from, to).catch(() => {}))).then(Sync.now)
  .then(() => Files.tidy(new Set(chats.flatMap((c) => c.messages.flatMap((m) => (m.files || []).map((f) => f.id)))))).catch(() => {});
refresh();
learnAbilities();
setInterval(() => { if (!document.hidden) { refresh(); Sync.now(); paintSky(); } }, 15000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) Sync.now(); });
