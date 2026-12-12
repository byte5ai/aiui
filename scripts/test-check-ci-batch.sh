#!/usr/bin/env bash
# Self-test for `check-ci-batch.sh` (#319).
#
# The batch gate is what keeps release-macos.yml from signing a commit whose
# heavy CI (the Tauri companion on macOS and Windows) never ran or failed.
# A gate that silently stopped gating would be worse than none, so it is
# exercised against fixture API answers on every PR. The fixtures carry the
# fields the GitHub REST API returns for
#   GET /repos/{repo}/actions/workflows/ci.yml/runs   (workflow_runs[])
#   GET /repos/{repo}/actions/runs/{id}/jobs          (jobs[])
# that the gate reads.

set -uo pipefail

GUARD="$(cd "$(dirname "$0")" && pwd)/check-ci-batch.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SHA=0123456789abcdef0123456789abcdef01234567
fails=0

run_obj() { # id status conclusion [created_at] [event] [branch] [sha]
  printf '{"id":%s,"status":"%s","conclusion":%s,"created_at":"%s","event":"%s","head_branch":"%s","head_sha":"%s","html_url":"https://example.invalid/runs/%s"}' \
    "$1" "$2" "$3" "${4:-2026-12-12T10:00:00Z}" "${5:-workflow_dispatch}" "${6:-main}" "${7:-$SHA}" "$1"
}

runs() { # run_obj...
  local IFS=,
  printf '{"total_count":%d,"workflow_runs":[%s]}' "$#" "$*" > "$TMP/runs.json"
}

job() { # name conclusion
  printf '{"name":"%s","status":"completed","conclusion":%s}' "$1" "$2"
}

jobs() { # job...
  local IFS=,
  printf '{"total_count":%d,"jobs":[%s]}' "$#" "$*" > "$TMP/jobs.json"
}

MAC='Tauri companion (macOS arm64)'
WIN='Tauri companion (Windows x86_64)'
LIGHT='skill.md drift guard'

check() { # name expected_exit [needle]
  local out rc
  out="$(CI_BATCH_RUNS_JSON="$TMP/runs.json" CI_BATCH_JOBS_JSON="$TMP/jobs.json" "$GUARD" "$SHA" 2>&1)"
  rc=$?
  if [ "$rc" != "$2" ]; then
    echo "  FAILED  $1 (exit $rc, expected $2)"
    echo "$out" | sed 's/^/            /'
    fails=$((fails + 1))
    return
  fi
  if [ -n "${3:-}" ] && [[ "$out" != *"$3"* ]]; then
    echo "  FAILED  $1 — output never mentions '$3'"
    echo "$out" | sed 's/^/            /'
    fails=$((fails + 1))
    return
  fi
  echo "  ok      $1"
}

echo "check-ci-batch.sh self-test"

jobs "$(job "$MAC" '"success"')" "$(job "$WIN" '"success"')" "$(job "$LIGHT" '"success"')"

runs
check "no batch run for the commit" 1 "no dispatched ci.yml run"

runs "$(run_obj 11 completed '"success"' 2026-12-12T10:00:00Z push)"
check "a push run is not a batch" 1 "no dispatched ci.yml run"

runs "$(run_obj 12 completed '"success"' 2026-12-12T10:00:00Z workflow_dispatch feature-branch)"
check "a batch on another branch does not count" 1 "no dispatched ci.yml run"

runs "$(run_obj 13 completed '"success"' 2026-12-12T10:00:00Z workflow_dispatch main ffffffffffffffffffffffffffffffffffffffff)"
check "a batch on another commit does not count" 1 "no dispatched ci.yml run"

runs "$(run_obj 14 in_progress null)"
check "a batch still running is not waited for" 1 "still in_progress"

runs "$(run_obj 15 completed '"failure"')"
check "a red batch" 1 "concluded 'failure'"

runs "$(run_obj 16 completed '"success"' 2026-12-12T09:00:00Z)" "$(run_obj 17 completed '"failure"' 2026-12-12T11:00:00Z)"
check "a newer red batch is not outvoted by an older green one" 1 "concluded 'failure'"

runs "$(run_obj 18 completed '"success"')"
jobs "$(job "$MAC" '"success"')" "$(job "$WIN" '"skipped"')" "$(job "$LIGHT" '"success"')"
check "a skipped heavy job" 1 "Tauri companion (Windows x86_64) (skipped)"

jobs "$(job "$MAC" '"success"')" "$(job "$LIGHT" '"success"')"
check "a batch without the Windows leg" 1 "lacks the heavy jobs: Tauri companion (Windows x86_64)"

jobs
check "a batch that reports no jobs" 1 "reports no jobs"

jobs "$(job "$MAC" '"success"')" "$(job "$WIN" '"success"')" "$(job "$LIGHT" '"failure"')"
check "a failed light job in the batch" 1 "skill.md drift guard (failure)"

jobs "$(job "$MAC" '"success"')" "$(job "$WIN" '"success"')" "$(job "$LIGHT" '"success"')"
check "a green batch" 0 "all 3 jobs succeeded"

runs "$(run_obj 19 completed '"failure"' 2026-12-12T09:00:00Z)" "$(run_obj 20 completed '"success"' 2026-12-12T11:00:00Z)"
check "a newer green batch after a red one" 0 "batch run 20"

if [ "$fails" -gt 0 ]; then
  echo "check-ci-batch.sh self-test: $fails case(s) FAILED"
  exit 1
fi
echo "check-ci-batch.sh self-test: all cases passed"
