#!/usr/bin/env bash
set -euo pipefail

result="${SYNC_RESULT:-failed}"
reason="${SYNC_REASON:-git-operation-failed}"
sync_reason="$reason"
if [[ "$result" == human-intervention-required && "${FALLBACK_MODE:-pr-and-issue}" == pr-only && -z "${PR_NUMBER:-}" ]]; then
  echo "::error::PR-only escalation requires a successfully created or updated fallback PR." >&2
  result=failed
  reason=api-operation-failed
fi
if [[ "${PREVIOUS_STATUS:-success}" != success ]]; then
  result=failed
fi
if [[ "${ESCALATION_FAILED:-false}" == true ]]; then
  result=failed
  reason=api-operation-failed
fi
{
  echo "result=$result"
  echo "reason=$reason"
} >> "$GITHUB_OUTPUT"

{
  echo "### Branch synchronization"
  echo "- Result: $result"
  echo "- Reason: $reason"
  echo "- Fallback mode: ${FALLBACK_MODE:-pr-and-issue}"
  [[ "$reason" == "$sync_reason" ]] || echo "- Original sync reason: $sync_reason"
  echo "- Evaluated source: ${SOURCE_SHA:-unavailable}"
  echo "- Verified/observed target: ${TARGET_SHA:-unavailable}"
  if [[ "$result" == merged || "$result" == skipped ]]; then
    echo "- Synchronization complete for the evaluated source."
  else
    echo "- Synchronization incomplete; a fallback or successful job is not a completed sync."
    echo "- Manual compare: ${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/compare/${TARGET_BRANCH}...${SOURCE_BRANCH}?expand=1"
    [[ -z "${PR_NUMBER:-}" ]] || echo "- PR: ${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/pull/${PR_NUMBER}"
    [[ -z "${ISSUE_NUMBER:-}" ]] || echo "- Issue: ${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/issues/${ISSUE_NUMBER}"
    if [[ "${FALLBACK_MODE:-pr-and-issue}" == pr-only ]]; then
      echo "- Issue escalation: intentionally disabled by the explicit pr-only profile."
    fi
    [[ "$reason" != policy-blocked ]] || echo "- An administrator-approved runtime identity/exception is required. No policy was changed."
  fi
} >> "$GITHUB_STEP_SUMMARY"

if [[ "$result" == failed ]]; then
  echo "Synchronization or escalation failed; see prior operation diagnostics." >&2
  exit 1
fi
case "${FAIL_ON_HUMAN_INTERVENTION:-true}" in
  true|TRUE|True|1|yes|YES|Yes)
    [[ "$result" != human-intervention-required ]] ;;
esac
