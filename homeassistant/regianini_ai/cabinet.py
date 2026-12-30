"""The door to the family's chats and memory, for the PC only.

It has its own encrypted port on the home network. Home Assistant's own address, and so the
Home Assistant link from outside, doesn't lead here. It answers one address, the PC's, and
only with the key that was made for it. Of that key only a fingerprint is kept here.
"""

import hashlib
import hmac
import ipaddress
import json
import logging
import os
from pathlib import Path
import ssl
from datetime import UTC, datetime, timedelta

from aiohttp import web

from homeassistant.const import EVENT_HOMEASSISTANT_STOP

from .push import Push
from .store import Bad, Store

LOG = logging.getLogger(__name__)
MOST = 48 * 1024 * 1024


def make_certificate(file):
    """Once. The PC accepts exactly this one."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "Regianini AI store")])
    now = datetime.now(UTC)
    certificate = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key()).serial_number(x509.random_serial_number())
                   .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=36500)).sign(key, hashes.SHA256()))
    with open(os.open(file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as out:
        out.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        out.write(certificate.public_bytes(serialization.Encoding.PEM))


class Cabinet:
    def __init__(self, hass, folder, port, pc, key_hash):
        self.hass, self.folder, self.port, self.key_hash = hass, Path(folder), port, key_hash
        self.pc = ipaddress.ip_address(pc)
        self.runner = None
        self.push = Push(folder)

    def _open(self):
        self.folder.mkdir(mode=0o700, exist_ok=True)
        os.chmod(self.folder, 0o700)
        file = self.folder / "tls.pem"
        if not file.is_file():
            make_certificate(file)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.load_cert_chain(file)
        old = os.umask(0o077)
        try:
            self.store = Store(str(self.folder / "family.db"))
        finally:
            os.umask(old)
        return context

    async def start(self):
        context = await self.hass.async_add_executor_job(self._open)
        app = web.Application(client_max_size=MOST)
        app.router.add_post("/", self.answer)
        self.runner = web.AppRunner(app, access_log=None)
        await self.runner.setup()
        await web.TCPSite(self.runner, "0.0.0.0", self.port, ssl_context=context).start()
        self.hass.bus.async_listen_once(EVENT_HOMEASSISTANT_STOP, self._stop)

    async def _stop(self, _):
        await self.runner.cleanup()

    def _is_pc(self, request):
        kind, _, key = request.headers.get("Authorization", "").partition(" ")
        try:
            is_there = ipaddress.ip_address(request.remote or "") == self.pc
        except ValueError:
            is_there = False
        return is_there and kind == "Bearer" and hmac.compare_digest(hashlib.sha256(key.encode()).hexdigest(), self.key_hash)

    async def answer(self, request):
        if not self._is_pc(request):  # before reading anything
            LOG.warning("Refused a request to the family's store from %s", request.remote)
            return web.json_response({"error": "unauthorized"}, status=401)
        try:
            body = await request.json()
            if not isinstance(body, dict):
                raise Bad("bad request")
            if body.get("op") == "people":
                return web.json_response({"people": self.people()})
            if body.get("op") == "notify":
                sent = await self.hass.async_add_executor_job(self.push.send, body)
                if sent is None:
                    raise Bad("bad request")
                return web.json_response(sent)
            return web.json_response(await self.hass.async_add_executor_job(self.store.handle, body))
        except (Bad, json.JSONDecodeError) as error:
            return web.json_response({"error": str(error) if isinstance(error, Bad) else "bad request"}, status=400)
        except web.HTTPException:
            raise
        except Exception as error:  # the details stay in the log; no chat text is ever in them
            LOG.error("The family's store had a problem: %s", type(error).__name__)
            return web.json_response({"error": "The store on Home Assistant had a problem."}, status=500)

    def people(self):
        """The people Home Assistant knows."""
        return [{"id": s.attributes["id"], "name": s.attributes.get("friendly_name") or s.attributes["id"]}
                for s in self.hass.states.async_all("person") if s.attributes.get("id")]
