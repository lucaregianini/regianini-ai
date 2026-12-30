<div align="center">

<img src="web/icon.svg" width="96" alt="">

# Regianini AI

**A private AI assistant for my family. It runs on our own PC, with apps for iPhone, Mac, Windows and the web.**

![Swift](https://img.shields.io/badge/SwiftUI-iPhone_%26_Mac-F05138?logo=swift&logoColor=white)
![Python](https://img.shields.io/badge/Python-standard_library_only-3776AB?logo=python&logoColor=white)
![JavaScript](https://img.shields.io/badge/JavaScript-no_framework-F7DF1E?logo=javascript&logoColor=black)
![C#](https://img.shields.io/badge/C%23-Windows_app-512BD4)

<img src="docs/images/demo.gif" width="800" alt="An answer being written in the web app">

</div>

Most AI assistants send everything you type to someone else's servers. This one doesn't. The language model runs on a PC at home, and the family uses it from any device, at home or away.

## What it does

- **Chat** with streamed answers, code, tables, photos, PDFs and voice
- **Work** on real code: it reads a project, proposes changes as diffs and waits for approval
- **Follows each person**: chats and memory sync across their own devices
- **Keeps going**: close the app and the answer still finishes, then a notification arrives
- **English and Portuguese**

## On every platform

### Web

| Home | Work: a change waiting for approval |
|---|---|
| ![Web home screen](docs/images/web-home.png) | ![Web coding session](docs/images/web-work.png) |

### iPhone

![iPhone home, chat and coding session](docs/images/iphone.png)

### Mac

![Mac app](docs/images/mac.png)

### Windows

![Windows app](docs/images/windows.png)

<sub>This Windows picture is from an earlier build. The app shows the same interface as the web version, in its own window.</sub>

<sub>The other pictures come from a demo server with sample chats and scripted answers. No real conversations are shown.</sub>

## How it works

```mermaid
flowchart LR
  A[iPhone · Mac · Windows · Web] --> S[Python server]
  S --> Q[Qwen in Ollama]
  S --> W[Whisper speech]
  S --> H[(Home Assistant<br>chats and memory)]
```

- **Server:** Python with no third-party packages
- **Apple apps:** one SwiftUI codebase for iPhone and Mac, with Liquid Glass
- **Web app:** plain JavaScript, no framework and no build step
- **Security:** one key per device, one-time pairing codes, TLS with a pinned certificate, and notifications that Apple can't read

More detail: [Architecture](docs/ARCHITECTURE.md).

## Try it without a graphics card

The test suite includes a stand-in for the model.

```bash
python3 tests/mock_ollama.py &
OLLAMA_HOST=127.0.0.1:11555 AI_WEB_PORT=8790 AI_WEB_DATA=/tmp/regianini python3 server.py
```

Then open `http://localhost:8790`.

To build the Apple apps, install [XcodeGen](https://github.com/yonaskolb/XcodeGen), put your own team ID in `apple/project.yml`, and run `apple/build.sh mac` or `apple/build.sh ios`.

## Tests

```bash
node --test tests/*.test.js
python3 tests/server_test.py
python3 tests/coding_test.py
python3 -m unittest tests/accounts_test.py
apple/build.sh test
```

They cover pairing, permissions, staying inside the project folder, streaming, sync between devices and Markdown rendering.

## Known limits

- One PC does all the work, so it has to be on
- On Windows, an approved command isn't sandboxed. On a Mac it is
- Browsers on the home network use plain HTTP, so they don't get synced chats

## How I built this

I decided what it should do, how it should look and what must stay private, and tested it on my own devices. I used AI coding assistants to write much of the code, and checked it with the tests above and on real hardware.

## Licence

[MIT](LICENSE)
