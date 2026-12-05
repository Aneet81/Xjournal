#!/bin/sh
# Vercel: 0 skips, 1 builds. Production is always held.
case "${VERCEL_ENV:-}:${VERCEL_GIT_COMMIT_REF:-}" in
  production:*|*:main|*:codex/unified-implementation|*:codex/responses-sideband-foundation) exit 0 ;;
esac

# A first deployment has no baseline. Vercel may also omit older commits
# from its shallow checkout. Neither case proves that the site is unchanged.
base=${VERCEL_GIT_PREVIOUS_SHA:-}
if [ -z "$base" ] || ! git cat-file -e "${base}^{commit}" 2>/dev/null; then
  echo 'Building preview: no available previous deployment commit.'
  exit 1
fi
# Hosting configuration also affects the published dashboard.
git diff --quiet "$base" HEAD -- admin/ vercel.json scripts/vercel_ignore_build.sh scripts/vercel_ignore_command.txt
status=$?
case "$status" in
  0) echo 'Skipped: dashboard and hosting files unchanged.'; exit 0 ;;
  1) echo 'Building preview: dashboard or hosting files changed.'; exit 1 ;;
  *) echo 'Building preview: comparison could not establish unchanged files.'; exit 1 ;;
esac
