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

## 6. Shipping and automation (GitHub only)

Nothing below is needed on the Mac. Signing happens in GitHub Actions with an App Store Connect API key,
so no certificates or keys belong on a development machine.

Repository **variables** (Settings → Secrets and variables → Actions → Variables):

| Name | Value |
|------|-------|
| `ASC_KEY_ID` | App Store Connect API key ID |
| `ASC_ISSUER_ID` | App Store Connect issuer ID |
| `DEVELOPMENT_TEAM` | Apple team ID |
| `BUNDLE_ID` | `io.github.brock8503.voicemux` |

Repository **secrets**:

| Name | What it is |
|------|------------|
| `ASC_KEY_P8` | The contents of the `.p8` API key (App Store Connect → Users and Access → Integrations, role App Manager) |
| `CLAUDE_CODE_OAUTH_TOKEN` | From `claude setup-token`, for [autopilot](../autopilot/README.md) |
| `APPETIZE`, `APPETIZE_BUILD_ID` | Only for the Appetize trial workflow |

Workflows (`.github/workflows/`):

- `ci.yml`: checks on every push.
- `testflight.yml`: archive and upload to TestFlight. Run it from the Actions tab or with
  `gh workflow run testflight.yml`. Each run's build number is `100 + run number`.
- `autopilot.yml`: plan to TestFlight with no pull request, owner only. See
  [autopilot/README.md](../autopilot/README.md).
- `pages.yml`: publishes [site/](../site) to https://brock8503.github.io/voicemux/ when it changes.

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
