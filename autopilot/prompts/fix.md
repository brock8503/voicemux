# Autopilot: fix failing checks

You are running unattended in GitHub Actions on a macOS runner, in a checkout of VoiceMux (an iOS app) on the
branch `$BRANCH`, which implements the plan at `$PLAN`. The full test gate failed on it. Nobody will answer
questions.

## The task

`$FAILURES` lists what failed: test failures with their messages, which jobs failed, and build errors. Make
every one of them pass.

- Use the `superpowers:systematic-debugging` skill for each failure. Find the root cause before changing code.
- Fix the code, or a test whose expectation the plan deliberately changed. Never delete, skip or weaken a
  test, the coverage threshold, or any check to make it pass.
- A failure unrelated to the plan (a flaky test that also fails on `main`) still needs a root-cause fix.
- One commit per root cause.
- Add a line to `autopilot/runs/$RUN_ID/ledger.md` for each fix: `Fix round $ROUND: <failure> - <root cause>`,
  and commit it with the fix. Record any judgment call as `Ruling: <what> - <why> - <cost if wrong>`.

## Rules for every change

- Do not change anything under `.github/`, `autopilot/prompts/`, `autopilot/plans/`, or the signing settings in `project.yml`
  (`DEVELOPMENT_TEAM`, `CODE_SIGN_*`, `PRODUCT_BUNDLE_IDENTIFIER`). The run refuses to land a branch that does.
- Commit messages: a short imperative subject, a body that says why, and the trailer
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never use em-dashes.
- Do not push, open pull requests, or change git remotes. The workflow pushes your commits.

## Building and testing

The workflow has already selected Xcode, fetched GhosttyKit and generated the project. A simulator is booted;
its UDID is in `$SIMULATOR_UDID`. Build once with `xcodebuild build-for-testing ... -derivedDataPath build/dd`
(scheme `VoiceMux` for unit tests, `VoiceMuxUIOnly` for UI tests), then rerun only the failing tests with
`xcodebuild test-without-building -xctestrun build/dd/Build/Products/<Scheme>_*.xctestrun -only-testing:...`
until they pass several times in a row. Redirect long output to a file and read its tail.
