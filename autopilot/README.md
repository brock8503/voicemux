# Autopilot

**Retired (2026-12-17).** Its workflows (`autopilot.yml`, `autopilot-agent.yml`, and the `test-shards.yml` gate)
were removed with every GitHub Actions workflow but the pull request check; see
[docs/setup.md](../docs/setup.md#6-shipping-and-automation). What follows describes how it worked.

Autopilot takes a plan committed here, implements it with Claude, tests it, lands it on `main` and uploads a
TestFlight build, with no pull request. Only the repository owner can start it, and only from `main`.

## Running a plan

1. Write the plan (for example with superpowers brainstorming and writing-plans) and commit it to
   `autopilot/plans/<name>.md` on `main`. Each task is a `### Task <N>: <title>` heading.
2. Start the run:

   ```
   gh workflow run autopilot.yml -f plan=autopilot/plans/<name>.md
   ```

   or from the Actions tab: **Autopilot → Run workflow**.

| Input | Default | What it does |
|-------|---------|--------------|
| `plan` | (required) | The plan to run, under `autopilot/plans/`. |
| `max_fix_rounds` | `3` | How many times the agent may fix failing checks, 0 to 3. |
| `ship` | `true` | Upload to TestFlight after landing. |

## What happens

1. **Guard:** stops unless the owner started it from `main` and the plan exists.
2. **Implement** (up to 5.5 hours): Claude works through the plan with subagent-driven development on
   `autopilot/<run id>`, recording its decisions in `autopilot/runs/<run id>/ledger.md`.
3. **Test:** the full CI gate on parallel runners (`test-shards.yml`). Agent UI behaviour is checked there by the fast
   in-process twins in `VoiceMuxTests/AgentJourneys`; the slow XCUITest originals run nightly. On failure, a **fix** round gets the
   failures and the branch is tested again, up to `max_fix_rounds` times.
4. **Land:** checks that the branch has commits, left workflows, prompts, plans and signing settings alone, and
   finished every task, then fast-forwards `main` to it. If `main` moved during the run, it stops instead.
5. **Ship:** uploads to TestFlight.
6. **Summary:** the run page lists the commits, each round's results, the agent's rulings, and the build number
   or why it stopped.

A failed run leaves `main` untouched and keeps its `autopilot/<run id>` branch to look at.

## Gate timing

The gate (`test-shards.yml`) on GitHub's free 3-core macOS runners, end to end:

| | Before (2026-11-28) | After (2026-11-29) |
|--|--|--|
| Build for testing | 8 to 24 min | 6 to 7 min (warm cache, simulator not booted) |
| Unit tests | 10 min on 1 runner | 4 to 9 min on each of 4 (classes balanced by `scripts/test_timings.json`) |
| Agent UI tests | in the gate, over 60 min, never green | out of the gate: fast in-process twins in the unit tests; XCUITest nightly |
| Whole gate | about 40 min, never green | about 17 min, green |

Refresh the timings after big test changes: merge a green run's `test-results-<round>-unit-*` bundles with
`xcrun xcresulttool merge` and run `scripts/select_test_shard.py --timings scripts/test_timings.json --update-from <merged>`.

## Secrets

`CLAUDE_CODE_OAUTH_TOKEN` and `ASC_KEY_P8` live in the `autopilot` environment, which only `main` can use. The
test jobs run without them.
