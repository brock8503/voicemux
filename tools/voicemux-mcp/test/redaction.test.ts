import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { scrub } from "../src/redact.js";

type Vector = { name: string; input: string; expected: string };

const vectors: Vector[] = JSON.parse(readFileSync(new URL("./redaction-vectors.json", import.meta.url), "utf8"));

describe("redaction shared vectors", () => {
  it("has vectors", () => {
    expect(vectors.length).toBeGreaterThan(0);
  });

  it.each(vectors.map((vector) => [vector.name, vector] as const))("%s", (_name, vector) => {
    expect(scrub(vector.input)).toBe(vector.expected);
  });
});

describe("redaction performance", () => {
  // Mirrors AgentSecretRedactorTests.testAdversarialInputsScrubQuickly.
  const inputs: Record<string, string> = {
    "ordinary 4 KB": "drwxr-xr-x  5 me staff  160 Nov 22 10:00 Sources and some ordinary build output\n".repeat(52),
    "hyphen runs": "a-".repeat(2048),
    "dot runs": "a.".repeat(2048),
    "key repeats": "-key".repeat(1024),
    "token repeats": "token-".repeat(683),
    "begin repeats": "-----BEGIN ".repeat(373),
    "private key begin repeats": "-----BEGIN RSA PRIVATE KEY-----".repeat(132),
    "jwt prefix repeats": "eyJ-".repeat(1024),
    "sk repeats": "sk-".repeat(1365),
    "assignment repeats": "password=".repeat(455),
    "json repeats": '"password": "'.repeat(315),
    "url repeats": "://a:".repeat(820),
    "escape runs": '"password": "' + "\\".repeat(2000),
    "private key end repeats": "-----END RSA PRIVATE KEY-----".repeat(141),
    "private key begin and end": "-----BEGIN PRIVATE KEY-----x-----END PRIVATE KEY-----".repeat(77),
    "orphan end after long body": "A".repeat(4000) + "-----END PRIVATE KEY-----",
    "near-miss end lines": "-----END RSA PRIVATE KE".repeat(178),
  };

  it.each(Object.entries(inputs))("scrubs %s quickly", (_name, input) => {
    scrub(input); // warm up the regex compiler
    const started = performance.now();
    scrub(input);
    expect(performance.now() - started).toBeLessThan(50);
  });
});

describe("redaction scales linearly", () => {
  // Mirrors AgentSecretRedactorTests.ruleProbes: text that keeps one rule trying and failing, by the rule.
  const probes: ReadonlyArray<readonly [rule: string, unit: string, tail?: string]> = [
    ["url credentials", "://a:"],
    ["authorization header", "Authorization: "],
    ["cookie header", "cookie:"],
    ["xi-api-key", "xi-api-key:"],
    ["AWS key", "AKIA"],
    ["GitHub token", "ghp_"],
    ["GitHub fine-grained token", "github_pat_"],
    ["GitLab token", "glpat-"],
    ["Slack token", "xoxb-"],
    ["Stripe key", "sk_live_"],
    ["Google API key", "AIza-"],
    ["npm token", "npm_"],
    ["sk- key", "sk-"],
    ["JWT", "eyJ-"],
    ["private key block", "-----BEGIN "],
    ["private key end line", "-----END RSA PRIVATE KE"],
    ["JSON assignment", '"a": "'],
    ["JSON name before a run of spaces", '"a"', " "],
    ["assignment", "a ="],
    ["assignment name before a run of spaces", "a", " "],
  ];
  const probe = (unit: string, tail: string | undefined, length: number) =>
    tail === undefined ? unit.repeat(Math.ceil(length / unit.length)) : unit + tail.repeat(length);
  // The process's CPU time in milliseconds: a loaded machine preempts a longer scrub more often, so wall time can
  // make a linear rule look quadratic.
  const cpuTime = () => {
    const { user, system } = process.cpuUsage();
    return (user + system) / 1000;
  };
  const best = (text: string) => {
    scrub(text);
    let fastest = Infinity;
    for (let i = 0; i < 3; i++) {
      const started = cpuTime();
      scrub(text);
      fastest = Math.min(fastest, cpuTime() - started);
    }
    return fastest;
  };

  // Four times the text in under eight times the CPU time, where a rule that tries again from every start would
  // take sixteen; best of three, with a millisecond's floor for timer noise.
  it.each(probes.map((p) => [p[0], p] as const))("%s", (_rule, [, unit, tail]) => {
    const once = best(probe(unit, tail, 4096));
    const fourTimes = best(probe(unit, tail, 16384));
    expect(fourTimes).toBeLessThan(once * 8 + 1);
  });
});

describe("redaction case folding matches ICU", () => {
  // U+212A KELVIN SIGN folds to "k" under ICU's .caseInsensitive; JavaScript needs the `u` flag.
  const kelvin = "K";
  it.each([
    ["xi-api-key header with a Kelvin sign", `xi-api-${kelvin}ey: abcdef123`, `xi-api-${kelvin}ey: [redacted]`],
    ["authorization with a Kelvin sign in token", `Authorization: To${kelvin}en abc123`, `Authorization: To${kelvin}en [redacted]`],
    ["cookie with a Kelvin sign", `Coo${kelvin}ie: sid=abc`, `Coo${kelvin}ie: [redacted]`],
  ])("%s", (_name, input, expected) => {
    expect(scrub(input)).toBe(expected);
  });
});
