#!/usr/bin/env bash
# check-ci-batch.sh — release gate: the commit has a green CI batch (#319).
#
# Pull requests run only the light half of ci.yml. The heavy half — the
# Tauri companion on macOS (macrunner) and Windows: cargo test, clippy and
# the NSIS bundle — runs only when ci.yml is dispatched by hand ("the
# batch"), after a series of merges and always before a release. A dispatch
# runs every job of ci.yml, light and heavy, on one commit of main.
#
# A release is cut only from a main commit whose batch is green. This script
# is what release-macos.yml runs to enforce that, before anything is built:
#
#   - the most recent ci.yml run with event workflow_dispatch on main for
#     the commit decides; a newer red run is not outvoted by an older green
#     one, and a run still in progress is not waited for;
#   - that run is completed, its conclusion is success, and EVERY job in its
#     latest attempt concluded success (a job a dispatch run skipped did not
#     verify anything);
#   - the heavy jobs below are among them, so a dispatch run of a ci.yml
#     that has lost them cannot pass for a batch.
#
# It never starts a batch. Dispatch one and re-dispatch the release once it
# is green:
#
#   gh workflow run ci.yml --ref main --repo byte5ai/aiui
#
# Usage:  scripts/check-ci-batch.sh <commit-sha>
# Env:    GITHUB_REPOSITORY (default byte5ai/aiui), GH_TOKEN for `gh api`.
# Test:   CI_BATCH_RUNS_JSON / CI_BATCH_JOBS_JSON name files that stand in
#         for the two API answers (scripts/test-check-ci-batch.sh).
# CI:     .github/workflows/ci.yml -> job `release-preconditions` (self-test)
#         .github/workflows/release-macos.yml -> step "Guard — CI batch is green"

set -euo pipefail

SHA="${1:-}"
[ -n "$SHA" ] || { echo "usage: check-ci-batch.sh <commit-sha>" >&2; exit 2; }
REPO="${GITHUB_REPOSITORY:-byte5ai/aiui}"

# The jobs only a dispatch runs. Names as GitHub reports them (the `name:`
# of the matrix job with its label filled in).
REQUIRED_JOBS='Tauri companion (macOS arm64)
Tauri companion (Windows x86_64)'

if [ -n "${CI_BATCH_RUNS_JSON:-}" ]; then
  runs_json="$(cat "$CI_BATCH_RUNS_JSON")"
else
  runs_json="$(gh api "repos/$REPO/actions/workflows/ci.yml/runs?head_sha=$SHA&event=workflow_dispatch&branch=main&per_page=50")"
fi

# id<TAB>status<TAB>conclusion<TAB>url of the newest run, empty if none.
latest="$(printf '%s' "$runs_json" | SHA="$SHA" python3 -c '
import json, os, sys
runs = [r for r in json.load(sys.stdin).get("workflow_runs", [])
        if r.get("head_sha") == os.environ["SHA"]
        and r.get("event") == "workflow_dispatch"
        and r.get("head_branch") == "main"]
if runs:
    r = max(runs, key=lambda r: (r.get("created_at") or "", r.get("id") or 0))
    print("\t".join(str(r.get(k) or "") for k in ("id", "status", "conclusion", "html_url")))
')"

if [ -z "$latest" ]; then
  echo "ci-batch: FAIL — no dispatched ci.yml run on main for $SHA." >&2
  echo "  Start the batch: gh workflow run ci.yml --ref main --repo $REPO" >&2
  echo "  then re-dispatch the release once it is green." >&2
  exit 1
fi

IFS=$'\t' read -r run_id status conclusion url <<<"$latest"
echo "ci-batch: newest batch run for $SHA: $run_id ($status/${conclusion:-none}) $url"

if [ "$status" != "completed" ]; then
  echo "ci-batch: FAIL — batch run $run_id is still $status; re-dispatch the release once it is green." >&2
  exit 1
fi
if [ "$conclusion" != "success" ]; then
  echo "ci-batch: FAIL — batch run $run_id concluded '$conclusion'. Fix the cause on main (or rerun only" >&2
  echo "  the failed jobs if the cause was outside the repo: gh run rerun $run_id --failed), then re-dispatch." >&2
  exit 1
fi

if [ -n "${CI_BATCH_JOBS_JSON:-}" ]; then
  jobs_json="$(cat "$CI_BATCH_JOBS_JSON")"
else
  # filter=latest: after `gh run rerun --failed` the rerun attempt's result counts.
  jobs_json="$(gh api "repos/$REPO/actions/runs/$run_id/jobs?filter=latest&per_page=100")"
fi

printf '%s' "$jobs_json" | REQUIRED_JOBS="$REQUIRED_JOBS" RUN_ID="$run_id" python3 -c '
import json, os, sys
run_id = os.environ["RUN_ID"]
jobs = json.load(sys.stdin).get("jobs", [])
required = [n for n in os.environ["REQUIRED_JOBS"].splitlines() if n]
for job in sorted(jobs, key=lambda j: j.get("name") or ""):
    print("  %-9s %s" % (job.get("conclusion") or job.get("status") or "-", job.get("name")))
if not jobs:
    sys.exit("ci-batch: FAIL — batch run %s reports no jobs." % run_id)
bad = ["%s (%s)" % (j.get("name"), j.get("conclusion") or j.get("status"))
       for j in jobs if j.get("conclusion") != "success"]
if bad:
    sys.exit("ci-batch: FAIL — not every job of batch run %s succeeded: %s" % (run_id, ", ".join(bad)))
names = {j.get("name") for j in jobs}
missing = [n for n in required if n not in names]
if missing:
    sys.exit("ci-batch: FAIL — batch run %s lacks the heavy jobs: %s" % (run_id, ", ".join(missing)))
print("ci-batch: OK — batch run %s: all %d jobs succeeded." % (run_id, len(jobs)))
'
