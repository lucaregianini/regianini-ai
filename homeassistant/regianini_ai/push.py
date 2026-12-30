"""Notifications from the Regianini AI app itself, sent to Apple with the family's own key.

The key is a file from developer.apple.com, kept in this folder as AuthKey_<ten characters>.p8.
Apple's keys for one app work either for installs from Xcode or for TestFlight, so the TestFlight
one goes in the folder testflight/ in here. Without it nothing is sent. A new one is picked up without restarting anything.
The chat's name and the answer are locked with a secret only that iPhone has. Apple sees
which phone gets something and the words below, which show if the phone can't open the rest.
"""

import base64
import json
import logging
import os
import re
import threading
import time
from pathlib import Path

LOG = logging.getLogger(__name__)
TEAM, APP = "YOURTEAMID", "com.lucar.localai"
APPLE = {False: "https://api.push.apple.com", True: "https://api.sandbox.push.apple.com"}  # True: installed from Xcode
WORDS = {
    "answer": "Your answer is ready.",
    "failed": "Your question didn’t get an answer. Open the app to try again.",
    "asking": "A coding session needs your OK.",
    "finished": "A coding session is finished.",
}
LINK = re.compile(r"regianini://(chat|code)/[0-9A-Za-z-]{1,40}")
TOKEN = re.compile(r"[0-9a-f]{64,200}")
KEY_FILE = re.compile(r"AuthKey_([A-Z0-9]{10})\.p8")
NO_LONGER = {"Unregistered", "BadDeviceToken", "DeviceTokenNotForTopic", "ExpiredToken"}  # the app was removed, or signed out of notifications


def sealed(secret, title, text):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    nonce = os.urandom(12)
    return base64.b64encode(nonce + AESGCM(base64.b64decode(secret)).encrypt(nonce, json.dumps({"title": title, "body": text}, ensure_ascii=False).encode(), None)).decode()


class Push:
    def __init__(self, folder):
        self.folder = Path(folder)
        self.lock = threading.Lock()
        self.signed = {}  # key file -> (when, signature)

    def _key(self, sandbox):
        folder = self.folder if sandbox else self.folder / "testflight"
        found = [f for f in folder.glob("AuthKey_*.p8") if KEY_FILE.fullmatch(f.name)]
        return max(found, key=lambda f: f.stat().st_mtime) if found else None

    def _signature(self, file):
        """Apple refuses one older than an hour, and also new ones made too often."""
        import jwt
        with self.lock:
            if time.time() - self.signed.get(file, (0,))[0] > 2400:
                now = int(time.time())
                self.signed[file] = (now, jwt.encode({"iss": TEAM, "iat": now}, file.read_text(), algorithm="ES256", headers={"kid": KEY_FILE.fullmatch(file.name)[1]}))
            return self.signed[file][1]

    def _line(self):
        import httpx
        return httpx.Client(http2=True, timeout=10)

    def send(self, request):
        """Slow, so not on Home Assistant's own thread. The answer names the phones that no longer want any."""
        words, link, phones = WORDS.get(request.get("kind")), str(request.get("link") or ""), request.get("phones")
        if not words or not LINK.fullmatch(link) or not isinstance(phones, list) or not all(isinstance(p, dict) and TOKEN.fullmatch(str(p.get("token"))) for p in phones):
            return None
        keys = {sandbox: self._key(sandbox) for sandbox in (True, False)}
        phones = [p for p in phones if keys[p.get("sandbox") is True]]
        if not phones:
            return {"sent": 0, "gone": [], "key": any(keys.values())}
        ident = link.rsplit("/", 1)[1]
        title, text = str(request.get("title") or "")[:100] or "Regianini AI", str(request.get("text") or "")[:300] or words
        headers = {"apns-topic": APP, "apns-push-type": "alert", "apns-priority": "10",
                   "apns-expiration": str(int(time.time()) + 86400), "apns-collapse-id": ident}  # a newer one replaces the older one
        sent, gone = 0, []
        with self._line() as line:
            for phone in phones[:20]:
                try:
                    sandbox = phone.get("sandbox") is True
                    body = {"aps": {"alert": {"title": "Regianini AI", "body": words}, "sound": "default", "thread-id": "regianini-ai"}, "link": link}
                    if phone.get("secret"):
                        body["aps"]["mutable-content"], body["sealed"] = 1, sealed(phone["secret"], title, text)
                    answer = line.post(f"{APPLE[sandbox]}/3/device/{phone['token']}", content=json.dumps(body).encode(), headers={**headers, "authorization": "bearer " + self._signature(keys[sandbox])})
                    reason = "" if answer.status_code == 200 else str(answer.json().get("reason"))
                except Exception as error:  # one phone's trouble doesn't stop the others
                    reason = type(error).__name__
                if not reason:
                    sent += 1
                elif reason in NO_LONGER:
                    gone.append(phone["token"])
                else:
                    LOG.warning("Apple didn’t take a notification: %s", reason)
        return {"sent": sent, "gone": gone, "key": True}
