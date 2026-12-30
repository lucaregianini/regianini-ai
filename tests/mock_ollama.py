"""Fake Ollama for checking the interfaces without using the GPU.

Run:  python3 tests/mock_ollama.py            (port 11555)
Then: OLLAMA_HOST=127.0.0.1:11555 AI_WEB_PORT=8790 python3 server.py
Say "error", "drop", "long" or "slow" in a message to get that case. "look up" searches the web first.
In a coding session, "SCRIPT" followed by JSON lines like ["run_command", {"command": "ls"}] makes it use those tools in turn.
"Fix add" does that by itself for a calc.py whose add() subtracts.
"""
import json
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAUSE = float(os.environ.get("PAUSE", 0.012))  # between words; the tests make it shorter
DEMO = """Here's a small **weekend plan** with a script to go with it.

## Before you go

1. Check the weather for *Saturday*
   - Bring a jacket if it's below 12 °C
   - Pack water
2. Charge your phone
3. Run `packlist.py` to print the list

```python
# Print what to pack
def pack(days, cold=False):
    items = ["water", "charger"] + ["shirt"] * days
    return items + (["jacket"] if cold else [])

print(pack(2, cold=True))
```

| Stop | Distance | Time |
|:-----|---------:|-----:|
| Lake | 12 km | 20 min |
| Old town | 34 km | 45 min |

> Leave before 9:00 to miss the traffic.

- [x] Book the room
- [ ] Buy snacks

More ideas at https://example.com/trips.
"""


class Handler(BaseHTTPRequestHandler):
    def reply(self, code, obj):
        self.send_response(code)
        self.end_headers()
        self.wfile.write(json.dumps(obj).encode())

    def do_GET(self):
        if self.path == "/api/ps":
            return self.reply(200, {"models": [{"name": "qwen3.8-general:latest"}]})
        self.reply(200, {"models": [
            {"name": "qwen3.8-200k:latest", "size": 14e9, "details": {"parameter_size": "27B"}},
            {"name": "qwen3.8-long:latest", "size": 14e9, "details": {"parameter_size": "27B"}},
            {"name": "qwen3.8-general:latest", "size": 14e9, "details": {"parameter_size": "27B"}},
            {"name": "qwen3.8-local:latest", "size": 14e9, "details": {"parameter_size": "27B"}},
            {"name": "hf.co/unsloth/Qwen3.8-27B-GGUF:UD-Q3_K_XL", "size": 13.4e9, "details": {"parameter_size": "27B"}}]})

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        Handler.last = req
        if self.path == "/api/generate":
            return self.reply(200, {"done": True})
        if "You name chats" in req["messages"][0]["content"]:
            return self.reply(200, {"message": {"content": json.dumps({"title": "\u201cWeekend Plan.\u201d"})}, "done": True})
        if "Before you answer their last message, it is looked up" in req["messages"][-1]["content"]:
            Handler.looked = req
            return self.reply(200, {"message": {"content": json.dumps({"query": "rewise company" if "look up" in req["messages"][-2]["content"] else ""})}, "done": True})
        if "You guard the user's computer" in req["messages"][0]["content"]:
            command = req["messages"][1]["content"].partition("The command:")[2]
            return self.reply(200, {"message": {"content": "?" if "garbled" in command else json.dumps({"safe": "unsure" not in command})}, "done": True})
        if "short notes about one person" in req["messages"][0]["content"]:
            wrote = req["messages"][1]["content"].partition("What the person wrote:")[2]
            notes = {"add": ["Has a dog called Bidu."] if "Bidu" in wrote else [], "outdated": [1] if "forget the first" in wrote else []}
            return self.reply(200, {"message": {"content": json.dumps(notes)}, "done": True})
        text = req["messages"][-1]["content"].lower()
        users = [i for i, m in enumerate(req["messages"]) if m["role"] == "user"]
        ask, since = req["messages"][users[-1]]["content"], req["messages"][users[-1] + 1:]
        used = sum(m["role"] == "tool" for m in since)
        steps = [json.loads(x) for x in ask.partition("SCRIPT")[2].splitlines() if x.strip()]
        if "Fix add" in ask:  # the same without typing JSON, for trying it by hand
            steps = [["read_file", {"path": "calc.py"}], ["edit_file", {"path": "calc.py", "old_text": "a - b", "new_text": "a + b"}], ["run_command", {"command": "python3 test.py"}]]
        if "look up" in ask:
            steps = [["web_search", {"query": "rewise company"}]]
        if "never stop" in "".join(x["content"] for x in req["messages"]):  # searches as long as it may, and says nothing by itself
            if req.get("tools"):
                call = {"function": {"name": "web_search", "arguments": {"query": "more"}}}
                return self.reply(200, {"message": {"role": "assistant", "content": "", "tool_calls": [call]}, "done": True})
            return self.reply(200, {"message": {"role": "assistant", "content": "Enough." if "Don't search any more" in req["messages"][-1]["content"] else ""}, "done": True})
        if req.get("tools") and used < len(steps):
            call = {"function": {"name": steps[used][0], "arguments": steps[used][1]}}
            self.send_response(200)
            self.end_headers()
            for part in ({"message": {"role": "assistant", "content": "", "tool_calls": [call]}, "done": False}, {"message": {"role": "assistant", "content": ""}, "done": True}):
                self.wfile.write(json.dumps(part).encode() + b"\n")
            return
        if steps and "look up" not in ask:
            return self.reply(200, {"message": {"role": "assistant", "content": "All done."}, "done": True})
        if "error" in text:
            return self.reply(500, {"error": "model runner ran out of memory"})
        self.send_response(200)
        self.end_headers()

        def emit(**message):
            self.wfile.write(json.dumps({"message": {"role": "assistant", "content": "", **message}, "done": False}).encode() + b"\n")
            self.wfile.flush()
            time.sleep(PAUSE)
        try:
            time.sleep(8 if "slow" in text else 50 * PAUSE)
            if req.get("think") is not False:
                for word in ("The user wants a plan. I should keep it short and useful. " * 5).split(" "):
                    emit(thinking=word + " ")
            answer = DEMO * (6 if "long" in text else 1)
            for i in range(0, len(answer), 4):
                if "drop" in text and i > 200:
                    return
                emit(content=answer[i:i + 4])
            self.wfile.write(b'{"message":{"role":"assistant","content":""},"done":true}\n')
        except OSError:
            print("client left, stopped generating", flush=True)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 11555), Handler).serve_forever()
