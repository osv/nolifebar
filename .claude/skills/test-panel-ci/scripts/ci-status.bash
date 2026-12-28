#!/usr/bin/env bash
# Show the GitHub Actions run of a commit: ci-status.bash [--wait] [commit]
# Uses gh when logged in, otherwise the public API (60 requests per hour).
# Exit status: 0 success, 1 failed, 2 no run or API error, 3 still running.
set -u
wait=0; [[ ${1:-} != --wait ]] || { wait=1; shift; }
sha=$(git rev-parse --verify "${1:-HEAD}^{commit}") || exit 2
repo=$(git remote get-url origin | sed -E 's#^(git@[^:]+:|https?://[^/]+/|ssh://[^/]+/)##; s#\.git$##')
login=0; if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then login=1; fi
api() {
    if ((login)); then gh api "repos/$repo/$1"; else curl -sS --max-time 30 "https://api.github.com/repos/$repo/$1"; fi
}

deadline=$((SECONDS + ${CI_TIMEOUT:-540}))
while :; do
    json=$(api "actions/runs?head_sha=$sha&per_page=20") || exit 2
    if ! jq -e .workflow_runs >/dev/null 2>&1 <<< "$json"; then
        printf 'API error: %s\n' "$(jq -r '.message // "unexpected answer"' <<< "$json" 2>/dev/null)" >&2; exit 2
    fi
    total=$(jq '.workflow_runs | length' <<< "$json")
    running=$(jq '[.workflow_runs[] | select(.status != "completed")] | length' <<< "$json")
    ((wait && (total == 0 || running > 0) && SECONDS < deadline)) || break
    sleep 20
done
if ((total == 0)); then
    echo "No run for ${sha:0:7} in $repo. Is it pushed, and does the workflow's on: match the branch?"
    git branch -r --contains "$sha" | sed 's/^/  on /'
    exit 2
fi

status=0
while read -r id event branch state result; do
    echo "run $id: $event on $branch, $state/$result  https://github.com/$repo/actions/runs/$id"
    jobs=$(api "actions/runs/$id/jobs")
    jq -r '.jobs[] | "  \(.name): \(.conclusion // .status)",
        (.steps[]? | select(.started_at != null and .completed_at != null and .conclusion != "skipped")
         | "    \(.conclusion)\t\((.completed_at | fromdate) - (.started_at | fromdate))s\t\(.name)")' <<< "$jobs"
    for job in $(jq -r '.jobs[] | select(.conclusion == "failure") | .id' <<< "$jobs"); do
        api "check-runs/$job/annotations" | jq -r '.[]? | "    ! \(.message)"'
    done
    if [[ $result == failure ]] && ((login)); then gh run view "$id" --repo "$repo" --log-failed | tail -n 60; fi
    if [[ $state != completed ]]; then ((status)) || status=3
    elif [[ $result != success && $result != skipped ]]; then status=1; fi
done < <(jq -r '.workflow_runs[] | "\(.id) \(.event) \(.head_branch) \(.status) \(.conclusion)"' <<< "$json")
echo 'caches:'
api 'actions/caches?per_page=20' |
    jq -r '.actions_caches[]? | "  \(.size_in_bytes / 1048576 | floor) MiB\t\(.ref)\tused \(.last_accessed_at[:16])\t\(.key[:40])"'
exit "$status"
