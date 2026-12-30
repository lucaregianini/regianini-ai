"""Private AI chat on your own machine.

Serves the static UI in web/ and passes questions to Ollama on this PC.
Standard library only, no dependencies.

Run:  python server.py

Who gets in (see "Security" in docs/ARCHITECTURE.md):
- A program on this PC, over 127.0.0.1, needs no key.
- Every other device needs its own key. It gets one by typing a one-time code
  that only this PC can show. Only a hash of each key is stored.
"""

import contextlib
import ctypes
import hashlib
import hmac
import ipaddress
import itertools
import json
import os
import re
import secrets
import select
import socket
import ssl
import struct
import subprocess
import sys
import threading
import time
import urllib.request
import wave
from array import array
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

import ai
import answers
import attachments
import coding
import people

ROOT = Path(__file__).resolve().parent
WEB_DIR = ROOT / "web"
SPEECH_MODEL = ROOT / "speech" / "ggml-large-v3-turbo-q5_0.bin"

# Private settings and the list of devices live outside the project folder.
DATA_DIR = Path(os.environ.get("AI_WEB_DATA") or Path(os.environ.get("LOCALAPPDATA") or Path.home() / ".local" / "share") / "LocalAI")

# The product name. Every client reads it from here (page template + /api/health).
APP_NAME = "Regianini AI"

# The name on the home network: http://regianini.local
LOCAL_NAME = "regianini.local"

MAX_CHAT = 24 * 1024 * 1024  # room for a few pictures
MAX_FILE = 20 * 1024 * 1024
MAX_SPEECH_SECONDS = 180
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


HOST = "0.0.0.0"
PORT = int(os.environ.get("AI_WEB_PORT", "8787"))
TLS_PORT = PORT + 1  # the iPhone and Mac apps use this one, encrypted

MIME = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".ico": "image/x-icon",
    ".woff2": "font/woff2",
    ".txt": "text/plain; charset=utf-8",
}

# The page may only load its own files and talk to this server, so nothing in an
# answer can send a chat anywhere else.
SECURITY_HEADERS = {
    "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; "
                               "connect-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
    "Cross-Origin-Resource-Policy": "same-origin",
    "Permissions-Policy": "microphone=(self), camera=(), geolocation=()",
}


# ---------- Devices ----------

class Devices:
    """The phones and computers that may use the AI, and the one-time code that adds one."""

    ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O, 1/I/L
    CODE_SECONDS = 600
    TRIES = 5

    def __init__(self, folder):
        self.file = Path(folder) / "devices.json"
        self.lock = threading.Lock()
        self.code, self.expires, self.tries, self.code_person = "", 0.0, 0, ""
        try:
            self.items = json.loads(self.file.read_text("utf-8"))
        except FileNotFoundError:
            self.items = []

    @staticmethod
    def _hash(key):
        return hashlib.sha256(key.encode("utf-8")).hexdigest()

    def _save(self):
        self.file.parent.mkdir(parents=True, exist_ok=True)
        new = self.file.with_suffix(".new")
        new.write_text(json.dumps(self.items, indent=1), "utf-8")
        os.replace(new, self.file)

    def new_code(self, person=""):
        """`person` is whose device it will be."""
        with self.lock:
            self.code_person = person
            self.code = "".join(secrets.choice(self.ALPHABET) for _ in range(8))
            self.expires, self.tries = time.time() + self.CODE_SECONDS, self.TRIES
            return {"code": f"{self.code[:4]}-{self.code[4:]}", "seconds": self.CODE_SECONDS}

    def cancel_code(self):
        with self.lock:
            self.code = ""

    def pair(self, code, name, is_open=False):
        """Swap a valid code for a new key. Five wrong tries cancel the code. `is_open` means the key travels unencrypted."""
        code = re.sub(r"[^A-Z0-9]", "", str(code).upper())
        with self.lock:
            if not self.code or time.time() > self.expires:
                self.code = ""
                return None
            if not hmac.compare_digest(code, self.code):
                self.tries -= 1
                if self.tries <= 0:
                    self.code = ""
                return None
            self.code = ""
            key = secrets.token_urlsafe(32)
            name = re.sub(r"[^\w .,'’()+-]", "", str(name)).strip()[:40] or "Device"
            self.items.append({"id": secrets.token_hex(6), "name": name, "hash": self._hash(key), "added": int(time.time()), "seen": int(time.time()),
                               "person": self.code_person, "open": is_open})
            self._save()
            return key

    def check(self, header, is_open=False):
        """The device this key belongs to, or None. A key that was ever sent unencrypted is marked for good."""
        scheme, _, key = (header or "").partition(" ")
        if scheme != "Bearer" or not 20 <= len(key) <= 100:
            return None
        digest = self._hash(key)
        with self.lock:
            for item in self.items:
                if hmac.compare_digest(item["hash"], digest):
                    if is_open and not item.get("open"):
                        item["open"] = True
                        self._save()
                    if time.time() - item["seen"] > 600:
                        item["seen"] = int(time.time())
                        self._save()
                    return dict(item)
        return None

    def public(self):
        with self.lock:
            return [{**{k: d[k] for k in ("id", "name", "added", "seen")}, "code": bool(d.get("code")), "person": d.get("person", ""), "open": bool(d.get("open"))} for d in self.items]

    def allow_code(self, ident, on):
        """Whether a device may see and steer coding sessions on the other computers. Off until the PC says so."""
        return self._change(ident, "code", on)

    def give(self, ident, person):
        """Whose device it is. It then shows that person's chats."""
        return self._change(ident, "person", person)

    def notify(self, ident, token, sandbox, secret):
        """Where Apple delivers this iPhone's notifications, and the secret only this iPhone can open them with. A phone is in the list once, even after pairing again."""
        self.forget_phones([token], but=ident)
        return self._change(ident, "push", {"token": token, "sandbox": sandbox, "secret": secret})

    def phones(self, person):
        with self.lock:
            return [d["push"] for d in self.items if d.get("push") and d.get("person") == person]

    def forget_phones(self, tokens, but=""):
        with self.lock:
            old = [d for d in self.items if d.get("push") and d["push"]["token"] in tokens and d["id"] != but]
            for item in old:
                del item["push"]
            if old:
                self._save()

    def _change(self, ident, field, value):
        with self.lock:
            for item in self.items:
                if item["id"] == ident:
                    item[field] = value
                    self._save()
                    return True
            return False

    def remove(self, ident):
        with self.lock:
            left = [d for d in self.items if d["id"] != ident]
            found = len(left) != len(self.items)
            self.items = left
            if found:
                self._save()
            return found


DEVICES = Devices(DATA_DIR)


def setting(name, otherwise):
    try:
        return json.loads((DATA_DIR / "settings.json").read_text("utf-8")).get(name, otherwise)
    except (OSError, ValueError):
        return otherwise


def remote_address():
    """The Home Assistant link, e.g. {"remote": "https://….ui.nabu.casa/api/regianini_ai"} in settings.json."""
    return setting("remote", "")


# ---------- Speech ----------

class Speech:
    """Turns a recording into text with Whisper, on this PC's processor. Nothing is saved.

    Whisper runs as its own small program that only this PC can reach. It starts when someone
    taps the microphone and closes after a while, so it doesn't take up memory for nothing.
    """

    PORT = PORT + 12
    IDLE = 900  # seconds

    def __init__(self):
        self.program = None
        self.process = None
        self.used = 0.0
        self.lock = threading.Lock()  # one at a time, it uses most of the processor
        self.starting = threading.Lock()

    def find(self):
        program = SPEECH_MODEL.parent / "whisper" / "Release" / "whisper-server.exe"
        if program.is_file() and SPEECH_MODEL.is_file():
            self.program = str(program)
            self._end_old()
            threading.Thread(target=self._close_when_idle, daemon=True).start()

    def _end_old(self):
        """One left over from before this server restarted would keep the port."""
        try:
            pid = int((DATA_DIR / "whisper.pid").read_text())
            subprocess.run(["taskkill", "/F", "/FI", f"PID eq {pid}", "/FI", "IMAGENAME eq whisper-server.exe"], capture_output=True, timeout=10, creationflags=NO_WINDOW)
        except (OSError, ValueError, subprocess.TimeoutExpired):
            pass

    def _close_when_idle(self):
        while True:
            time.sleep(30)
            with self.lock:
                if self.process and time.time() - self.used > self.IDLE:
                    self.process.kill()
                    self.process = None

    def ready(self):
        """Starts Whisper if it isn't running and waits until it answers."""
        self.used = time.time()
        with self.starting:
            if self.process and self.process.poll() is None:
                return
            threads = max(2, min(8, (os.cpu_count() or 4) // 2))
            self.process = subprocess.Popen(
                [self.program, "-m", str(SPEECH_MODEL), "-t", str(threads), "-ng", "-nt", "-l", "auto", "--host", "127.0.0.1", "--port", str(self.PORT)],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=SPEECH_MODEL.parent, creationflags=NO_WINDOW)
            (DATA_DIR / "whisper.pid").write_text(str(self.process.pid))
            for _ in range(150):
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{self.PORT}/", timeout=1).close()
                    return
                except OSError:
                    if self.process.poll() is not None:
                        break
                    time.sleep(0.1)
            raise RuntimeError("whisper did not start")

    def warm(self):
        if self.program:
            threading.Thread(target=self._warm, daemon=True).start()

    def _warm(self):
        try:
            self.ready()
        except (OSError, RuntimeError) as e:
            log(f"speech: {type(e).__name__}")

    @staticmethod
    def is_silent(samples):
        """Whisper makes up a "Thank you." when nobody speaks, so don't ask it. Speech is 20 times louder than this."""
        sound = array("h", samples)
        tenths = (sound[i:i + 1600] for i in range(0, len(sound), 1600))
        return all(sum(x * x for x in t) / len(t) < 150 ** 2 for t in tenths)

    @staticmethod
    def effort(seconds):
        """Whisper always listens to 30 seconds, mostly silence. Telling it how much there is makes short messages much faster."""
        return 0 if seconds > 27 else min(1500, max(512, int(seconds * 50) + 128))

    def text(self, wav, language):
        """wav must be 16 kHz mono 16-bit. It is written again from the bare samples, so a crafted file never gets further than this."""
        with wave.open(BytesIO(wav)) as w:
            if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (16000, 1, 2):
                raise ValueError("wrong audio format")
            samples = w.readframes(16000 * MAX_SPEECH_SECONDS)
        if not re.fullmatch(r"[a-z]{2}|auto", language):
            language = "auto"
        if self.is_silent(samples):
            return ""
        clean = BytesIO()
        with wave.open(clean, "wb") as w:
            w.setparams((1, 2, 16000, 0, "NONE", ""))
            w.writeframes(samples)
        edge = secrets.token_hex(16)
        fields = {"language": language, "audio_ctx": self.effort(len(samples) / 32000), "response_format": "json"}
        body = b"".join(f'--{edge}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode() for k, v in fields.items())
        body += f'--{edge}\r\nContent-Disposition: form-data; name="file"; filename="a.wav"\r\n\r\n'.encode() + clean.getvalue() + f"\r\n--{edge}--\r\n".encode()
        with self.lock:
            self.ready()
            request = urllib.request.Request(f"http://127.0.0.1:{self.PORT}/inference", body, {"Content-Type": f"multipart/form-data; boundary={edge}"})
            with urllib.request.urlopen(request, timeout=240) as r:
                text = json.load(r)["text"]
            self.used = time.time()
        text = " ".join(line.strip() for line in text.splitlines() if line.strip())
        return re.sub(r"\s*[\[(][A-Z_ ]*(?:BLANK_AUDIO|MUSIC|SILENCE)[A-Z_ ]*[\])]\s*", " ", text, flags=re.I).strip()


SPEECH = Speech()


# ---------- How busy the PC is ----------

class Stats:
    """Graphics card, memory and processor, for the panel behind "Online"."""

    def __init__(self):
        self.lock = threading.Lock()
        self.at, self.last, self.ticks = 0.0, {}, None

    def read(self):
        with self.lock:
            if time.time() - self.at > 0.9:  # several screens can ask at once
                self.last, self.at = {**self._gpu(), **self._memory(), **self._processor(), **self._model()}, time.time()
            return self.last

    @staticmethod
    def _gpu():
        try:
            out = subprocess.run(["nvidia-smi", "--query-gpu=name,utilization.gpu,memory.used,memory.total,temperature.gpu", "--format=csv,noheader,nounits"],
                                 capture_output=True, text=True, timeout=5, stdin=subprocess.DEVNULL, creationflags=NO_WINDOW).stdout
            name, use, used, total, heat = [x.strip() for x in out.splitlines()[0].split(",")]
            return {"gpuName": name.removeprefix("NVIDIA "), "gpu": int(use), "vramUsed": int(used) * 2**20, "vramTotal": int(total) * 2**20, "gpuTemperature": round(float(heat))}
        except (OSError, ValueError, IndexError, subprocess.TimeoutExpired):
            return {}

    @staticmethod
    def _memory():
        if os.name != "nt":
            return {}
        class Status(ctypes.Structure):
            _fields_ = [("size", ctypes.c_ulong), ("load", ctypes.c_ulong)] + [(n, ctypes.c_ulonglong) for n in ("total", "free", "a", "b", "c", "d", "e")]
        status = Status(size=ctypes.sizeof(Status))
        if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
            return {}
        return {"ramUsed": status.total - status.free, "ramTotal": status.total}

    def _processor(self):
        if os.name != "nt":
            return {}
        def now():
            idle, kernel, user = (ctypes.c_ulonglong() for _ in range(3))
            ctypes.windll.kernel32.GetSystemTimes(ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user))
            return idle.value, kernel.value + user.value  # kernel time includes idle time
        if not self.ticks or time.time() - self.at > 10:
            self.ticks = now()
            time.sleep(0.25)
        (idle0, all0), self.ticks = self.ticks, now()
        total = self.ticks[1] - all0
        return {"cpu": round(100 * (1 - (self.ticks[0] - idle0) / total))} if total > 0 else {}

    @staticmethod
    def _model():
        try:
            with urllib.request.urlopen(f"{ai.OLLAMA_URL}/api/ps", timeout=3) as r:
                loaded = json.load(r)["models"]
        except Exception:
            return {}
        names = [ai.PROFILES[n][0] if n in ai.PROFILES else "Pictures" if n == ai.VISION else n for n in (ai.short_name(m["name"]) for m in loaded)]
        return {"model": names[0] if names else ""}


STATS = Stats()


def owner_rules():
    """The owner's own rules for coding agents, which OpenCode on this PC already uses. Only the general part, the rest is per project."""
    try:
        text = (Path.home() / ".config" / "opencode" / "AGENTS.md").read_text("utf-8")
    except OSError:
        return ""
    head = text[:7000]
    return head[:head.rfind("\n## ")] if len(text) > 7000 and "\n## " in head else head


CODING = coding.Coding(DATA_DIR, socket.gethostname(), owner_rules())
PEOPLE = people.People(DATA_DIR, people.Store(lambda: setting("store", None)), lambda: ANSWERS.is_busy() or CODING.is_busy(), DEVICES)
ANSWERS = answers.Answers(PEOPLE)
CODING.tell = lambda *news: PEOPLE.tell(*news)
CODING.name_of = lambda person: PEOPLE.first_name(person)
IDENT = re.compile(r"[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}")
MAX_SAVED_CHAT = 8 * 1024 * 1024
MAX_SAVED_FILE = 32 * 1024 * 1024


# ---------- Web server ----------

def host_name(value):
    try:
        return (urlsplit("//" + (value or "")).hostname or "").lower()
    except ValueError:
        return ""


def is_home_name(name):
    """Refuse made-up domain names that point at this PC (DNS rebinding)."""
    if name == "localhost" or name.endswith(".local"):
        return True
    try:
        ipaddress.ip_address(name)
        return True
    except ValueError:
        return False


NO_PERSON = "Choose whose device this is on your PC, under Phones and Macs."


class Handler(BaseHTTPRequestHandler):
    server_version = "LocalAI"
    sys_version = ""
    timeout = 60  # drop connections that stop sending

    # ---------- helpers ----------

    def _send(self, code, body=b"", ctype="application/octet-stream", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self._common_headers()
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def _common_headers(self):
        self.send_header("Cache-Control", "no-store")
        for k, v in SECURITY_HEADERS.items():
            self.send_header(k, v)

    def _json(self, code, obj):
        self._send(code, json.dumps(obj).encode("utf-8"), "application/json; charset=utf-8")

    def _at_pc(self):
        """True for a program on this PC. The only place that can add and remove devices."""
        return self.client_address[0] == "127.0.0.1" and host_name(self.headers.get("Host")) in ("127.0.0.1", "localhost")

    def _is_encrypted(self):
        return isinstance(self.connection, ssl.SSLSocket)

    def _allowed_source(self):
        """Refuse other websites that try to reach this server through someone's browser."""
        host = self.headers.get("Host")
        if not is_home_name(host_name(host)):
            return False
        if self.headers.get("Sec-Fetch-Site") in ("cross-site", "same-site") and self.path.startswith("/api/"):
            return False
        origin = self.headers.get("Origin")
        return origin is None or urlsplit(origin).netloc.lower() == host.lower()

    def _body(self, limit):
        """The request body, or None after answering with an error."""
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            length = -1
        if length < 0 or length > limit:
            self.close_connection = True
            self._json(413 if length > limit else 411, {"error": "This is too long to send." if length > limit else "bad request"})
            return None
        return self.rfile.read(length)

    def _json_body(self, limit):
        raw = self._body(limit)
        if raw is None:
            return None
        try:
            data = json.loads(raw or b"{}")
        except ValueError:
            data = None
        if not isinstance(data, dict):
            self._json(400, {"error": "bad request"})
            return None
        return data

    def _static(self):
        path = unquote(self.path.split("?", 1)[0])
        if path == "/":
            path = "/index.html"
        try:
            file = (WEB_DIR / path.lstrip("/")).resolve()
        except (ValueError, OSError):
            return self._json(404, {"error": "not found"})
        if not file.is_relative_to(WEB_DIR.resolve()):
            return self._json(403, {"error": "forbidden"})
        if not file.is_file():
            return self._json(404, {"error": "not found"})
        ctype = MIME.get(file.suffix.lower(), "application/octet-stream")
        body = file.read_bytes()
        if file.suffix.lower() == ".html":
            body = body.replace(b"{{APP_NAME}}", APP_NAME.encode("utf-8"))
        self._send(200, body, ctype)

    # ---------- API ----------

    def _api_models(self):
        try:
            models = ai.models()
        except ai.AIError as e:
            return self._json(502, {"error": str(e)})
        # "home" is this PC's number on the home network, for apps whose Wi-Fi loses the .local name.
        self._json(200, {"models": models, "home": self.connection.getsockname()[0]})

    def _api_chat(self):
        req = self._json_body(MAX_CHAT)
        if req is None:
            return
        model, messages = req.get("model"), req.get("messages")
        if not isinstance(model, str) or not model or not isinstance(messages, list) or not messages:
            return self._json(400, {"error": "model and messages are required"})
        options = req.get("options") if isinstance(req.get("options"), dict) else None
        if self.person and IDENT.fullmatch(str(req.get("chat"))) and IDENT.fullmatch(str(req.get("reply"))):
            try:
                answer = ANSWERS.start(self.person, req["chat"], req["reply"], str(req.get("after") or ""), str(req.get("typed") or ""), req.get("named") is True,
                                       (model, messages, req.get("think"), options))  # older apps also send "search", which is always on now
            except ValueError as e:
                return self._json(409, {"error": str(e)})
            return self._follow(answer)
        parts = ai.chat(model, messages, req.get("think"), options)
        try:
            first = next(parts, None)  # so a problem at the start still gets a proper error code
        except ai.AIError as e:
            return self._json(400 if str(e).startswith(("This", "bad")) else 502, {"error": str(e)})

        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self._common_headers()
        self.end_headers()
        # Closing the parts is what makes Ollama stop generating.
        with contextlib.closing(parts):
            try:
                for part in itertools.chain([first] if first else [], parts):
                    self.wfile.write(json.dumps(part, ensure_ascii=False).encode("utf-8") + b"\n")
                    self.wfile.flush()
            except ai.AIError as e:
                self._stream_error(str(e))
            except OSError:
                pass  # client went away

    def _is_gone(self):
        """Whether the app closed the connection. It never sends anything while it listens."""
        try:
            return bool(select.select([self.connection], [], [], 0)[0])
        except (OSError, ValueError):
            return True

    def _follow(self, answer):
        """Sends an answer as it's written. It goes on when the app leaves."""
        self.close_connection = True
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self._common_headers()
        self.end_headers()
        with contextlib.closing(answer.follow(self._is_gone)) as parts:
            try:
                for part in parts:
                    self.wfile.write(json.dumps(part, ensure_ascii=False).encode("utf-8") + b"\n")
                    self.wfile.flush()
            except OSError:
                pass

    def _api_answer(self, does):
        """Follow, stop or leave the answer in one of the person's own chats."""
        req = self._json_body(2000)
        if req is None:
            return
        if not self.person:
            return self._json(403, {"error": NO_PERSON})
        if does == "follow":
            answer = ANSWERS.get(self.person, req.get("chat"))
            return self._follow(answer) if answer else self._json(404, {"error": "There is no answer on its way."})
        getattr(ANSWERS, does)(self.person, req.get("chat"))
        self._json(200, {"ok": True})

    def _api_person(self, path):
        """The person's own settings, memory and chats. There is no way to name someone else here."""
        get = self.command == "GET"
        if path == "/api/me" and get and not self.person:
            # Whose device it is, so it can greet them. Nothing more over an unencrypted connection.
            person = self.device.get("person", "") if self.device["id"] != coding.Coding.PC else ""
            return self._json(200, {"person": person and {"id": person, "name": PEOPLE.first_name(person)} or None, "limited": bool(person)})
        q = {k: v[0] for k, v in parse_qs(urlsplit(self.path).query).items()} if get else self._json_body(
            {"/api/chats/save": MAX_SAVED_CHAT, "/api/files/save": MAX_SAVED_FILE}.get(path, 100_000))
        if q is None:
            return
        if not self.person:
            return self._json(403, {"error": NO_PERSON})
        try:
            if path == "/api/me":
                about = PEOPLE.about(self.person) if get else PEOPLE.ask("change", self.person, **{k: q.get(k) for k in ("callMe", "instructions", "memoryOn", "notify")})
            elif path == "/api/me/forget" and not get:
                if q.get("all") is True:
                    PEOPLE.forget_heard(self.person)
                about = PEOPLE.ask("forget", self.person, id=q.get("id"), all=q.get("all") is True)
            elif path == "/api/chats" and get:
                after = q.get("after", "0")
                found = PEOPLE.store.ask("chats", self.person, after=int(after) if after.isdigit() else -1)
                return self._json(200, {**found, "running": ANSWERS.running(self.person)})
            elif path == "/api/chats/save" and not get:
                return self._json(200, PEOPLE.store.ask("save", self.person, chat=q.get("chat"), base=q.get("base"), restore=q.get("restore") is True))
            elif path == "/api/chats/delete" and not get:
                ANSWERS.stop(self.person, q.get("id"))
                return self._json(200, PEOPLE.store.ask("delete", self.person, id=q.get("id")))
            elif path == "/api/files" and get:
                return self._json(200, PEOPLE.store.ask("file_get", self.person, id=q.get("id")))
            elif path == "/api/files/save" and not get:
                return self._json(200, PEOPLE.store.ask("file_put", self.person, id=q.get("id"), contents=q.get("contents")))
            else:
                return self._json(404, {"error": "not found"})
        except people.StoreError as e:
            return self._json(503 if e.is_away else 400, {"error": str(e)})
        self._json(200, {"person": {"id": self.person, "name": PEOPLE.first_name(self.person, about)}, "limited": False, **about})

    def _api_attach(self):
        """Reads an attached file. The app keeps the result and sends it along with the question."""
        data = self._body(MAX_FILE)
        if data is None:
            return
        try:
            self._json(200, attachments.read("", data))
        except attachments.CantRead as e:
            self._json(400, {"error": str(e)})

    def _api_title(self):
        req = self._json_body(100_000)
        if req is None:
            return
        try:
            self._json(200, {"title": ai.title(str(req.get("model", "")), str(req.get("text", "")))})
        except ai.AIError as e:
            self._json(502, {"error": str(e)})

    def _api_warm(self):
        req = self._json_body(2000)
        if req is None:
            return
        if ai.short_name(str(req.get("model", ""))) in ai.PROFILES:
            ai.warm(req["model"])
        if req.get("speech") is True:
            SPEECH.warm()
        self._json(200, {"ok": True})

    def _api_code(self, path):
        """Coding sessions. These can change files, so they need more than a key: an encrypted
        connection, and for other computers a permission that is only given on the PC."""
        device = {**self.device, "person": self.person}
        if device["id"] != coding.Coding.PC and not self._is_encrypted():
            return self._json(403, {"error": "Work is in the apps, not in a browser on another device."})
        name = path.removeprefix("/api/code").strip("/")
        try:
            if self.command == "GET":
                if name == "":
                    return self._json(200, CODING.overview(device))
                if name == "session":
                    q = {k: v[0] for k, v in parse_qs(urlsplit(self.path).query).items()}
                    if re.fullmatch(r"[0-9a-f]{30}", q.get("id", "")):  # a picture: the session (16), the message (12) and its number (2), in one id the Home Assistant link lets through
                        return self._json(200, {"image": CODING.picture(device, q["id"][:16], q["id"][16:28], int(q["id"][28:], 16))})
                    return self._json(200, CODING.watch(device, q.get("id"), int(q.get("after", 0)), int(q.get("wait", 0)), q.get("away") == "1"))
                return self._json(404, {"error": "not found"})
            req = self._json_body(MAX_CHAT)
            if req is None:
                return
            if name in ("folder", "folder/remove"):
                if not self._at_pc():
                    return self._json(403, {"error": "Folders are opened on the computer they are on."})
                if name == "folder":
                    return self._json(200, {"folder": CODING.add_folder(str(req.get("path", "")))})
                CODING.remove_folder(req.get("path"))
                return self._json(200, {"ok": True})
            if name == "computer":
                return self._json(200, CODING.poll(device, req))
            if name == "new":
                return self._json(200, CODING.create(device, req))
            does = {"say": CODING.say, "answer": CODING.answer, "stop": CODING.stop, "mode": CODING.set_mode, "delete": CODING.delete, "undo": CODING.undo}.get(name)
            if not does:
                return self._json(404, {"error": "not found"})
            does(device, req)
            self._json(200, {"ok": True})
        except KeyError:
            self._json(404, {"error": "This session is gone."})
        except PermissionError:
            self._json(403, {"error": "Work isn’t on for this device. Turn it on on your PC, under Phones and Macs."})
        except ValueError as e:
            self._json(400, {"error": str(e)})

    def _stream_error(self, message):
        try:
            self.wfile.write(json.dumps({"error": message}).encode("utf-8") + b"\n")
        except OSError:
            pass

    def _api_transcribe(self):
        if not SPEECH.program:
            return self._json(501, {"error": "Speech isn’t set up on your PC."})
        wav = self._body(32000 * MAX_SPEECH_SECONDS + 1000)
        if wav is None:
            return
        try:
            text = SPEECH.text(wav, self.headers.get("X-Language", "auto"))
        except (ValueError, EOFError, wave.Error):
            return self._json(400, {"error": "bad recording"})
        except Exception as e:
            self.log_message("speech failed: %s", type(e).__name__)
            return self._json(500, {"error": "Your PC couldn’t turn that into text. Try again."})
        self._json(200, {"text": text})

    # ---------- routing ----------

    def _refused(self, path):
        """Answers and returns True when this request may not continue."""
        if not self._allowed_source():
            self.close_connection = True
            self._json(403, {"error": "forbidden"})
            return True
        self.device = {"id": coding.Coding.PC, "name": "PC"} if self._at_pc() else None
        self.person = PEOPLE.at_pc if self.device and PEOPLE.store.is_set_up else ""
        if path in ("/api/devices", "/api/people") or path.startswith(("/api/devices/", "/api/people/")):
            if not self._at_pc():
                self.close_connection = True
                self._json(403, {"error": "Only the PC itself can manage devices."})
                return True
        elif path.startswith("/api/") and path not in ("/api/health", "/api/pair"):
            is_open = not self._is_encrypted()
            self.device = self.device or DEVICES.check(self.headers.get("Authorization"), is_open)
            if not self.device:
                self.close_connection = True
                self._json(401, {"error": "unauthorized"})
                return True
            # Someone on the same Wi-Fi could have seen a key that was sent unencrypted, so it never opens anyone's chats.
            if not self.person and PEOPLE.store.is_set_up and not self.device.get("open"):
                self.person = self.device.get("person", "")
        return False

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if self._refused(path):
            return
        if not path.startswith("/api/"):
            return self._static()
        if path == "/api/models":
            return self._api_models()
        if path == "/api/health":
            return self._json(200, {"ok": True, "app": APP_NAME, "speech": bool(SPEECH.program), "pc": self._at_pc()})
        if path == "/api/key":  # Home Assistant asks this before it accepts an upload
            return self._json(200, {"ok": True})
        if path == "/api/stats":
            return self._json(200, STATS.read())
        if path == "/api/code" or path.startswith("/api/code/"):
            return self._api_code(path)
        if path in ("/api/me", "/api/chats", "/api/files"):
            return self._api_person(path)
        if path == "/api/people":
            try:
                return self._json(200, {"people": PEOPLE.all() if PEOPLE.store.is_set_up else [], "pc": PEOPLE.at_pc})
            except people.StoreError as e:
                return self._json(503, {"error": str(e)})
        if path == "/api/devices":
            return self._json(200, {"devices": DEVICES.public(), "remote": bool(remote_address()), "address": LOCAL_NAME})
        return self._json(404, {"error": "not found"})

    do_HEAD = do_GET

    def _api_push(self):
        req = self._json_body(2000)
        if req is None:
            return
        token, secret = str(req.get("token") or ""), str(req.get("secret") or "")
        if not re.fullmatch(r"[0-9a-f]{64,200}", token) or not re.fullmatch(r"([A-Za-z0-9+/]{43}=)?", secret) or not self.person or self.device["id"] == coding.Coding.PC:
            return self._json(400, {"error": "bad request"})
        DEVICES.notify(self.device["id"], token, req.get("sandbox") is True, secret)
        return self._json(200, {"ok": True})

    def do_POST(self):
        path = self.path
        if self._refused(path):
            return
        if path == "/api/chat":
            return self._api_chat()
        if path in ("/api/chat/follow", "/api/chat/stop", "/api/chat/leave"):
            return self._api_answer(path.rsplit("/", 1)[1])
        if path in ("/api/me", "/api/me/forget", "/api/chats/save", "/api/chats/delete", "/api/files/save"):
            return self._api_person(path)
        if path == "/api/push":
            return self._api_push()
        if path == "/api/transcribe":
            return self._api_transcribe()
        if path == "/api/attach":
            return self._api_attach()
        if path == "/api/title":
            return self._api_title()
        if path == "/api/warm":
            return self._api_warm()
        if path.startswith("/api/code/"):
            return self._api_code(path)
        if path == "/api/devices/cancel":
            DEVICES.cancel_code()
            return self._json(200, {"ok": True})
        if path in ("/api/pair", "/api/devices/code", "/api/devices/remove", "/api/devices/allow", "/api/devices/person", "/api/people/pc"):
            req = self._json_body(2000)
            if req is None:
                return
            if path in ("/api/devices/code", "/api/devices/person", "/api/people/pc"):
                person = str(req.get("person") or "")
                try:
                    if person and not PEOPLE.exists(person):
                        return self._json(400, {"error": "Home Assistant doesn’t know this person."})
                except people.StoreError as e:
                    return self._json(503, {"error": str(e)})
                if path == "/api/devices/code":
                    return self._json(200, DEVICES.new_code(person))
                if path == "/api/people/pc":
                    PEOPLE.set_at_pc(person)
                    return self._json(200, {"ok": True})
                return self._json(200 if DEVICES.give(req.get("id"), person) else 404, {"ok": True})
            if path == "/api/devices/remove":
                CODING.forget(req.get("id"))
                return self._json(200 if DEVICES.remove(req.get("id")) else 404, {"ok": True})
            if path == "/api/devices/allow":
                if req.get("code") is not True:
                    CODING.forget(req.get("id"))  # what is running on that computer stops at once
                return self._json(200 if DEVICES.allow_code(req.get("id"), req.get("code") is True) else 404, {"ok": True})
            key = DEVICES.pair(req.get("code", ""), req.get("name", ""), not self._is_encrypted() and not self._at_pc())
            if not key:
                time.sleep(1)
                return self._json(403, {"error": "That code isn’t right, or it ran out. Get a new one on your PC."})
            return self._json(200, {"key": key, "remote": remote_address()})
        self.close_connection = True
        return self._json(404, {"error": "not found"})

    def log_message(self, fmt, *args):
        log(fmt % args)


def log(text):
    # Plain text only, so a crafted address can't write fake lines. No chats and no keys.
    text = "".join(c if c.isprintable() else "?" for c in text)
    if sys.stderr:
        print(time.strftime("%Y-%m-%d %H:%M:%S"), text[:300], file=sys.stderr, flush=True)


class WebServer(ThreadingHTTPServer):
    # On Windows, address reuse would let a second program share the port and take requests.
    allow_reuse_address = os.name != "nt"
    daemon_threads = True
    request_queue_size = 64  # the page asks for many files at once; Python's 5 can drop one

    def __init__(self, *args):
        self.slots = threading.BoundedSemaphore(64)  # so nobody can use up the PC's memory
        super().__init__(*args)

    def server_bind(self):
        if hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            return self.shutdown_request(request)
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        log(f"{client_address[0]} connection ended: {type(sys.exc_info()[1]).__name__}")


# ---------- regianini.local ----------

class LocalName(threading.Thread):
    """Answers "who is regianini.local?" on the home network (multicast DNS, RFC 6762)."""

    GROUP, MDNS_PORT = "224.0.0.251", 5353

    def __init__(self, name):
        super().__init__(daemon=True)
        self.name_bytes = b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0"
        self.joined = set()

    @staticmethod
    def questions(packet):
        """[(name, type)] in a query. Names here are never compressed enough to matter, but follow pointers safely."""
        _, flags, count = struct.unpack(">HHH", packet[:6])
        if flags & 0x8000:
            return []
        out, at = [], 12
        for _ in range(min(count, 20)):
            labels, pos, jumps, end = [], at, 0, None
            while packet[pos]:
                n = packet[pos]
                if n & 0xC0:
                    if jumps > 5:
                        return out
                    end = end or pos + 2
                    pos, jumps = struct.unpack(">H", packet[pos:pos + 2])[0] & 0x3FFF, jumps + 1
                else:
                    labels.append(packet[pos:pos + 1 + n].lower())
                    pos += n + 1
            at = end or pos + 1
            out.append((b"".join(labels) + b"\0", struct.unpack(">H", packet[at:at + 2])[0]))
            at += 4
        return out

    def answer(self, ip, query=None):
        # The address, plus an NSEC record saying there is no IPv6 one, so nobody waits for it.
        a = self.name_bytes + struct.pack(">HHIH", 1, 0x8001, 120, 4) + socket.inet_aton(ip)
        nsec = self.name_bytes + struct.pack(">HHIH", 47, 0x8001, 120, len(self.name_bytes) + 3) + self.name_bytes + b"\0\x01\x40"
        if query is None:
            return struct.pack(">HHHHHH", 0, 0x8400, 0, 1, 0, 1) + a + nsec
        # A plain DNS client expects its own question back.
        question = self.name_bytes + struct.pack(">HH", 1, 1)
        return query[:2] + struct.pack(">HHHHH", 0x8400, 1, 1, 0, 0) + question + a.replace(b"\x80\x01", b"\0\x01", 1)

    @staticmethod
    def my_ip_towards(other):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect((other, 9))  # sends nothing, only picks the network card
            return s.getsockname()[0]

    def join_networks(self, sock):
        try:
            ips = {i[4][0] for i in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)}
        except OSError:
            return
        for ip in ips - self.joined - {"127.0.0.1"}:
            try:
                sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton(self.GROUP) + socket.inet_aton(ip))
                self.joined.add(ip)
            except OSError:
                pass

    def run(self):
        while True:
            try:
                self.serve()
            except OSError as e:
                log(f"{LOCAL_NAME}: {e}")
            self.joined.clear()
            time.sleep(30)

    def serve(self):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if hasattr(socket, "SO_REUSEPORT"):
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
            sock.bind(("", self.MDNS_PORT))
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
            sock.settimeout(30)
            while True:
                self.join_networks(sock)
                try:
                    packet, sender = sock.recvfrom(9000)
                except (socket.timeout, ConnectionResetError):
                    continue
                try:
                    if not any(n == self.name_bytes and t in (1, 28, 255) for n, t in self.questions(packet)):
                        continue
                except (IndexError, struct.error):
                    continue
                if not ipaddress.ip_address(sender[0]).is_private:
                    continue
                ip = self.my_ip_towards(sender[0])
                if sender[1] != self.MDNS_PORT:
                    sock.sendto(self.answer(ip, packet), sender)
                    continue
                sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(ip))
                sock.sendto(self.answer(ip), (self.GROUP, self.MDNS_PORT))


def serve_encrypted():
    """The same server over TLS, with the PC's own certificate. The apps only trust that exact one."""
    certificate = DATA_DIR / "tls.pem"
    if not certificate.is_file():
        return None
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(certificate)
    server = WebServer((HOST, TLS_PORT), Handler)
    # The handshake happens in each connection's own thread, so a silent client can't block the rest.
    server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    return server


def main():
    if not WEB_DIR.is_dir():
        sys.exit("web/ directory not found next to server.py")
    if "--log" in sys.argv:  # in the background there is no window to write to
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        file = DATA_DIR / "server.log"
        if file.is_file() and file.stat().st_size > 1_000_000:
            os.replace(file, file.with_suffix(".old.log"))
        sys.stderr = open(file, "a", encoding="utf-8")
    httpd = WebServer((HOST, PORT), Handler)
    log(f"{APP_NAME}: http://localhost:{PORT}")
    extra = [serve_encrypted()]
    if PORT == 8787:  # the real one, not a test copy
        try:
            extra.append(WebServer((HOST, 80), Handler))  # so the address needs no :8787
        except OSError as e:
            log(f"port 80 is taken, use http://{LOCAL_NAME}:{PORT} ({e})")
        LocalName(LOCAL_NAME).start()
    for server in filter(None, extra):
        threading.Thread(target=server.serve_forever, daemon=True).start()
        log(f"also on port {server.server_port}")
    threading.Thread(target=SPEECH.find, daemon=True).start()
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
