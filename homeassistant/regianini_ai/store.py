"""Each person's chats, files, memory and settings, in one database on the Home Assistant machine.

Nothing here knows about Home Assistant or the network, so it can be tested on its own.
Every request names one person, and every query is limited to that person.
"""

import json
import re
import secrets
import sqlite3
import threading
import time

PERSON = re.compile(r"[a-z0-9_]{1,80}")
IDENT = re.compile(r"[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}")
PAGE = 3_000_000  # bytes of chats in one answer; the app asks again for the rest
MOST_BYTES = 10 * 2**30  # per person
MOST_CHATS = 10_000
MOST_MEMORIES = 80
SETTINGS = {"callMe": (str, 40), "instructions": (str, 4000), "memoryOn": (bool, 0), "notify": (bool, 0)}

TABLES = """
CREATE TABLE IF NOT EXISTS settings (person TEXT PRIMARY KEY, body TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS memories (person TEXT NOT NULL, id TEXT NOT NULL, text TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY (person, id));
CREATE TABLE IF NOT EXISTS chats (person TEXT NOT NULL, id TEXT NOT NULL, rev INTEGER NOT NULL, body TEXT, PRIMARY KEY (person, id));
CREATE INDEX IF NOT EXISTS chats_by_rev ON chats (person, rev);
CREATE TABLE IF NOT EXISTS files (person TEXT NOT NULL, id TEXT NOT NULL, at INTEGER NOT NULL, body BLOB NOT NULL, PRIMARY KEY (person, id));
CREATE TABLE IF NOT EXISTS counter (rev INTEGER NOT NULL);
"""


class Bad(ValueError):
    """The request makes no sense, or is too much."""


def ident(value):
    if not isinstance(value, str) or not IDENT.fullmatch(value):
        raise Bad("bad id")
    return value


def file_ids(chat):
    return {f["id"] for m in chat["messages"] for f in m.get("files") or []}


def checked(chat):
    """A chat with only the fields it should have."""
    if not isinstance(chat, dict) or not isinstance(chat.get("messages"), list) or len(chat["messages"]) > 5000:
        raise Bad("bad chat")
    number = lambda v: int(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v < 1e14 else 0
    out = {"id": ident(chat.get("id")), "title": str(chat.get("title") or "")[:200], "titleAt": number(chat.get("titleAt")), "named": chat.get("named") is True,
           "pinned": chat.get("pinned") is True, "pinnedAt": number(chat.get("pinnedAt")), "updated": number(chat.get("updated")), "messages": []}
    for m in chat["messages"]:
        if not isinstance(m, dict) or m.get("role") not in ("user", "assistant"):
            raise Bad("bad message")
        line = {"id": ident(m.get("id")), "role": m["role"], "content": str(m.get("content") or ""), "started": number(m.get("started"))}
        if m.get("thinking"):
            line["thinking"] = str(m["thinking"])
        if number(m.get("thinkMs")):
            line["thinkMs"] = number(m["thinkMs"])
        if m.get("stopped") is True:
            line["stopped"] = True
        if m.get("error"):
            line["error"] = str(m["error"])[:500]
        if isinstance(m.get("searches"), list):
            line["searches"] = [str(s)[:300] for s in m["searches"][:60]]
        if isinstance(m.get("files"), list):
            if not all(isinstance(f, dict) for f in m["files"]):
                raise Bad("bad file")
            line["files"] = [{"id": ident(f.get("id")), "name": str(f.get("name") or "")[:200], "kind": "photo" if f.get("kind") == "photo" else "file"} for f in m["files"][:20]]
        out["messages"].append(line)
    return out


def merged(old, new, is_current):
    """Two versions of one chat. `is_current` means the new one was made from the old one, so it wins.
    Otherwise both devices changed it, and every message of both is kept."""
    out = dict(new)
    if old["titleAt"] > new["titleAt"]:
        out.update(title=old["title"], titleAt=old["titleAt"], named=old["named"])
    if old["pinnedAt"] > new["pinnedAt"]:
        out.update(pinned=old["pinned"], pinnedAt=old["pinnedAt"])
    out["updated"] = max(old["updated"], new["updated"])
    if is_current:
        return out
    before, after = {m["id"]: m for m in old["messages"]}, {m["id"]: m for m in new["messages"]}
    fuller = lambda a, b: a if len(a["content"]) > len(b["content"]) else b
    both = {i: fuller(before[i], after[i]) if i in before and i in after else before.get(i) or after[i] for i in [*before, *after]}
    if before.keys() <= after.keys():
        out["messages"] = [both[i] for i in after]
    elif after.keys() <= before.keys():
        out["messages"] = [both[i] for i in before]
    else:
        out["messages"] = sorted(both.values(), key=lambda m: m["started"])
    return out


class Store:
    def __init__(self, path):
        self.lock = threading.Lock()
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.db.execute("PRAGMA secure_delete = ON")  # deleted chats are overwritten, not only unlinked
        self.db.execute("PRAGMA synchronous = FULL")
        self.db.executescript(TABLES)
        if not self.db.execute("SELECT 1 FROM counter").fetchone():
            self.db.execute("INSERT INTO counter VALUES (1)")
        self.does = {name[3:]: getattr(self, name) for name in dir(self) if name.startswith("do_")}

    def handle(self, request):
        """One request from the PC: {"op", "person", ...}. All or nothing."""
        does, person = self.does.get(str(request.get("op"))), request.get("person")
        if not does or not isinstance(person, str) or not PERSON.fullmatch(person):
            raise Bad("bad request")
        with self.lock:
            self.db.execute("BEGIN IMMEDIATE")
            try:
                answer = does(person, request)
                self.db.execute("COMMIT")
                return answer
            except BaseException:
                self.db.execute("ROLLBACK")
                raise

    def _next(self):
        self.db.execute("UPDATE counter SET rev = rev + 1")
        return self.db.execute("SELECT rev FROM counter").fetchone()[0]

    # ----- The person -----

    def do_about(self, person, _):
        row = self.db.execute("SELECT body FROM settings WHERE person = ?", (person,)).fetchone()
        memories = self.db.execute("SELECT id, text, at FROM memories WHERE person = ? ORDER BY at, rowid", (person,)).fetchall()
        return {"callMe": "", "instructions": "", "memoryOn": True, "notify": True, **(json.loads(row[0]) if row else {}),
                "memories": [{"id": i, "text": t, "at": a} for i, t, a in memories]}

    def do_change(self, person, request):
        now = self.do_about(person, None)
        now.pop("memories")
        for name, (kind, most) in SETTINGS.items():
            value = request.get(name)
            if value is None:
                continue
            if not isinstance(value, kind):
                raise Bad("bad setting")
            now[name] = value.strip()[:most] if kind is str else value
        self.db.execute("INSERT INTO settings VALUES (?, ?) ON CONFLICT (person) DO UPDATE SET body = excluded.body", (person, json.dumps(now)))
        return self.do_about(person, None)

    def do_remember(self, person, request):
        """Adds facts and drops outdated ones."""
        self._forget(person, request.get("drop") or [])
        known = {t.casefold() for (t,) in self.db.execute("SELECT text FROM memories WHERE person = ?", (person,))}
        for text in (request.get("add") or [])[:10]:
            text = " ".join(str(text).split())[:240]
            if text and text.casefold() not in known:
                known.add(text.casefold())
                self.db.execute("INSERT INTO memories VALUES (?, ?, ?, ?)", (person, secrets.token_hex(6), text, int(time.time())))
        self.db.execute("DELETE FROM memories WHERE person = ? AND id NOT IN (SELECT id FROM memories WHERE person = ? ORDER BY at DESC, rowid DESC LIMIT ?)", (person, person, MOST_MEMORIES))
        return self.do_about(person, None)

    def do_forget(self, person, request):
        if request.get("all") is True:
            self.db.execute("DELETE FROM memories WHERE person = ?", (person,))
        else:
            self._forget(person, [request.get("id")])
        return self.do_about(person, None)

    def _forget(self, person, idents):
        for i in idents:
            self.db.execute("DELETE FROM memories WHERE person = ? AND id = ?", (person, str(i)))

    # ----- Chats -----

    def _chat(self, person, i):
        """(rev, chat or None when it was deleted), or (0, None) when it was never here."""
        row = self.db.execute("SELECT rev, body FROM chats WHERE person = ? AND id = ?", (person, i)).fetchone()
        return (row[0], json.loads(row[1]) if row[1] else None) if row else (0, None)

    def _put(self, person, i, chat):
        rev = self._next()
        self.db.execute("INSERT INTO chats VALUES (?, ?, ?, ?) ON CONFLICT (person, id) DO UPDATE SET rev = excluded.rev, body = excluded.body",
                        (person, i, rev, json.dumps(chat, ensure_ascii=False) if chat else None))
        return rev

    def do_chats(self, person, request):
        """Everything that changed after a point in time, oldest first."""
        after = request.get("after")
        if not isinstance(after, int) or after < 0:
            raise Bad("bad request")
        found, size, more = [], 0, False
        for i, rev, body in self.db.execute("SELECT id, rev, body FROM chats WHERE person = ? AND rev > ? ORDER BY rev", (person, after)):
            size += len(body or "")
            if found and size > PAGE:
                more = True
                break
            found.append({"id": i, "rev": rev, **({"chat": json.loads(body)} if body else {"deleted": True})})
        return {"chats": found, "rev": found[-1]["rev"] if found else after, "more": more}

    def do_save(self, person, request):
        """`base` is the version the app started from. The answer says what the chat is now."""
        new, base = checked(request.get("chat")), request.get("base")
        rev, old = self._chat(person, new["id"])
        if rev and old is None and not request.get("restore"):
            return {"rev": rev, "deleted": True}  # deleted on another device in the meantime
        if not rev and self.db.execute("SELECT count(*) FROM chats WHERE person = ? AND body IS NOT NULL", (person,)).fetchone()[0] >= MOST_CHATS:
            raise Bad("There are too many chats. Delete some old ones.")
        chat = merged(old, new, base == rev) if old else new
        if chat == old:
            return {"rev": rev, "chat": chat}
        if old:
            self._drop_files(person, file_ids(old) - file_ids(chat))
        return {"rev": self._put(person, new["id"], chat), "chat": chat}

    def do_answer(self, person, request):
        """The PC adds a finished answer, whether or not the app is still there."""
        i = ident(request.get("chat"))
        rev, chat = self._chat(person, i)
        if not chat:
            return {"rev": rev}
        line = checked({**chat, "messages": [request.get("message")]})["messages"][0]
        at = next((n for n, m in enumerate(chat["messages"]) if m["id"] == line["id"]), None)
        if at is None:
            after = request.get("after")
            if after and (not chat["messages"] or chat["messages"][-1]["id"] != after):
                return {"rev": rev}  # the chat went on without it
            chat["messages"].append(line)
        else:
            chat["messages"][at] = line
        if request.get("title") and not chat["named"]:
            chat.update(title=str(request["title"])[:200], titleAt=int(time.time() * 1000), named=True)
        chat["updated"] = int(time.time() * 1000)
        return {"rev": self._put(person, i, chat)}

    def do_title(self, person, request):
        chat = self._chat(person, ident(request.get("id")))[1]
        return {"title": chat["title"] if chat else ""}

    def do_delete(self, person, request):
        i = ident(request.get("id"))
        rev, chat = self._chat(person, i)
        if chat:
            self._drop_files(person, file_ids(chat))
            rev = self._put(person, i, None)
        return {"rev": rev}

    # ----- What is inside photos and files -----

    def do_file_put(self, person, request):
        body = json.dumps(request.get("contents"), ensure_ascii=False).encode()
        used = self.db.execute("SELECT coalesce(sum(length(body)), 0) FROM files WHERE person = ?", (person,)).fetchone()[0]
        if used + len(body) > MOST_BYTES:
            raise Bad("There is no room for more files. Delete some old chats.")
        self.db.execute("INSERT INTO files VALUES (?, ?, ?, ?) ON CONFLICT (person, id) DO UPDATE SET body = excluded.body", (person, ident(request.get("id")), int(time.time()), body))
        return {"ok": True}

    def do_file_get(self, person, request):
        row = self.db.execute("SELECT body FROM files WHERE person = ? AND id = ?", (person, ident(request.get("id")))).fetchone()
        return {"contents": json.loads(row[0]) if row else None}

    def _drop_files(self, person, idents):
        for i in idents:
            self.db.execute("DELETE FROM files WHERE person = ? AND id = ?", (person, i))
