#!/usr/bin/env bash
set -euo pipefail

# Runs scripts/autopilot_land_check.sh against throwaway repositories: a clean branch it lands, and each way a
# branch must be refused.

script_dir="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="${script_dir}/autopilot_land_check.sh"
test_root="$(mktemp -d)"

cleanup() {
  rm -rf "${test_root}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

plan_path="autopilot/plans/demo.md"
ledger_path="autopilot/runs/1/ledger.md"

# A repository with a two-task plan on main; prints its path. The base commit is tagged `base`.
make_repo() {
  local repo="${test_root}/$1"
  git init -q -b main "${repo}"
  git -C "${repo}" config user.email test@example.com
  git -C "${repo}" config user.name Test
  mkdir -p "${repo}/autopilot/plans" "${repo}/.github/workflows" "${repo}/autopilot/prompts"
  printf '# Demo\n\n### Task 1: First\n\nDo it.\n\n### Task 2: Second\n\nDo more.\n' > "${repo}/${plan_path}"
  printf 'name: CI\n' > "${repo}/.github/workflows/ci.yml"
  printf 'Prompt\n' > "${repo}/autopilot/prompts/implement.md"
  printf 'settings:\n  DEVELOPMENT_TEAM: ABC\n  MARKETING_VERSION: 0.1.0\n' > "${repo}/project.yml"
  printf 'app\n' > "${repo}/app.swift"
  git -C "${repo}" add -A
  git -C "${repo}" commit -q -m base
  git -C "${repo}" tag base
  printf '%s' "${repo}"
}

# Commits a change in $1: $2 the path, $3 its new content.
commit_change() {
  mkdir -p "$(dirname "$1/$2")"
  printf '%s' "$3" > "$1/$2"
  git -C "$1" add -A
  git -C "$1" commit -q -m "change $2"
}

complete_ledger() {
  commit_change "$1" "${ledger_path}" "# Autopilot ledger - plan: ${plan_path}
Task 1: complete (commits a..b)
Task 2: complete (commits c..d)
"
}

# Runs the check in $1; prints its exit status.
run_check() {
  set +e
  (cd "$1" && "${check}" base HEAD "${ledger_path}" "${plan_path}") > "$1.out" 2>&1
  local status=$?
  set -e
  printf '%s' "${status}"
}

expect() {
  local name="$1" expected="$2" repo="$3"
  local status
  status="$(run_check "${repo}")"
  [[ "${status}" == "${expected}" ]] || fail "${name}: expected exit ${expected}, got ${status}: $(cat "${repo}.out")"
}

repo="$(make_repo clean)"
commit_change "${repo}" app.swift "app v2"
complete_ledger "${repo}"
expect "clean branch" 0 "${repo}"

repo="$(make_repo empty)"
expect "no commits" 1 "${repo}"

repo="$(make_repo workflow)"
commit_change "${repo}" .github/workflows/ci.yml "name: CI
on: push
"
complete_ledger "${repo}"
expect "workflow change" 1 "${repo}"

repo="$(make_repo new-workflow)"
commit_change "${repo}" .github/workflows/extra.yml "name: Extra"
complete_ledger "${repo}"
expect "new workflow" 1 "${repo}"

repo="$(make_repo prompt)"
commit_change "${repo}" autopilot/prompts/implement.md "Prompt, loosened"
complete_ledger "${repo}"
expect "prompt change" 1 "${repo}"

repo="$(make_repo plan)"
commit_change "${repo}" app.swift "app v2"
commit_change "${repo}" "${plan_path}" "# Demo

### Task 1: First

Do it.
"
commit_change "${repo}" "${ledger_path}" "# Autopilot ledger - plan: ${plan_path}
Task 1: complete (commits a..b)
"
expect "plan edited to drop a task" 1 "${repo}"

repo="$(make_repo signing)"
commit_change "${repo}" project.yml "settings:
  DEVELOPMENT_TEAM: XYZ
  MARKETING_VERSION: 0.1.0
"
complete_ledger "${repo}"
expect "signing change" 1 "${repo}"

repo="$(make_repo version)"
commit_change "${repo}" project.yml "settings:
  DEVELOPMENT_TEAM: ABC
  MARKETING_VERSION: 0.2.0
"
complete_ledger "${repo}"
expect "other project.yml change" 0 "${repo}"

repo="$(make_repo unfinished)"
commit_change "${repo}" app.swift "app v2"
commit_change "${repo}" "${ledger_path}" "# Autopilot ledger - plan: ${plan_path}
Task 1: complete (commits a..b)
Task 2: incomplete - ran out of time
"
expect "unfinished task" 1 "${repo}"

repo="$(make_repo no-ledger)"
commit_change "${repo}" app.swift "app v2"
expect "missing ledger" 1 "${repo}"

repo="$(make_repo diverged)"
commit_change "${repo}" app.swift "app v2"
complete_ledger "${repo}"
git -C "${repo}" checkout -q -b other base
commit_change "${repo}" other.swift "other"
git -C "${repo}" tag -f base >/dev/null
git -C "${repo}" checkout -q main
expect "base not an ancestor" 1 "${repo}"

printf 'autopilot_land_check tests passed\n'
