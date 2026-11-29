#!/usr/bin/env python3
"""Picks the test classes one shard of a sharded test run runs, balanced by how long each class took.

Usage:
  select_test_shard.py --timings FILE --tests DIR --target TARGET --shard K --of N
      Prints one `-only-testing:TARGET/<Class>` line per class in shard K (1-based) of N. Every test class
      declared under DIR lands in exactly one shard: classes with a timing go longest first to the least-loaded
      shard; classes without one (new or renamed) go by a stable hash of their name. An empty shard prints nothing.
  select_test_shard.py --timings FILE --update-from XCRESULT
      Rewrites FILE with each class's total test time from a result bundle.
"""

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

# A test class: one that subclasses XCTestCase or the suite's own base test case.
CLASS = re.compile(r"\bclass\s+(\w+)\s*:\s*(XCTestCase|TmuxControllerTestCase)\b")


def test_classes(tests: Path) -> list[str]:
    found = set()
    for path in tests.rglob("*.swift"):
        found.update(match.group(1) for match in CLASS.finditer(path.read_text(encoding="utf-8")))
    return sorted(found)


def shards(classes: list[str], timings: dict[str, float], count: int) -> list[list[str]]:
    groups: list[list[str]] = [[] for _ in range(count)]
    loads = [0.0] * count
    timed = sorted((c for c in classes if c in timings), key=lambda c: (-timings[c], c))
    for name in timed:
        lightest = min(range(count), key=lambda i: (loads[i], i))
        groups[lightest].append(name)
        loads[lightest] += timings[name]
    for name in (c for c in classes if c not in timings):
        groups[int(hashlib.sha256(name.encode()).hexdigest(), 16) % count].append(name)
    return [sorted(group) for group in groups]


def durations(xcresult: str) -> dict[str, float]:
    raw = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", xcresult],
        check=True, capture_output=True, text=True,
    ).stdout
    totals: dict[str, float] = {}

    def walk(node: dict, suite: str) -> None:
        kind = node.get("nodeType")
        if kind == "Test Suite":
            suite = node.get("name", suite)
        if kind == "Test Case":
            match = re.match(r"([\d.]+)s", node.get("duration", "") or "")
            totals[suite] = totals.get(suite, 0.0) + (float(match.group(1)) if match else 0.0)
            return
        for child in node.get("children", []):
            walk(child, suite)

    for node in json.loads(raw).get("testNodes", []):
        walk(node, "")
    return {name: round(seconds, 2) for name, seconds in sorted(totals.items()) if name}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--timings", required=True)
    parser.add_argument("--tests")
    parser.add_argument("--target")
    parser.add_argument("--shard", type=int)
    parser.add_argument("--of", type=int)
    parser.add_argument("--update-from")
    args = parser.parse_args()

    if args.update_from:
        Path(args.timings).write_text(json.dumps(durations(args.update_from), indent=1, sort_keys=True) + "\n")
        return 0
    if not (args.tests and args.target and args.shard and args.of) or not 1 <= args.shard <= args.of:
        parser.error("--tests, --target and --shard K --of N (1 <= K <= N) are required")
    timings = json.loads(Path(args.timings).read_text()) if Path(args.timings).exists() else {}
    for name in shards(test_classes(Path(args.tests)), timings, args.of)[args.shard - 1]:
        print(f"-only-testing:{args.target}/{name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
