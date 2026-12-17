#!/usr/bin/env bash
set -euo pipefail

: "${WORKDIR:?WORKDIR is required}"
: "${SOURCE_BRANCH:?SOURCE_BRANCH is required}"
: "${TARGET_BRANCH:?TARGET_BRANCH is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

source_sha=""
target_sha=""
git_sync() {
  git -c core.hooksPath=/dev/null -C "$WORKDIR" "$@"
}

finish() {
  local result="$1" reason="$2"
  trap - ERR
  {
    echo "result=$result"
    echo "reason=$reason"
    echo "source_sha=$source_sha"
    echo "target_sha=$target_sha"
  } >> "$GITHUB_OUTPUT"
  echo "Sync result: $result ($reason); source=$source_sha target=$target_sha"
  [[ "$result" != failed ]]
}

trap 'echo "Unexpected Git operation failure in synchronization." >&2; finish failed git-operation-failed' ERR

for branch in "$SOURCE_BRANCH" "$TARGET_BRANCH"; do
  if [[ "$branch" == -* ]] || ! git check-ref-format "refs/heads/$branch" >/dev/null 2>&1; then
    echo "Invalid branch: $branch" >&2
    finish failed invalid-configuration
    exit 1
  fi
done
if [[ "$SOURCE_BRANCH" == "$TARGET_BRANCH" ]]; then
  echo "Source and target branches must differ." >&2
  finish failed invalid-configuration
  exit 1
fi

log="$(mktemp "$WORKDIR/sync-log.XXXXXX")"
trap 'rm -f -- "$log"' EXIT
show_log() {
  sed -E 's#https://[^/@ ]+:[^/@ ]+@#https://[REDACTED]@#g' "$log" >&2
}
remote_failure() {
  show_log
  if grep -Eqi 'authentication failed|could not read Username|invalid username or (password|token)|HTTP 401' "$log"; then
    finish failed authentication-failed
  else
    finish failed remote-access-failed
  fi
}

for branch in "$SOURCE_BRANCH" "$TARGET_BRANCH"; do
  if git_sync ls-remote --exit-code --heads origin "refs/heads/$branch" >"$log" 2>&1; then
    :
  else
    status=$?
    if [[ "$status" == 2 ]]; then
      echo "Remote branch does not exist: $branch" >&2
      finish failed invalid-configuration
    else
      remote_failure
    fi
    exit 1
  fi
done

if ! git_sync fetch origin \
  "+refs/heads/$SOURCE_BRANCH:refs/remotes/origin/$SOURCE_BRANCH" \
  "+refs/heads/$TARGET_BRANCH:refs/remotes/origin/$TARGET_BRANCH" >"$log" 2>&1; then
  remote_failure
  exit 1
fi
source_sha="$(git_sync rev-parse "refs/remotes/origin/$SOURCE_BRANCH")"
target_sha="$(git_sync rev-parse "refs/remotes/origin/$TARGET_BRANCH")"
if git_sync merge-base --is-ancestor "$source_sha" "$target_sha"; then
  finish skipped already-contained
  exit 0
fi

for attempt in 0 1 2; do
  base_sha="$target_sha"
  git_sync checkout --detach "$base_sha"
  if git_sync merge --no-edit "$source_sha" >"$log" 2>&1; then
    :
  else
    show_log
    unmerged="$(git_sync ls-files --unmerged)"
    if [[ -n "$unmerged" ]]; then
      git_sync merge --abort
      finish human-intervention-required merge-conflict
      exit 0
    fi
    finish failed git-operation-failed
    exit 1
  fi

  if git_sync push origin "HEAD:refs/heads/$TARGET_BRANCH" >"$log" 2>&1; then
    if ! git_sync fetch origin \
      "+refs/heads/$TARGET_BRANCH:refs/remotes/origin/$TARGET_BRANCH" >"$log" 2>&1; then
      remote_failure
      exit 1
    fi
    target_sha="$(git_sync rev-parse "refs/remotes/origin/$TARGET_BRANCH")"
    if git_sync merge-base --is-ancestor "$source_sha" "$target_sha" &&
        git_sync merge-base --is-ancestor "$base_sha" "$target_sha"; then
      finish merged merge-completed
      exit 0
    fi
    echo "Push returned success but remote history verification failed." >&2
    finish failed git-operation-failed
    exit 1
  fi

  show_log
  policy_rejected=false
  authentication_rejected=false
  if grep -Eqi 'authentication failed|could not read Username|invalid username or (password|token)|HTTP 401' "$log"; then
    authentication_rejected=true
  fi
  if grep -Eqi 'GH00[36]|GH013|protected branch|repository rule violations|changes must be made through a pull request' "$log"; then
    policy_rejected=true
  fi
  if ! git_sync fetch origin \
    "+refs/heads/$TARGET_BRANCH:refs/remotes/origin/$TARGET_BRANCH" >"$log" 2>&1; then
    remote_failure
    exit 1
  fi
  target_sha="$(git_sync rev-parse "refs/remotes/origin/$TARGET_BRANCH")"
  if ! git_sync merge-base --is-ancestor "$base_sha" "$target_sha"; then
    echo "Target history was rewritten by another writer; refusing to discard the prior target." >&2
    finish failed git-operation-failed
    exit 1
  fi
  if git_sync merge-base --is-ancestor "$source_sha" "$target_sha"; then
    finish skipped concurrent-sync-completed
    exit 0
  fi
  if [[ "$policy_rejected" == true ]]; then
    finish human-intervention-required policy-blocked
    exit 0
  fi
  if [[ "$authentication_rejected" == true ]]; then
    finish failed authentication-failed
    exit 1
  fi
  if [[ "$base_sha" == "$target_sha" ]]; then
    echo "Push failed without target advancement or an identified policy rejection." >&2
    finish failed remote-access-failed
    exit 1
  fi
done

finish human-intervention-required concurrent-update-exhausted
