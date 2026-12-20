# Lumichat

A minimal, native macOS AI chat with your own API key. Chat with models from
**OpenRouter**, **DeepSeek** and **OpenCode Go**, stream responses, attach files and screenshots,
let the model work with files and MCP tools — with you in control of every step.

- **SwiftUI, macOS 14+, Apple Silicon** — no heavy third-party dependencies
- **Your API keys live only in the Keychain** — never in files or settings
- **Conversations stay on your Mac** (`~/Library/Application Support/Lumichat/conversations.json`)
- **[Download the latest release](https://github.com/folpy/lumichat/releases)** — or build it yourself below

## Features

- **Streaming chat** with local history, sidebar search and grouping by day, and export to Markdown
- **Parallel threads** — several conversations can run at once, and switching threads never stops a run.
  The sidebar shows each thread's state: *working*, *waiting for you*, or *done*
- **Attachments** — images and text files via the `+` button, drag & drop, or paste (Cmd+V works with
  screenshots from Cmd+Shift+4 / CleanShot). Large images are downscaled before sending
- **Built-in file tools** (`write_file`, `read_file`, `list_directory`) — e.g. to prepare a brief for a
  coding agent as `ZADANI.md`. Every call is approved by you first, with a preview of path and content;
  writes are limited to your home directory and `/tmp`
- **Built-in web tools** (`fetch_url`, `inspect_url`) — the agent can open a running web app/page
  (including `http://localhost:…`) and actually check it: fetched content/API responses, or a page rendered
  in the built-in browser with a screenshot, visible text, links and horizontal-overflow info, at a chosen
  window size (e.g. a phone viewport). No external Chrome MCP needed — it still works if that server is down
- **Approval modes** in the composer: **Ask** (before every tool), **Allow files** (file tools run
  without asking, MCP tools still ask), or **Allow everything**. MCP tools can also be always-allowed per tool
- **The model can ask you questions mid-task** (`ask_question`) — a card appears in the chat with clickable
  options or a free-text answer field, and the run waits for your reply
- **MCP tools** — add Model Context Protocol servers in Settings and approve each call in chat
- **Tidy tool activity** — tool calls show as compact one-line steps by default; full output can be
  expanded per message or enabled globally in Settings
- **Auto-growing composer**, reasoning display for reasoning models, and automatic updates via Sparkle
- **Custom agent rules** — keep a list of standing instructions in Settings (e.g. “write concisely and
  non-technically”), toggle each on/off or edit anytime; enabled rules are sent with every conversation

## Quick start

1. Download Lumichat from [Releases](https://github.com/folpy/lumichat/releases), unzip it and move
   `Lumichat.app` to **Applications**. On first launch macOS may ask you to allow the app once
   (the app is not notarized yet): open **System Settings → Privacy & Security** and click **Open Anyway**.
2. Open **Settings** (`Cmd+,`), pick a provider (OpenRouter / DeepSeek / OpenCode Go), paste your API key and save it.
3. Write a message and press `Enter` (`Shift+Enter` = new line). New conversation: `Cmd+N`.

The app keeps running after you close its window (the Dock icon stays active); when a generation
finishes in the background, macOS sends a notification. Quit with `Cmd+Q`.

## Build from source

You only need the Xcode Command Line Tools — the app builds with `swiftc` directly, no Xcode required:

```sh
./build.sh
open build/Lumichat.app
```

The first build downloads the Sparkle framework (checksum-verified) into `build/`.
With Xcode you can also open the project through `Package.swift`.

## Tests

```sh
./run_tests.sh
```

Cover SSE parsing, stream assembly, API request building, the tool-calling loop, Markdown blocks,
MCP configuration, JSON storage, and live MCP servers over stdio and HTTP (Streamable HTTP).

## Updates

Lumichat updates itself via [Sparkle](https://sparkle-project.org) using EdDSA-signed archives
(no Developer ID / notarization required). To cut a release:

```sh
./publish-release.sh        # next patch version, everything below in one go
./publish-release.sh 0.4.0  # explicit version
```

`publish-release.sh` runs `release.sh 0.4.0` (bumps the build number, builds the app, creates a
signed zip and a signed `appcast.xml` in `build/releases/`), creates a GitHub release tagged
`v0.4.0` with the zip, then commits `appcast.xml` to the repository root and pushes — installed
copies pick it up automatically. The manual two-step equivalent is `release.sh` plus uploading the
zip and committing the appcast yourself.

## Architecture

| Path | What it is |
| --- | --- |
| `Sources/LumichatCore/` | Logic without GUI: providers & SSE streaming, `ChatEngine` tool loop, MCP client, storage, Keychain, Markdown parser |
| `Sources/Lumichat/` | Thin SwiftUI layer: app, view model, chat/settings/MCP screens |
| `Tests/` | Shared tests (local runner via `swiftc` + XCTest bridge for SwiftPM) |

Data flow: `View → ChatViewModel → ChatEngine → Provider (SSE) / MCPToolRegistry`.
Replies stream in and render in batches (50 ms); conversations are saved atomically after every message and tool call.

## Privacy & safety notes

- API keys are stored **only in the macOS Keychain**
- MCP servers run locally with your user permissions — only connect servers you trust
- File writes are restricted to your home directory and `/tmp`, and every tool call can require your approval

## Czech documentation

See [README.cs.md](README.cs.md) (Čeština).

---

Made with SwiftUI for macOS. Not affiliated with OpenRouter, DeepSeek, or Apple.
