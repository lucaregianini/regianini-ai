![Regianini AI on the web and iPhone](docs/images/hero.png)

# Regianini AI

**A private AI assistant for my family.** It works like the AI chat apps you know, but it runs on a PC in our home instead of a company's servers. We use it from iPhone, Mac, Windows or a browser.

- **Chat** about anything, with photos, PDFs and voice
- **Work on code**: it suggests a change, and nothing happens until you approve it
- **Synced**: each person's chats follow them across their own devices
- **Works away from home** too, and sends a notification when a long answer is ready

![An answer being written in the web app](docs/images/demo.gif)

## iPhone

<table>
<tr>
<td align="center"><img src="docs/images/iphone-home.png" width="240" alt="iPhone home screen"><br><br><b>Home</b><br>Start a chat in one tap</td>
<td align="center"><img src="docs/images/iphone-chat.png" width="240" alt="iPhone chat"><br><br><b>Chat</b><br>Answers with code and tables</td>
<td align="center"><img src="docs/images/iphone-work.png" width="240" alt="iPhone coding session"><br><br><b>Work</b><br>Approve each code change</td>
</tr>
</table>

## Mac

![Mac app](docs/images/mac.png)

## Windows

![Windows app](docs/images/windows.png)

<sub>From an earlier build.</sub>

## Web

| Home | Coding session |
|---|---|
| ![Web home screen](docs/images/web-home.png) | ![Web coding session](docs/images/web-work.png) |

<sub>All chats and projects shown are samples. No real conversations appear here.</sub>

## How it works

```mermaid
flowchart LR
  A[iPhone · Mac · Windows · Web] --> S[Server on the home PC]
  S --> Q[AI model<br>Qwen in Ollama]
  S --> W[Speech<br>Whisper]
  S --> H[(Chats and memory<br>Home Assistant)]
```

| Part | Built with |
|---|---|
| iPhone and Mac | SwiftUI, one shared codebase |
| Windows | C# and WebView2 |
| Web | Plain JavaScript, no framework |
| Server | Python, no third-party packages |

Every device gets its own key through a one-time pairing code, and connections from the apps are encrypted. The [architecture page](docs/ARCHITECTURE.md) explains more.

## Try it

You don't need a graphics card. The tests include a stand-in for the AI model.

```bash
python3 tests/mock_ollama.py &
OLLAMA_HOST=127.0.0.1:11555 AI_WEB_PORT=8790 AI_WEB_DATA=/tmp/regianini python3 server.py
```

Then open `http://localhost:8790`.

<details>
<summary>Build the Apple apps and run the tests</summary>

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), put your own team ID in `apple/project.yml`, then run `apple/build.sh mac` or `apple/build.sh ios`.

```bash
node --test tests/*.test.js
python3 tests/server_test.py
python3 tests/coding_test.py
python3 -m unittest tests/accounts_test.py
apple/build.sh test
```

</details>

## Known limits

- The PC has to be on.
- Approved commands run in a sandbox on a Mac, but not on Windows.
- Browsers on the home network use plain HTTP, so they don't get synced chats.

## How I built this

I decided what it should do, how it should look and what must stay private, then tested it on my own devices. I used AI coding assistants to write much of the code.

[MIT licence](LICENSE)
