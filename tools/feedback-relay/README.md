# feedback-relay

A small Cloudflare Worker that receives shake-to-report submissions from VoiceMux TestFlight builds and files them as public GitHub issues in `brock8503/voicemux`. The app never holds a GitHub token; it only knows the relay URL and a shared key. The report sheet tells testers that reports are public.

For each `POST /report` the Worker checks the key, validates the payload, applies its limits, stores the screenshot in the R2 bucket `voicemux-reports`, and opens an issue labelled `testflight`, `bug` and `build-<n>`. The issue body holds the note, a table of app version, build, device, system and device id, the screenshot, and any logs. Logs that would push the body past 60,000 characters are stored in the bucket and linked, with only the tail inlined. `GET /files/<key>` serves the stored screenshots and logs; the bucket itself is private.

Responses: `201 {"issue": url, "number": n}`, `400` bad payload, `401` bad key, `429` rate limited (with `Retry-After`), `500` not configured, `502` GitHub or storage failed.

## Protections

The relay key ships inside every TestFlight build, so assume it is known. The relay therefore bounds what anyone holding it can do:

- **Rate limits:** 5 reports an hour per device id and 10 per IP address (`RATE_LIMIT`, `IP_RATE_LIMIT`, `RATE_WINDOW_SECONDS`). These counters live in one Worker isolate, so they slow a runaway client rather than stop a determined one.
- **Daily cap:** at most 30 reports a day across everyone (`DAILY_LIMIT`), counted from marker objects under `reports/<day>/` in the bucket. This is the hard bound.
- **Screenshots:** only a PNG whose sides are 320 to 3000 pixels, at most 8 MB, so the relay can't host arbitrary pictures.
- **Markup:** the note is fenced, device fields are code spans and `@` in the title is broken with a zero-width space, so a report can't mention anyone or add links outside the note's code block.
- **Files:** `/files/` serves only `screenshots/` and `logs/` keys of the expected shape, with `nosniff`.

App Attest (proving a report comes from the real app) is the remaining step; see the backlog.

## Setup

1. Create a Cloudflare account (the free plan is enough) and enable R2 in its dashboard.
2. Log in: `npx wrangler login`, then create the bucket: `npx wrangler r2 bucket create voicemux-reports`.
3. Create a fine-grained GitHub token scoped to only the `voicemux` repository, with Issues (read and write) and nothing else. Issues write also lets the Worker create the `testflight`, `bug` and `build-<n>` labels the first time it needs them.
4. From this directory, store the secrets:
   - `npx wrangler secret put GITHUB_TOKEN` (the token from step 3)
   - `npx wrangler secret put RELAY_KEY` (a long random string, for example `openssl rand -hex 32`)
5. Deploy: `npx wrangler deploy`. Note the `https://voicemux-feedback.<account>.workers.dev/report` URL.
6. Add two GitHub Actions secrets to the VoiceMux repo so TestFlight builds get the values: `FEEDBACK_RELAY_URL` (the URL from step 5) and `FEEDBACK_RELAY_KEY` (the same value as `RELAY_KEY`).

`GITHUB_REPO`, `RATE_LIMIT`, `IP_RATE_LIMIT`, `RATE_WINDOW_SECONDS` and `DAILY_LIMIT` are plain variables in `wrangler.toml`.

## Tests

`npm test` runs `node --test` with a mocked `fetch`. There are no dependencies and no build step.

## Pruning

Screenshots and logs accumulate in the bucket under `screenshots/<yyyy-mm>/` and `logs/<yyyy-mm>/`, and the daily count under `reports/<yyyy-mm-dd>/`. Delete old months with `npx wrangler r2 object delete` or an R2 lifecycle rule. Deleting an object removes it for good; its issue then shows a broken image.
