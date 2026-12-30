"""The family's store the way Home Assistant serves it: encrypted, with a key. For tests and for looking at the apps."""
import hashlib
import json
import ssl
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent / "homeassistant" / "regianini_ai"))
import store

PEOPLE = [{"id": "luca", "name": "Luca Regianini"}, {"id": "ana", "name": "Ana Souza"}]


def serve(folder, port=0, key="test-key"):
    """Starts it and returns (server, the "store" setting for the PC)."""
    pem = Path(folder) / "store.pem"
    if not pem.exists():
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(pem) + ".key", "-out", str(pem) + ".crt", "-days", "2", "-subj", "/CN=store"], check=True, capture_output=True)
        pem.write_text(Path(str(pem) + ".key").read_text() + Path(str(pem) + ".crt").read_text())
    data = store.Store(str(Path(folder) / "family.db"))

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            status = 200
            if self.headers.get("Authorization") != "Bearer " + key:
                status, out = 401, {"error": "unauthorized"}
            elif body["op"] == "people":
                out = {"people": PEOPLE}
            elif body["op"] == "notify":
                self.server.told.append((body["person"], body["kind"], body["link"]))
                self.server.words.append((body["title"], body["text"]))
                print("notify", body["person"], body["kind"], body["link"], body["title"], body["text"], flush=True)
                out = {"sent": 1, "gone": [p["token"] for p in body["phones"] if p["token"].startswith("dead")]}
            else:
                try:
                    out = data.handle(body)
                except store.Bad as e:
                    status, out = 400, {"error": str(e)}
            raw = json.dumps(out).encode()
            self.send_response(status)
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, *a):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.told, server.words, server.data = [], [], data
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(pem)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(Path(str(pem) + ".crt").read_text())).hexdigest()
    return server, {"address": f"https://127.0.0.1:{server.server_port}", "fingerprint": fingerprint, "key": key}


if __name__ == "__main__":  # python3 tests/mock_store.py DATA_FOLDER PORT
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    _, found = serve(folder, int(sys.argv[2]))
    (folder / "settings.json").write_text(json.dumps({"store": found}))
    print("store ready", flush=True)
    threading.Event().wait()
