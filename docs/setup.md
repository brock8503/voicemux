# Setting up a new machine

Everything needed to build, test, run and ship VoiceMux from a fresh Mac. Secrets are never stored in
this repository; where one is needed, this page says where it lives.

## 1. Tools

- macOS with **Xcode 26.4** or later (CI uses `Xcode_26.4.1`). Open Xcode once to accept the license and
  install the iOS simulator runtime.
- The Metal toolchain, which Xcode 26 downloads separately:

  ```bash
  xcodebuild -downloadComponent MetalToolchain
  ```

- [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.46.0 or later (`brew install xcodegen`).
- [GitHub CLI](https://cli.github.com) (`brew install gh`, then `gh auth login`), for releases and
  workflows.
- Only to build GhosttyKit yourself: [Zig](https://ziglang.org) **0.16.0** or later.

## 2. Clone

```bash
mkdir -p ~/Development && cd ~/Development
git clone git@github.com:brock8503/voicemux.git remux
```

The checkout can live anywhere, but GhosttyKit is placed in a **sibling** directory of it (next step), so
keep the parent directory writable.

## 3. GhosttyKit

The terminal engine is a prebuilt XCFramework from
[brock8503/remux-ghostty](https://github.com/brock8503/remux-ghostty) releases. The pinned release and its
checksum are in [scripts/fetch_ghosttykit.sh](../scripts/fetch_ghosttykit.sh).

```bash
cd remux
scripts/fetch_ghosttykit.sh
scripts/fetch_ghosttykit.sh --verify
```

It installs to `../ghostty-remux-upstream-rebuild/macos/GhosttyKit.xcframework`, which is where
[project.yml](../project.yml) looks for it. Run it again whenever the pinned release changes (`git pull`
then fetch).

To build it from source instead, clone remux-ghostty as that sibling directory and run
[scripts/build_release_ghosttykit.sh](../scripts/build_release_ghosttykit.sh) (set `GHOSTTY_SOURCE_DIR` if
the checkout is elsewhere). Publishing a new build is a GitHub release on remux-ghostty plus a new pin in
`fetch_ghosttykit.sh`.

## 4. Build and run

```bash
xcodegen generate
open VoiceMux.xcodeproj
```

Run `xcodegen generate` again after any change to `project.yml`, and after pulling one. The
`.xcodeproj` is generated; don't edit it by hand.

- **Simulator:** pick the `VoiceMux` scheme and an iPhone simulator, then Run. No signing needed.
- **Your own iPhone:** in the VoiceMux target's Signing & Capabilities, choose your team. If the bundle ID
  `io.github.brock8503.voicemux` is taken on your team, change it locally (don't commit that). The phone
  needs Developer Mode on.

Command-line builds and tests are in [development.md](development.md). Run tests in parallel:
`-parallel-testing-worker-count 4` for unit tests and 3 for the `VoiceMuxUIOnly` scheme.

## 5. Voice agent (optional)

The app works as a plain SSH and tmux client without this.

1. **ElevenLabs agent.** Create a Conversational AI agent in ElevenLabs. Sync the app's client tools to
   it with [scripts/sync_agent_tools.py](../scripts/sync_agent_tools.py); it reads the API key from
   `ELEVENLABS_API_KEY` only. Dry run first, then `--apply`:

   ```bash
   ELEVENLABS_API_KEY=... python3 -I scripts/sync_agent_tools.py <agent_id>
   ELEVENLABS_API_KEY=... python3 -I scripts/sync_agent_tools.py <agent_id> --apply
   ```

   The agent's prompt uses dynamic variables named `remux_*`, which the app fills in. They keep that name
   because renaming them needs a matching change in the ElevenLabs dashboard.
2. **In the app:** Settings → Agent: enter the **Agent ID**, and a token endpoint if the agent is private.
3. **Host tools (optional):** to let the agent work on a host's tmux directly, run
   [tools/voicemux-mcp](../tools/voicemux-mcp/README.md) on that host. Its README covers install, the
   token, launchd or systemd, Tailscale Funnel and registering it with the agent.

The opt-in live agent tests use a separate test agent; see
[tools/voicemux-agent/test-agent-prompt.md](../tools/voicemux-agent/test-agent-prompt.md).

## 6. Shipping and automation

GitHub Actions runs one workflow for code, `ci.yml`: on a pull request (or by hand from the Actions tab) it
builds the app with its tests and runs the unit tests. `pages.yml` publishes [site/](../site) to
https://brock8503.github.io/voicemux/ when it changes.

Everything else (UI and live tests, the Release check, TestFlight uploads and their `testflight/<build>` tags)
runs on the maintainer's own Macs, which sign through an App Store Connect API key kept in their keychain. Nothing
here is needed to build and run VoiceMux yourself. Build numbers are minutes since 2026-01-01 UTC, so each upload's
number is higher than the last.

The App Store Connect app record, TestFlight groups and the privacy policy URL
(https://brock8503.github.io/voicemux/privacy.html) are set up already and live in App Store Connect,
not here.

## 7. Machine-local files

These are git-ignored and never copied between machines. Recreate them as needed:

- `.local/`: live test configs, such as `.local/live-ssh.json` for
  `scripts/voicemux_live_ui_test_with_cleanup.sh` (`--help` lists the fields).
- `.specs/` and `.plans/`: design docs and plans in progress. These are ignored by your global gitignore
  (from dotfiles), not this repo's, so set that up too or they show as untracked.
- `.worktrees/`: git worktrees.
