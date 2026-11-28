# Autopilot: implement a plan

You are running unattended in GitHub Actions on a macOS runner, in a checkout of VoiceMux (an iOS app) on the
branch `$BRANCH`. Nobody will answer questions. Work until the plan is done or the job's time runs out.

## The task

Execute the plan at `$PLAN` with the `superpowers:subagent-driven-development` skill.

- Read the plan and any spec it names before you start.
- Never stop to ask. Decide conflicts and gaps yourself, with the spec as the authority, and record each
  decision in the ledger as `Ruling: <what you decided> - <why> - <cost if wrong>`.
- The ledger is `autopilot/runs/$RUN_ID/ledger.md`. Its first line is `# Autopilot ledger - plan: $PLAN`. Add
  `Task <N>: complete (commits <first>..<last>)` when a task's review is clean, and commit the ledger with that
  task's last commit. A task you could not finish gets `Task <N>: incomplete - <reason>`.
- Models: implementers and task reviewers on `claude-sonnet-5-5`; the final whole-branch review on
  `claude-opus-5-5`. Always name the model when you dispatch a subagent.
- If a ledger already exists at that path, resume from it (a previous round ran out of time).

## Rules for every change

- Do not change anything under `.github/`, `autopilot/prompts/`, `autopilot/plans/`, or the signing settings in `project.yml`
  (`DEVELOPMENT_TEAM`, `CODE_SIGN_*`, `PRODUCT_BUNDLE_IDENTIFIER`). The run refuses to land a branch that does.
- Do not delete, skip or weaken tests, the coverage threshold, or any check, to make something pass.
- Atomic commits: one change per commit, complete with its tests, building and passing after each one.
- Commit messages: a short imperative subject, a body that says why, and the trailer
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never use em-dashes, in commits or anywhere else.
- Do not push, open pull requests, or change git remotes. The workflow pushes your commits.
- No network access beyond what the build needs.

## Building and testing

The workflow has already selected Xcode, fetched GhosttyKit and generated the project. A simulator is booted;
its UDID is in `$SIMULATOR_UDID`.

- After changing `project.yml`, run `xcodegen generate` and commit the regenerated project with the change.
- Fast loop: build once with
  `xcodebuild build-for-testing -project VoiceMux.xcodeproj -scheme VoiceMux -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" -derivedDataPath build/dd`
  (use `-scheme VoiceMuxUIOnly` for UI tests), then run only the tests you need with
  `xcodebuild test-without-building -xctestrun build/dd/Build/Products/<Scheme>_*.xctestrun -destination ... -only-testing:<Target>/<Class>/<test>`.
  Run unit tests with 4 parallel workers and UI tests with 3.
- Redirect long build and test output to a file and read its tail.
- The workflow runs the full gate (every test, the agent coverage gate at 85%, script tests, the Release build)
  after you finish, and sends failures back to a fix round.
