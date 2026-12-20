# Development

VoiceMux uses XcodeGen. The checked-in project definition is `project.yml`.

## Requirements

- Xcode with iOS 18 SDK support
- XcodeGen on `PATH`
- Zig and the Ghostty source checkout at the relative path configured in
  [project.yml](../project.yml)

## Build GhosttyKit

Build the XCFramework used by Release and performance profiling with:

```bash
scripts/build_release_ghosttykit.sh
```

Set `GHOSTTY_SOURCE_DIR` when the Ghostty checkout is not the configured
sibling directory. The script always builds `ReleaseFast`, and VoiceMux Release
builds independently query the resulting XCFramework and fail on any other
mode. The app also validates the selected iOS slice at launch.

## Generate Project

```bash
xcodegen generate
```

Run this after changing [project.yml](../project.yml).

## Build

```bash
xcodebuild build \
  -project VoiceMux.xcodeproj \
  -scheme VoiceMux \
  -destination 'generic/platform=iOS Simulator'
```

## Test

```bash
xcodebuild test \
  -project VoiceMux.xcodeproj \
  -scheme VoiceMux \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -parallel-testing-worker-count 4
```

The UI tests (`-scheme VoiceMuxUIOnly`) take the same flag. Both schemes run their
tests in parallel on cloned simulators; four clones cut the UI suite from about
40 minutes to about 20 on a 10-core Mac.

`-scheme VoiceMuxAllTests` is for build-for-testing only. One build makes the app
and all three test bundles, and its xctestrun then runs one bundle per
test-without-building, always with `-only-testing`:

```bash
xcodebuild build-for-testing \
  -project VoiceMux.xcodeproj \
  -scheme VoiceMuxAllTests \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/dd
XCTESTRUN=$(ls build/dd/Build/Products/VoiceMuxAllTests_*.xctestrun)
DEST='platform=iOS Simulator,name=iPhone 17,OS=latest'
# Unit tests: no extra environment.
xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "$DEST" \
  -only-testing VoiceMuxTests/VoiceMuxProcessEnvironmentTests
# In-app tests: their host needs VOICEMUX_UI_TESTING=1.
TEST_RUNNER_VOICEMUX_UI_TESTING=1 xcodebuild test-without-building -xctestrun "$XCTESTRUN" \
  -destination "$DEST" -only-testing VoiceMuxAppTests/ToastAppTests
```

Don't `xcodebuild test` this scheme or run it with Cmd-U, and don't mix bundles
in one run. The scheme leaves `VOICEMUX_UI_TESTING` unset so the unit tests' host
starts normally, and `TEST_RUNNER_VOICEMUX_UI_TESTING=1` reaches every hosted
bundle in the run, so it belongs only on in-app runs.

## Testing on a bad network

`scripts/voicemux_netem.sh` slows and drops TCP traffic to one port on this Mac
using dummynet and a private pf anchor (`voicemux_netem`). It uses `sudo`.

```bash
scripts/voicemux_netem.sh on --port 22 --delay-ms 200 --loss 5 --bw 256
scripts/voicemux_netem.sh status
scripts/voicemux_netem.sh off
```

`--port` is required; `--delay-ms`, `--loss` (percent), and `--bw` (kbit/s) are
optional. Rules go into the nested anchor `com.apple/voicemux_netem`, which the
stock `/etc/pf.conf` already evaluates, so the main pf ruleset is never reloaded;
`on` refuses to run if those `com.apple/*` anchors are missing. `on` takes a
`pfctl -E` reference token (saved to `$TMPDIR/voicemux_netem.token`) and refuses
to run twice; `off` flushes the anchor and pipes and releases the token.

Check it against the test sshd (the `SSHPublicKeyLiveTestServer` port, or local
sshd): with `on --port <port> --delay-ms 200`, `time ssh -p <port> localhost true`
should take at least 0.4 s, and return to normal after `off`.

For a phone pass, use Network Link Conditioner (Developer settings on the
device) with the "Very Bad Network" and "3G" profiles, and "100% Loss" to force
drops. Turn it off afterwards.

## Profiling scroll

Scrolling a pane emits signposts to the Points of Interest track, so a trace of the app
(Time Profiler, or Animation Hitches with the os_signpost instrument added) shows where
each frame spends its time:

- `io.github.brock8503.voicemux`: `Viewport scroll`, an interval over a drag and its
  deceleration, and a `Viewport offset` event for each offset the scroll view reports.
- `com.mitchellh.ghostty` (from GhosttyKit): `Scroll to position` on the main thread,
  `Update frame` and `Draw frame` on the pane's render thread, `GPU` until the command
  buffer completes, and `Main queue` until the main thread sets the layer's contents,
  marked by a `Set contents` event (or `Discard frame` for a frame of the wrong size).

Record on a device. The simulator's frame timing doesn't match one, and a Mac-wide
trace doesn't see signposts from simulator processes; `xcrun simctl spawn <device> log
stream --signpost` does, for checking they fire.

## Local Files

Keep developer-only notes, live validation configuration, and machine-specific
working files in `.local/`. The directory is ignored by Git.

Do not commit local credentials, live SSH host details, machine-specific result
bundles, or generated build products.

## Debug Seeding

Debug builds can seed one saved connection from launch environment variables.

```bash
VOICEMUX_DEBUG_SEED_CONNECTION=1
VOICEMUX_DEBUG_SERVER_NAME="Example Server"
VOICEMUX_DEBUG_SERVER_HOST="server.example.com"
VOICEMUX_DEBUG_SERVER_PORT=22
VOICEMUX_DEBUG_SERVER_USERNAME="demo"
VOICEMUX_DEBUG_SERVER_PASSWORD="<password>"
VOICEMUX_DEBUG_TMUX_SESSION="base"
```

To seed a private key, set `VOICEMUX_DEBUG_CREDENTIALS_FILE` to a JSON file with
`privateKeyPEM` and an optional `privateKeyPassphrase` (or `password`); the
credential then comes only from that file. A key is never read from the launch
environment, which XCTest records in result bundles.

Live validation should stay opt-in and local. Keep any real host, username,
password, or test-control files out of the tracked repository.

When running generated live UI tests, use the tracked host-side wrapper so the
app runs with ephemeral debug storage, the test records the exact disposable
`voicemux-latency-*` tmux sessions it creates, and the wrapper removes only those
allowlisted sessions after the run:

```bash
scripts/voicemux_live_ui_test_with_cleanup.sh \
  --config .local/live-ssh.json \
  --only-testing VoiceMuxUITests/VoiceMuxAppUITests/testLiveSSHTmuxActionCycleWhenConfigured
```

`--config` defaults to `/tmp/voicemux-live-ssh.json`; `--help` lists every option
and the config's fields. `--known-hosts <file>` trusts the host's key from that
file instead of `~/.ssh/known_hosts`, for a throwaway test sshd. On an Intel Mac,
whose simulators the scheme doesn't offer as destinations, add
`--simulator-arch x86_64 --derived-data-path <path>` and a simulator id in
`--destination`: the tests are built for the generic simulator and run from
their xctestrun.
