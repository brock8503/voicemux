import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";

/** tmux targets (`main`, `main:1.0`, `%3`, `@2`, `$1`). No whitespace or shell metacharacters. */
export const TARGET_PATTERN = /^[A-Za-z0-9_.:%$@-]{1,64}$/;

export function isValidTarget(target: string): boolean {
  return TARGET_PATTERN.test(target);
}

export const MIN_TOKEN_LENGTH = 32;

/** Throws unless `token` is long enough to serve as the bearer secret. */
export function assertUsableToken(token: string | undefined): asserts token is string {
  if (!token) throw new Error("VOICEMUX_MCP_TOKEN is not set");
  if (token.length < MIN_TOKEN_LENGTH) {
    throw new Error(`VOICEMUX_MCP_TOKEN must be at least ${MIN_TOKEN_LENGTH} characters`);
  }
}

/**
 * Checks an `Authorization` header against the expected bearer token in constant time.
 * Both sides are HMACed with a per-process random key first, so the comparison always
 * runs over two 32-byte digests and leaks neither the token's content nor its length.
 */
export function bearerChecker(token: string): (header: string | undefined) => boolean {
  const key = randomBytes(32);
  const digest = (value: string) => createHmac("sha256", key).update(value, "utf8").digest();
  const expected = digest(token);
  return (header) => {
    const match = /^Bearer (.+)$/i.exec(header ?? "");
    const presented = digest(match?.[1] ?? "");
    // Evaluate both so a missing header costs the same as a wrong token.
    const equal = timingSafeEqual(presented, expected);
    return equal && match !== null;
  };
}

/**
 * Characters no free-text input may hold: every control (Unicode Cc: C0, DEL, C1), every format
 * character (Cf: bidi overrides and isolates, zero-width characters, BOM), and the line and
 * paragraph separators. They could run differently from what an approval prompt shows.
 */
const UNSAFE_CHARACTER = /[\p{Cc}\p{Cf}\u2028\u2029]/u;

export function hasUnsafeCharacters(text: string): boolean {
  return UNSAFE_CHARACTER.test(text);
}

export const MAX_WINDOW_NAME_LENGTH = 64;

/**
 * A window name: 1 to 64 characters, no unsafe characters, no leading `-`, and no `#`, because tmux
 * expands `new-window -n` as a format (`#{host}`, and `#()` runs a shell job).
 */
export function isValidWindowName(name: string): boolean {
  return (
    name.length >= 1 &&
    name.length <= MAX_WINDOW_NAME_LENGTH &&
    !name.startsWith("-") &&
    !name.includes("#") &&
    !hasUnsafeCharacters(name)
  );
}
