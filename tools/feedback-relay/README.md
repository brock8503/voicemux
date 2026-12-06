# feedback-relay

A small Cloudflare Worker that receives shake-to-report submissions from VoiceMux TestFlight builds and files them as GitHub issues in `brock8503/voicemux-feedback`. The app never holds a GitHub token; it only knows the relay URL and a shared key.

For each `POST /report` the Worker checks the key, validates the payload, rate limits per device (5 reports per hour by default), uploads the screenshot to an orphan `screenshots` branch, and opens an issue labelled `testflight`, `bug` and `build-<n>`. The issue body holds the note, a table of app version, build, device, system and device id, the screenshot, and any logs. Logs that would push the body past 60,000 characters are uploaded as a text file on the same branch and linked, with only the tail inlined.

Responses: `201 {"issue": url, "number": n}`, `400` bad payload, `401` bad key, `429` rate limited (with `Retry-After`), `500` not configured, `502` GitHub failed.

## Setup

1. Create a Cloudflare account (the free plan is enough) and make sure `brock8503/voicemux-feedback` exists with at least one commit.
2. Log in: `npx wrangler login`.
3. Create a fine-grained GitHub token scoped to only the `voicemux-feedback` repository, with Contents (read and write) and Issues (read and write). Issues write also lets the Worker create the `testflight`, `bug` and `build-<n>` labels the first time it needs them, so you don't have to make them by hand.
4. From this directory, store the secrets:
   - `npx wrangler secret put GITHUB_TOKEN` (the token from step 3)
   - `npx wrangler secret put RELAY_KEY` (a long random string, for example `openssl rand -hex 32`)
5. Deploy: `npx wrangler deploy`. Note the `https://voicemux-feedback.<account>.workers.dev/report` URL.
6. Add two GitHub Actions secrets to the VoiceMux repo so TestFlight builds get the values: `FEEDBACK_RELAY_URL` (the URL from step 5) and `FEEDBACK_RELAY_KEY` (the same value as `RELAY_KEY`).

`GITHUB_REPO`, `RATE_LIMIT` and `RATE_WINDOW_SECONDS` are plain variables in `wrangler.toml`.

## Tests

`npm test` runs `node --test` with a mocked `fetch`. There are no dependencies and no build step.

## Pruning

Screenshots and log files accumulate on the `screenshots` branch under `screenshots/<yyyy-mm>/` and `logs/<yyyy-mm>/`. Once a month, delete the folders for old months (or recreate the branch from its first commit) so the repository stays small. Issues keep working for new reports; old issues show a broken image once their month is pruned.
