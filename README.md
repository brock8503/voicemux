<p align="center">
  <img src="site/icon.svg" alt="VoiceMux icon" width="96" height="96" />
</p>

# VoiceMux

**Talk to your terminal.**

VoiceMux is a native iPhone app for your tmux sessions. It connects over SSH, keeps every pane right where you left it, and adds a voice agent that can check on your coding agents, read what they wrote and type the next step for you, once you say yes.

<p align="center">
  <img src="docs/images/voice.png" alt="The voice agent reporting back after reading a pane" width="300" />
</p>

## Why VoiceMux

Coding agents like Claude Code and Codex run for minutes at a time in tmux. You shouldn't have to be at your desk to see where they are or to tell them what to do next.

- **Ask instead of scrolling.** "How are my agents doing?" The agent reads your panes and answers in a sentence.
- **Approve from anywhere.** Nothing is typed into a pane until you say so.
- **A real terminal when you need one.** Every session, window and pane is there, drawn by Ghostty, with keys and controls built for the iPhone.

## A tour

### Your sessions, at a glance

Your recent sessions and saved servers in one place. Tap a session to pick up where you left off.

<p align="center">
  <img src="docs/images/home.png" alt="Home: recent sessions and saved servers" width="300" />
</p>

### The terminal, made for the iPhone

Swipe between windows, see one pane at a time or zoom out to the pane map, and use toolbar keys for esc, tab, ctrl and arrows. Write a longer prompt in the composer, or dictate it.

<p align="center">
  <img src="docs/images/terminal.png" alt="Claude Code running in a tmux window" width="300" />
</p>

### A voice agent that asks first

Talk to VoiceMux like a teammate who can see your screen. It reads panes, opens sessions and starts windows. Before it runs a command, it outlines the pane it will run in and shows you the command. Nothing runs until you tap Run.

<p align="center">
  <img src="docs/images/approval.png" alt="The agent asking before it runs a command" width="300" />
</p>

## Features

- **Voice agent**: Ask about your sessions, hear a summary, and have it open windows or send the next prompt, with your approval.
- **Sessions**: Attach to the tmux sessions on your servers, or start new ones. Stay connected to several servers at once.
- **Windows and panes**: Swipe to the next window, or pick one from the list. A window with several panes shows one at a time, and the pane map lets you switch, split or zoom out.
- **Composer**: Write a longer prompt before you send it, or dictate it. Dictation runs on your iPhone.
- **Attachments**: Attach photos or files to a message. VoiceMux uploads them to your server and adds their paths, and you can mark up images first.
- **Previews**: Long-press a file path to open it, whether it's code, an image, a PDF or an HTML page. A localhost address opens the dev server on that machine.
- **tmux config**: Set the theme, font, toolbar, composer buttons and shortcuts for a server from its tmux.conf with `@voicemux-*` options. The tmux-voicemux plugin is optional; it checks your options and reloads them on the phone when they change.
- **Shortcuts**: Hold the first toolbar key to run a saved command. Sets for the shell, Claude Code and Codex are included, and you can add your own.
- **Sign-in**: Use a password, a private key, a Secure Enclave key that never leaves your iPhone, or Tailscale SSH. Passwords and keys stay in the iOS Keychain.

## Requirements

- An iPhone with iOS 18 or later
- A server you can reach over SSH, with tmux 3.2 or later (3.1 works without flow control)
- For the voice agent: an ElevenLabs Conversational AI agent (see [docs/setup.md](docs/setup.md#5-voice-agent-optional))

## Install

VoiceMux is coming soon to TestFlight. Until then, build it from source.

## The tmux plugin

[tmux-voicemux-plugin](https://github.com/brock8503/tmux-voicemux-plugin) is the server side of VoiceMux, and it is
optional. Your `tmux.conf` can set VoiceMux's theme, keys, aliases and menus for every phone that connects with or
without it; the plugin checks those options as tmux loads them and tells the app when they change. Its prompt hook
makes the history menu show each command at once, and agents on the server can see which app build is attached and,
with a test build's debug sharing on, read its log and take a screenshot.
VoiceMux's setup can install it for you (with TPM, or by cloning it); its README covers manual setup, every option
and its API.

## Building from source

Setting up a new machine, including the voice agent and release secrets, is covered in [docs/setup.md](docs/setup.md).

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
scripts/fetch_ghosttykit.sh      # prebuilt GhosttyKit framework
xcodegen generate

xcodebuild build \
  -project VoiceMux.xcodeproj \
  -scheme VoiceMux \
  -destination 'generic/platform=iOS Simulator'
```

Run the tests:

```bash
xcodebuild test \
  -project VoiceMux.xcodeproj \
  -scheme VoiceMux \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest'
```

Lint the Swift sources (SwiftLint with its default rules, including limits on cyclomatic complexity and on the length of functions, types and files):

```bash
tools/lint            # fails on new violations; existing ones are listed in .swiftlint-baseline.json
tools/lint --report   # counts per rule and the largest functions, types and files
```

To build GhosttyKit yourself, see [docs/development.md](docs/development.md#build-ghosttykit).

### Let the agent work on a host directly

[tools/voicemux-mcp](tools/voicemux-mcp/README.md) is a small MCP server you can run on a host, so the voice agent can list, read and drive its tmux sessions even when your iPhone isn't attached.

## Acknowledgments

VoiceMux is built on [Ghostty](https://github.com/ghostty-org/ghostty)'s terminal core, [Citadel](https://github.com/orlandos-nl/Citadel) for SSH and [ElevenLabs](https://elevenlabs.io) for the voice agent.

## License

VoiceMux is released under the [MIT License](LICENSE).
