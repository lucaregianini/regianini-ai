"""Run: python3 -m unittest tests/server_test.py"""
import http.client
import json
import socket
import struct
import sys
import tempfile
import threading
import unittest
import wave
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
from pathlib import Path

sys.path[:0] = [str(Path(__file__).parent), str(Path(__file__).parent.parent)]
import ai
import attachments
import mock_ollama
import server


real_sleep = server.time.sleep
AWAY = {"Host": "regianini.local"}  # how another device on the network arrives


class ServerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.servers = [ThreadingHTTPServer(("127.0.0.1", 0), h) for h in (mock_ollama.Handler, server.Handler)]
        for s in cls.servers:
            threading.Thread(target=s.serve_forever, daemon=True).start()
        cls.ollama, cls.port = (s.server_port for s in cls.servers)
        server.Handler.log_message = lambda *a: None

    @classmethod
    def tearDownClass(cls):
        for s in cls.servers:
            s.shutdown()
            s.server_close()

    def setUp(self):
        ai.OLLAMA_URL = f"http://127.0.0.1:{self.ollama}"
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        server.DATA_DIR = Path(self.folder.name)
        server.DEVICES = server.Devices(self.folder.name)
        server.time.sleep = lambda s: None  # skip the pause after a wrong code
        self.addCleanup(setattr, server.time, "sleep", real_sleep)

    def call(self, method, path, body=None, headers={}):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=20)
        c.request(method, path, json.dumps(body) if body is not None else None, headers)
        r = c.getresponse()
        data = r.read()
        c.close()
        return r.status, data

    def ask(self, text, **extra):
        return self.call("POST", "/api/chat", {"model": extra.pop("model", "m"), "messages": [{"role": "user", "content": text}], **extra})

    def test_listen_address_becomes_connect_address(self):
        for given, want in [("0.0.0.0", "http://127.0.0.1:11434"), ("0.0.0.0:9000", "http://127.0.0.1:9000"),
                            ("http://box:1", "http://box:1"), ("127.0.0.1", "http://127.0.0.1:11434"), ("[::]", "http://127.0.0.1:11434")]:
            self.assertEqual(ai.ollama_url(given), want)

    def test_health_and_page_use_the_app_name(self):
        self.assertEqual(json.loads(self.call("GET", "/api/health")[1]), {"ok": True, "app": server.APP_NAME, "speech": False, "pc": True})
        page = self.call("GET", "/")[1].decode()
        self.assertIn(f"<title>{server.APP_NAME}</title>", page)
        self.assertNotIn("{{", page)

    def test_files_outside_web_are_refused(self):
        for path in ("/../server.py", "/%2e%2e/server.py", "/..%2fserver.py"):
            self.assertEqual(self.call("GET", path)[0], 403)

    def test_stream_and_think_switch(self):
        lines = [json.loads(x) for x in self.ask("hi")[1].splitlines()]
        self.assertTrue(lines[-1]["done"])
        self.assertTrue(any(x["message"].get("thinking") for x in lines))
        lines = [json.loads(x) for x in self.ask("hi", think=False)[1].splitlines()]
        self.assertFalse(any(x["message"].get("thinking") for x in lines))

    def test_errors(self):
        self.assertEqual(self.ask("error"), (502, b'{"error": "model runner ran out of memory"}'))
        self.assertEqual(self.call("POST", "/api/chat", {})[0], 400)
        ai.OLLAMA_URL = "http://127.0.0.1:1"
        self.assertEqual(self.ask("hi")[0], 502)

    def pair(self):
        code = json.loads(self.call("POST", "/api/devices/code")[1])["code"]
        status, data = self.call("POST", "/api/pair", {"code": code.lower(), "name": "Luca's <b>iPhone</b>"}, AWAY)
        self.assertEqual(status, 200)
        return json.loads(data)["key"]

    def test_other_devices_need_their_own_key(self):
        for method, path, body in (("GET", "/api/models", None), ("POST", "/api/chat", {"model": "m", "messages": [{}]}), ("POST", "/api/transcribe", {})):
            self.assertEqual(self.call(method, path, body, AWAY)[0], 401, path)
            for wrong in ("", "Bearer", "Bearer x", "Bearer " + "a" * 43, "Basic " + "a" * 43, "Bearer " + "a" * 5000):
                self.assertEqual(self.call(method, path, body, {**AWAY, "Authorization": wrong})[0], 401, wrong[:20])
        key = self.pair()
        self.assertEqual(self.call("GET", "/api/models", headers={**AWAY, "Authorization": "Bearer " + key})[0], 200)
        stored = (server.DATA_DIR / "devices.json").read_text()
        self.assertNotIn(key, stored)
        device = json.loads(self.call("GET", "/api/devices")[1])["devices"][0]
        self.assertNotIn("<", device["name"])
        self.assertNotIn("hash", device)
        self.assertEqual(self.call("POST", "/api/devices/remove", {"id": device["id"]})[0], 200)
        self.assertEqual(self.call("GET", "/api/models", headers={**AWAY, "Authorization": "Bearer " + key})[0], 401)

    def test_codes_work_once_run_out_and_cannot_be_guessed(self):
        code = json.loads(self.call("POST", "/api/devices/code")[1])["code"]
        self.assertEqual(self.call("POST", "/api/pair", {"code": code}, AWAY)[0], 200)
        self.assertEqual(self.call("POST", "/api/pair", {"code": code}, AWAY)[0], 403)
        self.assertEqual(self.call("POST", "/api/pair", {"code": ""}, AWAY)[0], 403)
        code = json.loads(self.call("POST", "/api/devices/code")[1])["code"]
        for _ in range(5):
            self.assertEqual(self.call("POST", "/api/pair", {"code": "AAAA-AAAA"}, AWAY)[0], 403)
        self.assertEqual(self.call("POST", "/api/pair", {"code": code}, AWAY)[0], 403)
        code = json.loads(self.call("POST", "/api/devices/code")[1])["code"]
        server.DEVICES.expires = 0
        self.assertEqual(self.call("POST", "/api/pair", {"code": code}, AWAY)[0], 403)

    def test_only_the_pc_manages_devices(self):
        headers = {**AWAY, "Authorization": "Bearer " + self.pair()}
        self.assertEqual(self.call("GET", "/api/devices", headers=headers)[0], 403)
        for path in ("/api/devices/code", "/api/devices/remove", "/api/devices/cancel"):
            self.assertEqual(self.call("POST", path, {}, headers)[0], 403)

    def test_other_websites_are_refused(self):
        port = self.port
        for headers in ({"Origin": "https://evil.example"}, {"Origin": "null"}, {"Sec-Fetch-Site": "cross-site"},
                        {"Host": "evil.example"}, {"Host": f"evil.example:{port}"}, {"Host": "127.0.0.1.evil.example"}, {"Host": ""}):
            self.assertEqual(self.call("GET", "/api/models", headers=headers)[0], 403, headers)
            self.assertEqual(self.call("POST", "/api/devices/code", {}, headers)[0], 403, headers)
        self.assertEqual(self.call("GET", "/api/models", headers={"Origin": f"http://127.0.0.1:{port}"})[0], 200)

    def test_page_cannot_load_or_send_anything_elsewhere(self):
        c = http.client.HTTPConnection("127.0.0.1", self.port)
        c.request("GET", "/")
        r = c.getresponse()
        r.read()
        policy = r.headers["Content-Security-Policy"]
        c.close()
        self.assertIn("default-src 'none'", policy)
        self.assertIn("connect-src 'self'", policy)
        self.assertNotIn("Python", r.headers["Server"])

    def test_huge_or_broken_requests(self):
        for length, want in (("999999999999", 413), ("-5", 411), ("x", 411)):
            c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
            c.putrequest("POST", "/api/chat")
            c.putheader("Content-Length", length)
            c.endheaders()
            self.assertEqual(c.getresponse().status, want)
            c.close()
        self.assertEqual(self.call("POST", "/api/chat", [1])[0], 400)
        self.assertEqual(self.call("GET", "/%00")[0], 404)

    def test_profiles_get_nice_names_and_hide_the_rest(self):
        found = json.loads(self.call("GET", "/api/models")[1])["models"]
        self.assertEqual([m["label"] for m in found], ["Everyday", "Long Read", "Marathon"])
        self.assertEqual(found[0]["name"], "qwen3.8-general:latest")
        self.assertEqual(self.call("POST", "/api/chat", {"model": "big:120b-cloud", "messages": [{}]})[0], 400)

    def wav(self, rate=16000, sample=b"\0\x10"):
        out = BytesIO()
        with wave.open(out, "wb") as w:
            w.setnchannels(1), w.setsampwidth(2), w.setframerate(rate)
            w.writeframes(sample * rate)
        return out.getvalue()

    def test_speech(self):
        seen = []

        class Whisper(BaseHTTPRequestHandler):
            def do_POST(self):
                seen.append(self.rfile.read(int(self.headers["Content-Length"])))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps({"text": " Olá,\n tudo bem? [BLANK_AUDIO]\n"}).encode())

            def log_message(self, *a):
                pass
        whisper = ThreadingHTTPServer(("127.0.0.1", 0), Whisper)
        threading.Thread(target=whisper.serve_forever, daemon=True).start()
        self.addCleanup(whisper.server_close)
        self.addCleanup(whisper.shutdown)
        self.assertEqual(self.raw(self.wav())[0], 501)
        speech = server.SPEECH
        speech.program, speech.PORT, speech.ready = "whisper", whisper.server_port, lambda: None
        self.addCleanup(setattr, speech, "program", None)
        self.assertEqual(json.loads(self.raw(self.wav(), "pt")[1]), {"text": "Olá, tudo bem?"})
        self.assertIn(b'name="language"\r\n\r\npt\r\n', seen[0])
        self.assertIn(b"\0\x10" * 16000, seen[0])
        self.assertEqual(json.loads(self.raw(self.wav(sample=b"\5\0"))[1]), {"text": ""})
        self.assertEqual(len(seen), 1)  # silence never reaches Whisper
        self.raw(self.wav(), 'en"; x')
        self.assertIn(b'name="language"\r\n\r\nauto\r\n', seen[1])
        for bad in (b"", b"#EXTM3U\nfile:///etc/passwd", self.wav(8000)):
            self.assertEqual(self.raw(bad)[0], 400)
        self.assertEqual([speech.effort(s) for s in (1, 10, 29)], [512, 628, 0])

    def test_titles_warming_and_stats(self):
        self.assertEqual(json.loads(self.call("POST", "/api/title", {"model": "m", "text": "plan my weekend"})[1]), {"title": "Weekend Plan"})
        self.assertEqual(self.call("POST", "/api/warm", {"model": "qwen3.8-general"})[0], 200)
        self.assertEqual(json.loads(self.call("GET", "/api/stats")[1])["model"], "Everyday")
        for path in ("/api/title", "/api/warm", "/api/attach"):
            self.assertEqual(self.call("POST", path, {}, AWAY)[0], 401)
        self.assertEqual(self.call("GET", "/api/stats", headers=AWAY)[0], 401)

    def test_search_happens_before_the_answer(self):
        asked = []
        real = ai._exa
        self.addCleanup(setattr, ai, "_exa", real)
        ai._exa = lambda name, args: asked.append((name, args)) or "Title: Rewise\nURL: https://rewise.example/about"
        lines = [json.loads(x) for x in self.ask("look up rewise", model="qwen3.8-general")[1].splitlines()]
        self.assertEqual(lines[0], {"search": "rewise company"})
        self.assertEqual(asked[0][1]["query"], "rewise company")
        self.assertEqual([x.get("done") for x in lines].count(True), 1)
        self.assertIn("web is searched before you answer", mock_ollama.Handler.last["messages"][0]["content"])
        # It was looked up before the model said anything, and the question to the model had the results.
        self.assertEqual([m["role"] for m in mock_ollama.Handler.last["messages"]], ["system", "user", "assistant", "tool"])
        self.assertIn("rewise.example", mock_ollama.Handler.last["messages"][-1]["content"])
        self.assertEqual(mock_ollama.Handler.looked["messages"][:-1], mock_ollama.Handler.last["messages"][:2])  # so a long chat isn't read twice
        # An older app that still says search=false gets it too. Small talk isn't looked up.
        asked.clear()
        self.ask("look up rewise", search=False)
        self.assertEqual(len(asked), 1)
        asked.clear()
        self.ask("hello there")
        self.assertEqual(asked, [])
        # A model that only wants to search is told to answer, so the answer is never empty.
        lines = [json.loads(x) for x in self.ask("never stop", model="qwen3.8-general")[1].splitlines()]
        self.assertEqual(len(asked), ai.ROUNDS)
        self.assertEqual("".join(x.get("message", {}).get("content", "") for x in lines).strip(), "Enough.")

    def test_the_loaded_model_is_kept(self):
        """They are the same model with different room, so changing it for nothing only makes people wait."""
        real = ai.loaded
        self.addCleanup(setattr, ai, "loaded", real)
        short, long = [{"content": "hi"}], [{"content": "word " * 20000}]
        for here, model, messages, side, want in (
                ([], "qwen3.8-general", short, False, "qwen3.8-general"),
                (["qwen3.8-local"], "qwen3.8-general", short, False, "qwen3.8-local"),  # after a chat with a picture
                (["qwen3.8-local"], "qwen3.8-general", short, True, "qwen3.8-local"),
                (["qwen3.8-local"], "qwen3.8-general", long, False, "qwen3.8-general"),  # doesn't fit
                (["qwen3.8-local"], "qwen3.8-general", long, True, "qwen3.8-general"),
                (["qwen3.8-200k"], "qwen3.8-general", short, False, "qwen3.8-general"),  # slower
                (["qwen3.8-200k"], "qwen3.8-general", long, True, "qwen3.8-200k"),
                (["qwen3.8-general"], "qwen3.8-200k", short, False, "qwen3.8-general"),
                (["qwen3.8-general"], "qwen3.8-200k", long, False, "qwen3.8-200k"),
                (["something-else"], "qwen3.8-general", short, True, "qwen3.8-general"),
                (["qwen3.8-general"], "other", short, True, "other")):
            ai.loaded = lambda: here
            self.assertEqual(ai.at_hand(model, messages, side), want, (here, model, side))
        ai.loaded = lambda: ["qwen3.8-local"]
        self.ask("hello there", model="qwen3.8-general")
        self.assertEqual(mock_ollama.Handler.last["model"], "qwen3.8-local")

    def test_only_known_pages_can_be_opened(self):
        """A web page or a file can't make the AI send the chat out inside an address."""
        real = ai._exa
        self.addCleanup(setattr, ai, "_exa", real)
        ai._exa = lambda name, args: "See https://good.example/a."
        web = ai.Web(["Read https://linked.example/x please"])
        self.assertIn("Only pages", web.run("web_page", {"url": "https://evil.example/?chat=secret"})[1])
        self.assertIn("See", web.run("web_page", {"url": "https://linked.example/x"})[1])
        self.assertIn("Only pages", web.run("web_page", {"url": "https://good.example/a?chat=secret"})[1])
        self.assertIn("See", web.run("web_page", {"url": "https://good.example/a"})[1])

    def test_pictures_use_the_model_that_can_see(self):
        self.call("POST", "/api/chat", {"model": "qwen3.8-general", "messages": [{"role": "user", "content": "what is this", "images": ["aGk="]}]})
        self.assertEqual(mock_ollama.Handler.last["model"], ai.VISION)

    def test_too_long_says_which_model_fits(self):
        status, data = self.ask("a" * 300_000, model="qwen3.8-general")
        self.assertEqual(status, 400)
        self.assertIn("Marathon", json.loads(data)["error"])

    def test_attachments(self):
        def office(**files):
            out = BytesIO()
            with zipfile.ZipFile(out, "w") as z:
                for name, text in files.items():
                    z.writestr(name.replace("__", "/") + ".xml", text)
            return out.getvalue()
        w = 'xmlns:w="http://x/w"'
        self.assertEqual(attachments.read("", office(word__document=f"<w:d {w}><w:p><w:r><w:t>Olá</w:t></w:r></w:p><w:p><w:r><w:t>dois</w:t></w:r></w:p></w:d>")), {"text": "Olá\ndois"})
        sheet = office(xl__workbook='<w><sheet name="Casa"/></w>', xl__sharedStrings="<s><si><t>luz</t></si></s>", xl__worksheets__sheet1='<w><row><c t="s"><v>0</v></c><c><v>42</v></c></row></w>')
        self.assertEqual(attachments.read("", sheet), {"text": "Sheet: Casa\nluz\t42"})
        self.assertEqual(attachments.read("", "ação".encode()), {"text": "ação"})
        self.assertEqual(list(attachments.read("", b"\xff\xd8\xff123")), ["images"])
        bomb = office(word__document='<!DOCTYPE x [<!ENTITY a "aaaa">]><x>&a;</x>')
        for bad in (b"", b"\0\1\2", b"PK\x03\x04junk", bomb, office(other="<x/>")):
            with self.assertRaises(attachments.CantRead):
                attachments.read("", bad)

    def raw(self, body, language="auto"):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        c.request("POST", "/api/transcribe", body, {"X-Language": language})
        r = c.getresponse()
        data = r.read()
        c.close()
        return r.status, data

    def test_local_name(self):
        name = server.LocalName("regianini.local")
        ask = struct.pack(">HHHHHH", 7, 0, 1, 0, 0, 0) + b"\x09REGIANINI\x05local\0" + struct.pack(">HH", 1, 1)
        self.assertEqual(name.questions(ask), [(name.name_bytes, 1)])
        self.assertIn(socket.inet_aton("192.168.1.50"), name.answer("192.168.1.50"))
        self.assertEqual(name.answer("192.168.1.50", ask)[:2], b"\0\7")
        loop = struct.pack(">HHHHHH", 0, 0, 1, 0, 0, 0) + b"\xc0\x0c\0\1\0\1"
        self.assertEqual(name.questions(loop), [])


if __name__ == "__main__":
    unittest.main()
