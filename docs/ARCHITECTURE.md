# Architecture

One Windows PC with a graphics card runs the language model. A small Python server sits in front of it, and every app talks to that server.

```mermaid
flowchart LR
  subgraph Clients
    W[Web page]
    WA[Windows app]
    M[Mac app]
    P[iPhone app]
  end
  subgraph PC[Windows PC]
    S[server.py]
    O[Ollama + Qwen]
    T[Whisper]
    C[coding.py]
  end
  subgraph HA[Home Assistant]
    R[Relay for use away from home]
    DB[(People, chats, memory)]
    N[Push sender]
  end
  W --> S
  WA --> S
  M -- TLS, pinned --> S
  P -- TLS, pinned --> S
  P -. away from home .-> R --> S
  S --> O
  S --> T
  S --> C
  S <--> DB
  S --> N --> P
```

| File | Job |
|---|---|
| `server.py` | HTTP server, devices, pairing, streaming |
| `ai.py` | Prompts, titles, web search, safety judgement |
| `coding.py` | Work sessions: tools, diffs, permissions, undo |
| `answers.py` | Keeps an answer going when the app is closed |
| `people.py` | People, synced chats and memory |
| `attachments.py` | Reads photos, PDFs and text files |
| `homeassistant/` | Relay, encrypted store and push notifications |
| `web/` | Web app in plain JavaScript, no framework and no build step |
| `apple/` | SwiftUI apps for iPhone and Mac |
| `windows/` | WebView2 window and the install scripts |

The server uses only Python's standard library.

## API contract

- `GET /api/health`: is the server up
- `GET /api/models`, `GET /api/stats`: models and how busy the PC is
- `POST /api/chat`: a streamed answer. Optional `think`, `search` and attachments
- `POST /api/chat/follow | stop | leave`: rejoin, stop or leave an answer that is still being written
- `POST /api/attach`, `/api/title`, `/api/warm`, `/api/transcribe`: read a file, name a chat, load the model early, turn speech into text
- `POST /api/pair`: swap a one-time code for a device key
- `GET /api/code`, `GET /api/code/session`, `POST /api/code/new | say | answer | stop | mode | undo | delete | computer`: Work sessions
- `GET/POST /api/me`, `GET /api/chats`, `POST /api/chats/save | delete`, `GET /api/files`: a person's own data
- At the PC only: `/api/devices…`, `/api/people…`

## People

Each device belongs to one person, chosen at the PC when the device is added. Chats and memory follow the person to all their devices. They are kept on the home's own Home Assistant machine, behind its own TLS port, which answers only the PC. Each person can see, delete or turn off what the assistant remembers.

## Work sessions

The model and the session live on the PC. The files stay where they are: on the PC, or on a Mac whose app does the work and sends back the result.

| Mode | File changes | Commands |
|---|---|---|
| Ask First | Shown as a diff, wait for a yes | Wait for a yes |
| Auto | Go through, with undo | Risky ones ask, known safe ones run, the model judges the rest. Any doubt asks |
| Full Access | Go through | Run |

- In every mode the file tools can't leave the project folder, open files that hold keys, or change `.git`.
- On a Mac, commands run in a sandbox that reaches only the project folder.
- On Windows, an allowed command has the account's full rights. There is no sandbox there yet.
- In Auto on the PC, every command asks once a session has used the web, in case a page tries to give the model instructions.

## Security

- **Each device has its own key.** The PC shows an 8-character code that works once, for 10 minutes, with 5 tries. The PC stores only hashes. Apple devices keep their key in the Keychain. Removing a device cuts it off at once.
- **At the PC itself no key is needed.** Devices, and who may use Work, are managed only there.
- **The apps use TLS** with the PC's own certificate, checked on every connection.
- **Browsers at home use plain HTTP**, so they never get synced chats or memory.
- **Away from home**, a relay in Home Assistant passes on only listed routes with size limits, and checks the key first.
- **Ollama listens on localhost only.**
- **What leaves the house:** the search words when web search is on, and push notifications that Apple can't read.

## Notifications

The iPhone app makes a secret and shares it with the PC. Notification text is sealed with AES-GCM before it goes to Apple, and a small extension opens it on the phone. If it can't, the phone shows "Your answer is ready."

## Settings outside the code

Addresses, tokens and certificate fingerprints live in a settings file on the PC and in Home Assistant's configuration. None are in this repository.
