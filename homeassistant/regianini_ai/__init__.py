"""Lets paired phones and Macs reach Regianini AI through the Home Assistant link.

It passes on exactly the requests listed in ROUTES, and only with a device key that
the PC accepts. It gives no access to Home Assistant, and a Home Assistant login gives
no access to the AI. Pairing, managing devices, sharing folders and web pages are never
available from outside.

It also keeps the family's chats and memory, see cabinet.py, and sends the app's notifications, see push.py.

configuration.yaml:
    regianini_ai:
      address: https://192.168.1.50:8788
      fingerprint: <SHA-256 of the PC's certificate, 64 hex digits>
      store_key: <SHA-256 of the PC's key to the store, 64 hex digits>
"""

import asyncio
import logging
import re
from urllib.parse import urlsplit

import aiohttp
from aiohttp import web
import voluptuous as vol

from homeassistant.components.http import HomeAssistantView
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.aiohttp_client import async_get_clientsession

from .cabinet import Cabinet

STORE_PORT = 8793
DOMAIN = "regianini_ai"
CONFIG_SCHEMA = vol.Schema(
    {DOMAIN: vol.Schema({
        vol.Required("address"): cv.url,
        vol.Required("fingerprint"): cv.matches_regex(r"^[0-9a-f]{64}$"),
        vol.Optional("store_key"): cv.matches_regex(r"^[0-9a-f]{64}$"),
    })},
    extra=vol.ALLOW_EXTRA,
)

LOG = logging.getLogger(__name__)
KEY = re.compile(r"Bearer [A-Za-z0-9_-]{43}")
MB = 1024 * 1024
ROUTES = {  # what the apps may ask for from outside, and how large each request may be
    ("GET", "models"): 0, ("GET", "stats"): 0, ("GET", "code"): 0, ("GET", "code/session"): 0,
    ("POST", "chat"): 24 * MB, ("POST", "attach"): 20 * MB, ("POST", "transcribe"): 6 * MB,
    ("POST", "title"): MB, ("POST", "warm"): MB,
    ("POST", "code/new"): 24 * MB, ("POST", "code/say"): 24 * MB, ("POST", "code/computer"): 24 * MB,
    ("POST", "push"): MB, ("GET", "me"): 0, ("GET", "chats"): 0, ("GET", "files"): 0,
    ("POST", "me"): MB, ("POST", "me/forget"): MB, ("POST", "chats/save"): 8 * MB, ("POST", "chats/delete"): MB, ("POST", "files/save"): 32 * MB,
    ("POST", "chat/follow"): MB, ("POST", "chat/stop"): MB, ("POST", "chat/leave"): MB,
    ("POST", "code/answer"): MB, ("POST", "code/stop"): MB, ("POST", "code/mode"): MB, ("POST", "code/undo"): MB, ("POST", "code/delete"): MB,
}
NUMBER = re.compile(r"[0-9]{1,16}")
QUERY = {
    "code/session": {"id": re.compile(r"[0-9a-f]{1,40}"), "after": NUMBER, "wait": re.compile(r"[0-9]{1,2}"), "away": re.compile(r"1")},
    "chats": {"after": NUMBER},
    "files": {"id": re.compile(r"[0-9A-F-]{36}")},
}
STREAMS = ("chat", "chat/follow")
LANGUAGE = re.compile(r"[a-z]{2,4}")
HEADERS = {"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "default-src 'none'; sandbox"}


async def async_setup(hass, config):
    settings = config[DOMAIN]
    door = Door(hass, settings["address"].rstrip("/"), settings["fingerprint"])
    for path in dict.fromkeys(path for _, path in ROUTES):
        hass.http.register_view(PassOn(door, path))
    if "store_key" in settings:
        try:
            await Cabinet(hass, hass.config.path(DOMAIN), STORE_PORT, urlsplit(settings["address"]).hostname, settings["store_key"]).start()
        except Exception:  # the way in from outside must keep working without it
            LOG.exception("The family's store could not start")
    return True


class Door:
    def __init__(self, hass, address, fingerprint):
        self.session = async_get_clientsession(hass)
        self.address = address
        # Only this exact certificate is accepted, so nothing else on the network can pose as the PC.
        self.pin = aiohttp.Fingerprint(bytes.fromhex(fingerprint))
        self.slots = asyncio.Semaphore(24)  # phones and Macs keep one open to follow a coding session

    async def forward(self, request, method, path):
        key = request.headers.get("Authorization", "")
        # Websites never need this door, only the apps do.
        if not KEY.fullmatch(key) or "Origin" in request.headers:
            return self.error(401, "unauthorized")
        query = {k: v for k, v in request.query.items() if k in QUERY.get(path, {}) and QUERY[path][k].fullmatch(v)}
        if self.slots.locked():
            return self.error(503, "Too many questions at once. Try again in a moment.")
        async with self.slots:
            try:
                body = None
                if method == "POST":
                    most = ROUTES[method, path]
                    if (request.content_length or 0) > most:
                        return self.error(413, "This is too large to send.")
                    if not await self._knows(key):  # before taking in anything
                        return self.error(401, "unauthorized")
                    body = bytearray()
                    async with asyncio.timeout(300):
                        async for chunk in request.content.iter_any():
                            body += chunk
                            if len(body) > most:
                                return self.error(413, "This is too large to send.")
                return await self._pass_on(request, method, path, query, key, body)
            except (aiohttp.ClientError, TimeoutError) as error:
                LOG.info("The PC did not answer: %s", type(error).__name__)
                return self.error(502, "Your PC isn’t answering. Check that it’s on.")

    async def _knows(self, key):
        async with self.session.get(self.address + "/api/key", headers={"Authorization": key}, ssl=self.pin,
                                    timeout=aiohttp.ClientTimeout(total=10, connect=6), allow_redirects=False) as answer:
            return answer.status == 200

    async def _pass_on(self, request, method, path, query, key, body):
        headers = {"Authorization": key, "Content-Type": "application/json"}
        if path in ("attach", "transcribe"):
            headers["Content-Type"] = "application/octet-stream" if path == "attach" else "audio/wav"
            if LANGUAGE.fullmatch(request.headers.get("X-Language", "")):
                headers["X-Language"] = request.headers["X-Language"]
        timeout = aiohttp.ClientTimeout(total=3600, connect=6, sock_read=330)
        async with self.session.request(method, f"{self.address}/api/{path}", params=query, data=None if body is None else bytes(body), headers=headers,
                                        ssl=self.pin, timeout=timeout, allow_redirects=False) as upstream:
            kind = "application/x-ndjson" if upstream.status == 200 and path in STREAMS else "application/json"
            response = web.StreamResponse(status=upstream.status, headers={**HEADERS, "Content-Type": kind})
            await response.prepare(request)
            try:
                # Leaving this block closes the connection to the PC, which stops the answer.
                async for chunk in upstream.content.iter_any():
                    await response.write(chunk)
                await response.write_eof()
            except (ConnectionError, aiohttp.ClientError, TimeoutError):
                pass  # the phone went away or the PC stopped; the app notices the missing end
            return response

    @staticmethod
    def error(status, text):
        return web.json_response({"error": text}, status=status, headers=HEADERS)


class PassOn(HomeAssistantView):
    requires_auth = False  # the PC checks the device key

    def __init__(self, door, path):
        self.door, self.path = door, path
        self.url = "/api/regianini_ai/api/" + path
        self.name = "api:regianini_ai:" + path.replace("/", ":")
        # Home Assistant only answers the methods a view has.
        if ("GET", path) in ROUTES:
            self.get = self._get
        if ("POST", path) in ROUTES:
            self.post = self._post

    async def _get(self, request):
        return await self.door.forward(request, "GET", self.path)

    async def _post(self, request):
        return await self.door.forward(request, "POST", self.path)
