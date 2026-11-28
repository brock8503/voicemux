#!/usr/bin/env bash
set -euo pipefail

# Usage: merge_test_results.sh <out_dir> <result>...
#
# Merges the results of test shards into <out_dir>/failures.md, for the agent that fixes them. Each result is an
# .xcresult bundle or a saved `xcrun xcresulttool get test-results tests` summary (.json). A test counts by its
# final result, so one that passed on retry is not listed. Exits 0 when nothing failed, 1 when something did, and 2
# on bad input.

if [[ $# -lt 2 ]]; then
  printf 'usage: %s <out_dir> <result>...\n' "$0" >&2
  exit 2
fi

out_dir="$1"
shift
mkdir -p "${out_dir}"
summaries="$(mktemp -d)"
trap 'rm -rf "${summaries}"' EXIT

index=0
for result in "$@"; do
  index=$((index + 1))
  summary="${summaries}/${index}.json"
  case "${result}" in
    *.xcresult)
      [[ -d "${result}" ]] || { printf 'no such result bundle: %s\n' "${result}" >&2; exit 2; }
      xcrun xcresulttool get test-results tests --path "${result}" > "${summary}"
      ;;
    *.json)
      [[ -f "${result}" ]] || { printf 'no such summary: %s\n' "${result}" >&2; exit 2; }
      cp "${result}" "${summary}"
      ;;
    *)
      printf 'not an .xcresult or .json: %s\n' "${result}" >&2
      exit 2
      ;;
  esac
done

python3 - "${out_dir}/failures.md" "${summaries}"/*.json <<'PY'
import json
import sys

out_path, paths = sys.argv[1], sys.argv[2:]
failures = []
retried = []


def messages(node):
    """A failed case's messages: its own, or those of its repetitions that failed."""
    found = []
    for child in node.get("children", []):
        if child.get("nodeType") == "Failure Message":
            found.append(child.get("name", ""))
        elif child.get("nodeType") == "Repetition" and child.get("result") == "Failed":
            found.extend(messages(child))
    return found


def walk(node, suite):
    kind = node.get("nodeType")
    if kind == "Test Suite":
        suite = node.get("name", suite)
    if kind == "Test Case":
        name = f"{suite}/{node.get('name', '?')}"
        if node.get("result") == "Failed":
            failures.append((name, messages(node)))
        else:
            flaked = [r for r in node.get("children", []) if r.get("nodeType") == "Repetition" and r.get("result") == "Failed"]
            if flaked:
                retried.append((name, [m for r in flaked for m in messages(r)]))
        return
    for child in node.get("children", []):
        walk(child, suite)


for path in paths:
    with open(path, encoding="utf-8") as handle:
        for node in json.load(handle).get("testNodes", []):
            walk(node, "")

with open(out_path, "w", encoding="utf-8") as out:
    out.write("# Test failures\n\n")
    if not failures:
        out.write("No failures.\n\n")
    for name, lines in failures:
        out.write(f"## {name}\n\n")
        for line in lines or ["(no message)"]:
            out.write(f"- {line}\n")
        out.write("\n")
    if retried:
        out.write("## Retried\n\nThese failed, then passed on retry. They're flaky and need a root-cause fix.\n\n")
        for name, lines in retried:
            out.write(f"- {name}: {'; '.join(lines) or '(no message)'}\n")
        out.write("\n")

sys.exit(1 if failures else 0)
PY
