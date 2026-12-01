#!/bin/sh
# Vercel: 0 skips a build, 1 permits a preview build. The dashboard command
# is tracked in vercel_ignore_command.txt; older branches safely skip.
case "${VERCEL_ENV:-}:${VERCEL_GIT_COMMIT_REF:-}" in
  production:*|*:main|*:codex/unified-implementation) exit 0 ;;
esac

base=${VERCEL_GIT_PREVIOUS_SHA:-}
if [ -z "$base" ] || ! git cat-file -e "${base}^{commit}" 2>/dev/null; then
  base=$(git merge-base HEAD refs/remotes/origin/main 2>/dev/null) || base=
  if [ -z "$base" ]; then
    git fetch --no-tags origin refs/heads/main:refs/remotes/origin/main >/dev/null 2>&1 || :
    base=$(git merge-base HEAD refs/remotes/origin/main 2>/dev/null) || base=
  fi
  # Vercel clones only a short history. A longer new branch can need its
  # ancestry restored before main is a usable comparison point.
  if [ -z "$base" ] && [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    git fetch --no-tags --unshallow origin "refs/heads/${VERCEL_GIT_COMMIT_REF:-}" refs/heads/main:refs/remotes/origin/main >/dev/null 2>&1 || :
    base=$(git merge-base HEAD refs/remotes/origin/main 2>/dev/null) || base=
  fi
fi
if [ -z "$base" ]; then
  echo 'Skipped: comparison history unavailable; deployment remains held.'
  exit 0
fi
git diff --quiet "$base" HEAD -- admin/
status=$?
case "$status" in
  0|1) exit "$status" ;;
  *) echo 'Skipped: comparison failed; deployment remains held.'; exit 0 ;;
esac
