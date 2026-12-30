"""Answers that keep going when the app that asked is closed.

The app follows along while it's open. When it's gone by the time the answer is done, the
answer waits in the chat and the person's phone is told.
"""

import threading
import time

import ai
from people import StoreError

KEEP = 600  # seconds a finished answer can still be followed


class Answer:
    def __init__(self, person, chat, reply, after):
        self.person, self.chat, self.reply, self.after = person, chat, reply, after
        self.parts, self.changed = [], threading.Condition()
        self.watching, self.away, self.told = 0, False, False
        self.stopped = threading.Event()
        self.started, self.done_at = int(time.time() * 1000), 0.0

    @property
    def is_done(self):
        return bool(self.done_at)

    def add(self, part):
        with self.changed:
            self.parts.append(part)
            self.changed.notify_all()

    def follow(self, is_gone):
        """All parts from the start, then new ones as they come. The first one says which message it is."""
        at = 0
        yield {"reply": self.reply, "started": self.started}
        with self.changed:
            self.watching += 1
            self.away = False
        try:
            while True:
                with self.changed:
                    if at >= len(self.parts) and not self.is_done:
                        self.changed.wait(2)
                    new, is_last = self.parts[at:], self.is_done
                at += len(new)
                yield from new
                if is_last:
                    return
                if is_gone():
                    raise ConnectionError
        finally:
            with self.changed:
                self.watching -= 1

    def message(self):
        """The answer so far, the way chats are saved."""
        out = {"id": self.reply, "role": "assistant", "content": "", "thinking": "", "started": self.started, "searches": []}
        for part in list(self.parts):
            body = part.get("message") or {}
            out["content"] += body.get("content") or ""
            out["thinking"] += body.get("thinking") or ""
            if part.get("search"):
                out["searches"].append(part["search"])
            if part.get("error"):
                out["error"] = part["error"]
            if part.get("thinkMs"):
                out["thinkMs"] = part["thinkMs"]
        if self.stopped.is_set():
            out["stopped"] = True
        elif not out["content"] and "error" not in out:
            out["error"] = "The model finished without writing an answer."
        return out


class Answers:
    def __init__(self, people):
        self.people, self.lock, self.items = people, threading.Lock(), {}

    def is_busy(self):
        with self.lock:
            return any(not a.is_done for a in self.items.values())

    def running(self, person):
        with self.lock:
            return [a.chat for a in self.items.values() if a.person == person and not a.is_done]

    def get(self, person, chat):
        with self.lock:
            return self.items.get((person, chat))

    def start(self, person, chat, reply, after, typed, is_named, request):
        """`request` is what ai.chat() takes: model, messages, think, options."""
        with self.lock:
            now = time.time()
            self.items = {k: a for k, a in self.items.items() if not a.is_done or now - a.done_at < KEEP}
            old = self.items.get((person, chat))
            if old and not old.is_done:
                raise ValueError("This chat is still being answered. Wait for it, or stop it first.")
            if sum(1 for a in self.items.values() if not a.is_done) >= 12:
                raise ValueError("Too many questions at once. Try again in a moment.")
            answer = self.items[person, chat] = Answer(person, chat, reply, after)
        threading.Thread(target=self._work, args=(answer, typed, is_named, request), daemon=True).start()
        return answer

    def _work(self, answer, typed, is_named, request):
        about = self.people.introduction(answer.person)
        parts = ai.chat(*request, about=about)
        thinking_since = None
        last = {"done": True}
        try:
            for part in parts:
                if answer.stopped.is_set():
                    break
                body = part.get("message") or {}
                if body.get("thinking") and thinking_since is None:
                    thinking_since = time.time()
                elif body.get("content", "").strip() and thinking_since:
                    part = {**part, "thinkMs": int((time.time() - thinking_since) * 1000)}
                    thinking_since = 0
                if part.get("done"):
                    last = part  # shown once the answer is saved
                    break
                answer.add(part)
        except ai.AIError as e:
            answer.add({"error": str(e)})
        except Exception as e:
            answer.add({"error": f"Something went wrong on your PC ({type(e).__name__}). Try again."})
        finally:
            parts.close()
        message = answer.message()
        with answer.changed:
            answer.parts.append(last)
            answer.done_at = time.time()
            is_alone = answer.away or not answer.watching
            answer.changed.notify_all()
        self._save(answer, message, is_alone)
        if answer.stopped.is_set():
            return
        if is_alone and not is_named and "error" not in message:
            self._name(answer, message, typed, request[0])  # first, so the notification has the name
        if is_alone:
            self._tell(answer)
        if "error" not in message:
            self.people.hear(answer.person, request[0], typed)

    def _save(self, answer, message, is_alone, **more):
        for wait in (0, 5, 60):  # the store may be restarting
            if wait:
                time.sleep(wait)
            try:
                self.people.store.ask("answer", answer.person, chat=answer.chat, message=message, after=answer.after, **more)
                return
            except StoreError as e:
                if not e.is_away or not is_alone:
                    return  # an app that is still there saves it too

    def _name(self, answer, message, typed, model):
        """The app names a new chat itself when it's there."""
        try:
            title = ai.title(model, typed) if typed.strip() else ""
        except ai.AIError:
            return
        if title:
            self._save(answer, message, True, title=title)

    def _tell(self, answer):
        with answer.changed:
            if answer.told:
                return
            answer.told = True
        message = answer.message()
        self.people.tell(answer.person, "failed" if message.get("error") else "answer", "regianini://chat/" + answer.chat, text=ai.brief(message["content"]))

    def leave(self, person, chat):
        """The app is about to close while an answer is coming."""
        answer = self.get(person, chat)
        if not answer:
            return
        with answer.changed:
            answer.away, is_done = True, answer.is_done
        if is_done and not answer.stopped.is_set():
            self._tell(answer)

    def stop(self, person, chat):
        answer = self.get(person, chat)
        if answer:
            answer.stopped.set()
