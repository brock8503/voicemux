/**
 * Scrubs secrets from terminal output before the agent (a cloud model) sees it.
 *
 * A port of `VoiceMuxApp/Sources/Agent/Tools/AgentSecretRedactor.swift`: the same
 * patterns in the same order with the same templates. Both implementations
 * must pass `test/redaction-vectors.json`, so change patterns and vectors
 * together, here and in Swift.
 *
 * Differences between NSRegularExpression (ICU) and JavaScript regexes, and
 * how this port handles them:
 * - Possessive quantifiers (`{5,}+`, `*+`) in the JWT rule have no JavaScript
 *   form. Each one is followed by `\.` or by the end of the pattern, neither of
 *   which the quantified class can match, so plain greedy quantifiers find the
 *   same matches. Only backtracking work differs, and it stays linear per start.
 * - `\z` (end of text) is written `$` without the `m` flag, which in JavaScript
 *   matches only at the very end of the input.
 * - `.dotMatchesLineSeparators` is the `s` flag. `.caseInsensitive` is `iu`:
 *   without `u`, JavaScript uses simple case mapping and never folds non-ASCII
 *   to ASCII, while ICU uses full case folding (the Kelvin sign U+212A matches
 *   `k`). With `u` both fold it.
 * - `\b` is Unicode aware in ICU and ASCII in JavaScript. Every pattern anchors
 *   on ASCII text, so the difference can only show next to non-ASCII letters,
 *   where JavaScript may see a word boundary ICU does not.
 * - `\s` is Unicode whitespace in both. ICU also counts U+0085 (NEL);
 *   JavaScript also counts U+FEFF.
 * - Offsets are UTF-16 code units in both (NSString and JavaScript strings), so
 *   the line-start check walks the same units.
 *
 * Limits: this is best effort pattern matching. A secret split across lines by
 * pane wrapping, or broken up by ANSI escape sequences, can evade the scrub.
 */

export const REPLACEMENT = "[redacted]";
export const PRIVATE_KEY_REPLACEMENT = "[redacted private key]";

/** A private key from its BEGIN line to its END line, or to the end of the text when cut off. */
const privateKeyBlock =
  /-----BEGIN [A-Z ]{0,20}PRIVATE KEY(?: BLOCK)?-----.*?(?:-----END [A-Z ]{0,20}PRIVATE KEY(?: BLOCK)?-----|$)/gs;

/** A private key's END line (`-----END RSA PRIVATE KEY-----`, `-----END PGP PRIVATE KEY BLOCK-----`). */
const privateKeyEnd = /-----END [A-Z ]{0,20}PRIVATE KEY(?: BLOCK)?-----/g;

/** Applied in order after private keys: prefix patterns first, assignments last. */
const rules: ReadonlyArray<readonly [RegExp, string]> = [
  // Greedy up to the last "@" of the authority, so passwords may contain "@".
  [/(:\/\/[^\s/:@]+:)[^\s/]+@/g, `$1${REPLACEMENT}@`],
  [/(authorization[ \t]*:[ \t]*(?:bearer|basic|token)[ \t]+)(?!\[redacted\])[^\s"']+/giu, `$1${REPLACEMENT}`],
  [/\b((?:set-)?cookie[ \t]*:[ \t]*)(?!\[redacted\])[^\r\n]+/giu, `$1${REPLACEMENT}`],
  [/(xi-api-key[ \t]*[:=][ \t]*)(?!\[redacted\])[^\s"']+/giu, `$1${REPLACEMENT}`],
  [/\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g, REPLACEMENT],
  [/\bgh[pousr]_[A-Za-z0-9]{20,}/g, REPLACEMENT],
  [/\bgithub_pat_[A-Za-z0-9_]{20,}/g, REPLACEMENT],
  [/\bglpat-[A-Za-z0-9_-]{20,}/g, REPLACEMENT],
  [/\bxox[abprs]-[A-Za-z0-9-]{10,}/g, REPLACEMENT],
  [/\b[sr]k_live_[A-Za-z0-9]{16,}/g, REPLACEMENT],
  [/\bAIza[0-9A-Za-z_-]{35}/g, REPLACEMENT],
  [/\bnpm_[A-Za-z0-9]{30,}/g, REPLACEMENT],
  [/\bsk-[A-Za-z0-9_-]{20,}/g, REPLACEMENT],
  // An ElevenLabs key: `sk_` and 48 hex digits. A run of 32 or more is required, so snake_case names pass.
  [/\bsk_[A-Za-z0-9]{32,}/g, REPLACEMENT],
];

/**
 * A JWT (group 1), applied after `rules`. An `eyJ` that doesn't start one takes the rest of its run of token
 * characters, left as it is: tried again from each later `eyJ` in the run (`eyJ-eyJ-…`), the search would scan
 * the run once per `eyJ`, quadratic in its length. A later start in the run reaches the same `.` with a shorter
 * first part, so it can't match where the first start didn't. Swift: `{5,}+` and `*+` (possessive).
 */
const jwt = /\beyJ(?:([A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*)|[A-Za-z0-9_-]*)/g;

/**
 * `"name": "value"` (value may contain escaped quotes) or `"name": 123` / `true`. A bare value never
 * starts or contains `{` or `[`, so nested objects and arrays are left for their own keys.
 */
const jsonAssignment = /("([^"\\\n]{1,64})"\s*:\s*)(?:"((?:[^"\\\n]|\\.)*)"|([^\s,{}[\]"]+))/g;

/**
 * A URL query's or form body's `?name=value` or `&name=value`, applied before `assignment`: that one takes
 * `https:` or the first `name=` as a name and the rest of the URL or body as its value, so a secret after
 * it would never be looked at.
 */
const queryParameter = /([?&])([A-Za-z0-9_.-]{1,64})=([^\s&#"';]+)/g;

/** `name=value` or `name: value`. The name must start a word, so matching never restarts mid-word. */
const assignment =
  /(?<![A-Za-z0-9_.-])([A-Za-z0-9_.-]{1,64})([ \t]*)([:=])([ \t]*)("[^"\n]*"|'[^'\n]*'|[^\s"',;=][^\s"',;]*)/g;

/** Words that need no separator before them (`dbpassword`, `clientSecret`, `authToken`). */
const fusedWords = ["password", "passwd", "passphrase", "secret", "token", "apikey", "accesskey", "privatekey", "secretkey"];
/** Short words that count only as a whole name or after `_` or `-` (`DB_PASS`, `x-key`). */
const separatedWords = ["pass", "pwd", "key"];
/** Shell variables that are paths, not passwords. */
const exemptNames = new Set(["PWD", "OLDPWD"]);

function isSecretName(name: string, quoted = false): boolean {
  if (exemptNames.has(name)) return false;
  const lower = name.toLowerCase();
  if (quoted && lower === "pin") return true;
  if (fusedWords.some((word) => lower.endsWith(word))) return true;
  return separatedWords.some((word) => lower === word || lower.endsWith("_" + word) || lower.endsWith("-" + word));
}

/** Env-style names (no lowercase letters), the only unquoted names that may use a colon. */
function isEnvStyle(name: string): boolean {
  return /\p{L}/u.test(name) && !/\p{Ll}/u.test(name);
}

/** True when only indentation and an optional `- ` list dash precede `index` on its line. */
function startsLine(source: string, index: number): boolean {
  let i = index;
  const skipBlanks = () => {
    while (i > 0 && (source.charCodeAt(i - 1) === 0x20 || source.charCodeAt(i - 1) === 0x09)) i -= 1;
  };
  skipBlanks();
  if (i < index && i > 0 && source.charCodeAt(i - 1) === 0x2d) {
    i -= 1;
    skipBlanks();
  }
  return i === 0 || source.charCodeAt(i - 1) === 0x0a;
}

export function scrub(text: string): string {
  let result = scrubPrivateKeys(text);
  for (const [regex, template] of rules) {
    result = result.replace(regex, template);
  }
  result = result.replace(jwt, (match: string, token: string | undefined) => (token === undefined ? match : REPLACEMENT));
  result = result.replace(
    jsonAssignment,
    (match: string, prefix: string, name: string, quotedValue: string | undefined) => {
      if (!isSecretName(name, true)) return match;
      if (quotedValue !== undefined) {
        if (quotedValue.startsWith(REPLACEMENT)) return match;
        return prefix + '"' + REPLACEMENT + '"';
      }
      return prefix + REPLACEMENT;
    },
  );
  result = result.replace(queryParameter, (match: string, lead: string, name: string, value: string) =>
    !isSecretName(name) || value.startsWith(REPLACEMENT) ? match : lead + name + "=" + REPLACEMENT,
  );
  result = result.replace(
    assignment,
    (
      match: string,
      name: string,
      before: string,
      separator: string,
      after: string,
      rawValue: string,
      offset: number,
      source: string,
    ) => {
      if (!isSecretName(name)) return match;
      if (!(separator === "=" || isEnvStyle(name) || startsLine(source, offset))) return match;
      let value = rawValue;
      let quote = "";
      const first = value[0];
      if ((first === '"' || first === "'") && value.length >= 2) {
        quote = first;
        value = value.slice(1, -1);
      }
      if (value.startsWith(REPLACEMENT)) return match;
      return name + before + separator + after + quote + REPLACEMENT + quote;
    },
  );
  return result;
}

/**
 * Replaces every private key with `PRIVATE_KEY_REPLACEMENT`: a whole BEGIN to END block, a block cut
 * off at the end of the text, and an END line whose BEGIN is gone (scrolled off or cut from the
 * head of the capture), which takes everything from the start of the text, or the end of the
 * previous key redaction, up to and including that END line. One pass over each list of matches.
 */
export function scrubPrivateKeys(text: string): string {
  const blocks = [...text.matchAll(privateKeyBlock)].map((m) => ({ start: m.index, end: m.index + m[0].length }));
  const ends = [...text.matchAll(privateKeyEnd)].map((m) => ({ start: m.index, end: m.index + m[0].length }));
  if (blocks.length === 0 && ends.length === 0) return text;
  const redactions: { start: number; end: number }[] = [];
  let cursor = 0;
  let nextBlock = 0;
  for (const end of ends) {
    while (nextBlock < blocks.length && blocks[nextBlock]!.start <= end.start) {
      redactions.push(blocks[nextBlock]!);
      cursor = blocks[nextBlock]!.end;
      nextBlock += 1;
    }
    // An END inside the last block closed it.
    if (end.start < cursor) continue;
    redactions.push({ start: cursor, end: end.end });
    cursor = end.end;
  }
  redactions.push(...blocks.slice(nextBlock));
  let output = "";
  let copied = 0;
  for (const range of redactions) {
    output += text.slice(copied, range.start) + PRIVATE_KEY_REPLACEMENT;
    copied = range.end;
  }
  return output + text.slice(copied);
}
