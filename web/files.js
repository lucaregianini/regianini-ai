// Ids are the same on every device.
const IDENT = /^[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$/;
/** Works on plain http too, where crypto.randomUUID doesn't exist. */
const newID = () => {
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
  const h = [...b].map((x) => x.toString(16).padStart(2, "0")).join("").toUpperCase();
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
};

// Photos and files on a message. The PC turns documents into text; photos are made smaller here first.
// Contents are kept in this browser's own database, because the normal chat storage is far too small for them.
const Files = (() => {
  let db;
  const store = async (kind) => {
    db ??= await new Promise((done, fail) => {
      const open = indexedDB.open("localai-files", 1);
      open.onupgradeneeded = () => open.result.createObjectStore("files");
      open.onsuccess = () => done(open.result);
      open.onerror = () => fail(open.error);
    });
    return db.transaction("files", kind).objectStore("files");
  };
  const wait = (request) => new Promise((done, fail) => { request.onsuccess = () => done(request.result); request.onerror = () => fail(request.error); });
  return {
    save: async (id, contents) => wait((await store("readwrite")).put(contents, id)),
    load: async (id) => wait((await store("readonly")).get(id)),
    rename: async (from, to) => { const c = await wait((await store("readonly")).get(from)); if (c) { await wait((await store("readwrite")).put(c, to)); (await store("readwrite")).delete(from); } },
    /** Throws away contents that no chat uses anymore. */
    tidy: async (used) => { for (const id of await wait((await store("readonly")).getAllKeys())) if (!used.has(id)) (await store("readwrite")).delete(id); },
  };
})();

const BIGGEST_FILE = 20 * 1024 * 1024;
const asText = (f) => (f.text ? `[File: ${f.name}]\n${f.text}\n[End of ${f.name}]` : "");

/** A photo as a JPEG the model can use, at most 1536 pixels on its long side. */
async function smallerPhoto(file) {
  const image = await createImageBitmap(file), scale = Math.min(1, 1536 / Math.max(image.width, image.height));
  const canvas = Object.assign(document.createElement("canvas"), { width: Math.round(image.width * scale), height: Math.round(image.height * scale) });
  const paint = canvas.getContext("2d");
  paint.fillStyle = "#fff";
  paint.fillRect(0, 0, canvas.width, canvas.height);
  paint.drawImage(image, 0, 0, canvas.width, canvas.height);
  return canvas.toDataURL("image/jpeg", 0.85).split(",")[1];
}
