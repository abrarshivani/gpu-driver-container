#!/usr/bin/env bash
set -euo pipefail

: "${E2E_KERNEL_VERSIONS:?}" "${E2E_EXCLUDED_KERNEL_VERSIONS:?}" "${BUILT_KERNEL_VERSIONS:?}"

# checkType LATEST returns each job's most recent attempt, so a job that passed and then failed on a rerun counts as failed.
# shellcheck disable=SC2016
CHECK_RUNS_QUERY='query($runUrl: URI!, $cursor: String) { resource(url: $runUrl) { ... on WorkflowRun { checkSuite {
  checkRuns(first: 100, after: $cursor, filterBy: {checkType: LATEST}) { pageInfo { hasNextPage endCursor } nodes { name conclusion } } } } } }'

run_url="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
check_runs='[]'
cursor=null
has_next_page=true
while [[ $has_next_page == true ]]; do
  check_runs_page=$(jq -n --arg query "$CHECK_RUNS_QUERY" --arg run_url "$run_url" --argjson cursor "$cursor" \
      '{query: $query, variables: {runUrl: $run_url, cursor: $cursor}}' \
    | curl -fsSL --retry 5 --retry-all-errors --retry-delay 10 -H "Authorization: Bearer ${GH_TOKEN}" -d @- "${GITHUB_GRAPHQL_URL}" \
    | jq '.data.resource.checkSuite.checkRuns')
  check_runs=$(jq -c --argjson check_runs_page "$check_runs_page" '. + $check_runs_page.nodes' <<< "$check_runs")
  has_next_page=$(jq '.pageInfo.hasNextPage' <<< "$check_runs_page")
  cursor=$(jq '.pageInfo.endCursor' <<< "$check_runs_page")
done

if ! jq -e 'any(.[]; .name | startswith("e2e-tests-nvidiadriver ("))' <<< "$check_runs" > /dev/null; then
  echo "::error::No e2e-tests-nvidiadriver jobs found in this run"
  exit 1
fi

failed_e2e_kernel_versions=$(jq -c --argjson check_runs "$check_runs" \
  --argjson excluded_kernel_versions "$E2E_EXCLUDED_KERNEL_VERSIONS" \
  '[$check_runs[] | select(.conclusion == "SUCCESS") | .name] as $passed_e2e_job_names
  | map(select(IN($excluded_kernel_versions[].kernel_version)
      or ("e2e-tests-nvidiadriver (\(.))" | IN($passed_e2e_job_names[])) | not))' \
  <<< "$E2E_KERNEL_VERSIONS")
jq -r '.[] | "::warning::Not publishing \(sub("-arm64$"; "")): e2e test \(.) did not pass"' <<< "$failed_e2e_kernel_versions"

held_back_kernel_versions=$(jq -c 'map(sub("-arm64$"; "")) | unique' <<< "$failed_e2e_kernel_versions")
publish_kernel_versions=$(jq -c --argjson held_back_kernel_versions "$held_back_kernel_versions" \
  '. - $held_back_kernel_versions' <<< "$BUILT_KERNEL_VERSIONS")
echo "Kernels to publish: ${publish_kernel_versions}"
{
  echo "publish_kernel_versions=${publish_kernel_versions}"
  echo "held_back_kernel_versions=${held_back_kernel_versions}"
} >> "$GITHUB_OUTPUT"
