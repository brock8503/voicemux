#!/usr/bin/env bash
set -euo pipefail

# Usage: check_agent_journey_map.sh [repo root]
#
# Every agent UI test (AgentUITests, AgentE2ETests) has a fast in-process twin in VoiceMuxTests/AgentJourneys, named
# in the twin's doc comment ("/// AgentUITests.testX: ..."), or is listed in AgentJourneys/README.md's "XCUITest
# only" table with the reason. Fails on an original with neither, a twin naming an original that no longer exists,
# and an original both twinned and listed.

root="${1:-$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

python3 - "${root}" <<'PY'
import glob
import re
import sys

root = sys.argv[1]
originals = set()
for path, cls in [("VoiceMuxUITests/AgentUITests.swift", "AgentUITests"), ("VoiceMuxUITests/AgentE2ETests.swift", "AgentE2ETests")]:
    with open(f"{root}/{path}", encoding="utf-8") as handle:
        originals |= {f"{cls}.{name}" for name in re.findall(r"\n    func (test\w+)\(\)", handle.read())}

twinned = {}
for path in sorted(glob.glob(f"{root}/VoiceMuxTests/AgentJourneys/*Tests.swift")):
    with open(path, encoding="utf-8") as handle:
        for original in re.findall(r"///\s*((?:AgentUITests|AgentE2ETests)\.test\w+):", handle.read()):
            twinned[original] = path.rsplit("/", 1)[-1]

with open(f"{root}/VoiceMuxTests/AgentJourneys/README.md", encoding="utf-8") as handle:
    readme = handle.read()
section = readme.split("## XCUITest only", 1)[1] if "## XCUITest only" in readme else ""
listed = set(re.findall(r"^\|\s*`((?:AgentUITests|AgentE2ETests)\.test\w+)`\s*\|", section, re.M))

problems = []
problems += [f"{o} has no twin and no reason in README.md's XCUITest only table" for o in sorted(originals - twinned.keys() - listed)]
problems += [f"{twinned[t]} names {t}, which isn't an agent UI test any more" for t in sorted(twinned.keys() - originals)]
problems += [f"README.md lists {o} as XCUITest only, but it has a twin" for o in sorted(listed & twinned.keys())]
problems += [f"README.md lists {o}, which isn't an agent UI test" for o in sorted(listed - originals)]

if problems:
    print("Agent journey map is out of date:", file=sys.stderr)
    for problem in problems:
        print(f"- {problem}", file=sys.stderr)
    sys.exit(1)
print(f"{len(originals)} agent UI tests: {len(originals & twinned.keys())} with fast twins, {len(listed)} XCUITest only")
PY
