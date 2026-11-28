#!/usr/bin/env bash
set -euo pipefail

# Usage: autopilot_land_check.sh <base> <head> <ledger> <plan>
#
# Decides whether autopilot may fast-forward main from <base> to <head>. Refuses when <head> adds no commits or
# doesn't descend from <base>, when the branch changed workflows, autopilot's prompts or plans, or the signing
# settings (the agent must not widen its own permissions or shrink its task), or when the ledger committed at
# <head> doesn't mark every task in <plan> complete. The plan is read from <base>, as the owner committed it, and
# the ledger from <head>; neither from the working tree. Run it in the repository.

if [[ $# -ne 4 ]]; then
  printf 'usage: %s <base> <head> <ledger> <plan>\n' "$0" >&2
  exit 2
fi

base="$1"
head="$2"
ledger="$3"
plan="$4"
problems=()

if ! git merge-base --is-ancestor "${base}" "${head}"; then
  problems+=("${head} does not descend from ${base}, so main can't fast-forward to it")
fi
if [[ "$(git rev-list --count "${base}..${head}")" == 0 ]]; then
  problems+=("the branch has no commits on top of ${base}")
fi

while IFS= read -r path; do
  case "${path}" in
    .github/*|autopilot/prompts/*|autopilot/plans/*)
      problems+=("the branch changed ${path}, which autopilot may not touch")
      ;;
  esac
done < <(git diff --name-only "${base}" "${head}")

if git diff --unified=0 "${base}" "${head}" -- project.yml \
  | grep -E '^[+-][[:space:]]*(DEVELOPMENT_TEAM|CODE_SIGN_[A-Z_]*|PRODUCT_BUNDLE_IDENTIFIER):' >/dev/null; then
  problems+=("the branch changed the signing settings in project.yml")
fi

if ! ledger_text="$(git show "${head}:${ledger}" 2>/dev/null)"; then
  problems+=("no ledger at ${ledger} in ${head}")
elif ! plan_text="$(git show "${base}:${plan}" 2>/dev/null)"; then
  problems+=("no plan at ${plan} in ${base}")
else
  while IFS= read -r task; do
    if ! grep -Eq "^Task ${task}: complete" <<< "${ledger_text}"; then
      problems+=("the ledger does not mark Task ${task} complete")
    fi
  done < <(sed -nE 's/^### Task ([0-9]+):.*/\1/p' <<< "${plan_text}")
fi

if (( ${#problems[@]} > 0 )); then
  printf 'Not landing:\n' >&2
  printf -- '- %s\n' "${problems[@]}" >&2
  exit 1
fi
printf 'OK to land %s\n' "$(git rev-parse --short "${head}")"
