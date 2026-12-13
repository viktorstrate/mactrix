#!/bin/bash
# Xcode build phase: records build metadata in the built Info.plist.
#
# CI and Xcode Cloud pass the version and commit as build settings. Local
# builds leave MACTRIX_GIT_COMMIT at "local", so the version, commit and dirty
# state are taken from Git here instead.
#
# MactrixSourceDate is the commit time, or for uncommitted changes the time the
# newest changed file was modified. Unlike the time of the build, it stays the
# same when nothing changed, so rebuilding keeps the same code signature.
set -euo pipefail

plist="${TARGET_BUILD_DIR:?}/${INFOPLIST_PATH:?}"
buddy=/usr/libexec/PlistBuddy

set_key() {
  "$buddy" -c "Delete :$1" "$plist" >/dev/null 2>&1 || true
  "$buddy" -c "Add :$1 $2 $3" "$plist"
}

set_source_date() {
  set_key MactrixSourceDate string "$(date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ)"
}

cd "${SRCROOT:?}"

if [[ "${MACTRIX_GIT_COMMIT:-local}" != local ]]; then
  if commit_time=$(git log -1 --format=%ct "$MACTRIX_GIT_COMMIT" 2>/dev/null); then
    set_source_date "$commit_time"
  fi
  exit 0
fi

set_key MactrixBuildLocal bool true

if ! commit=$(git rev-parse HEAD 2>/dev/null); then
  echo "warning: Not a Git checkout, leaving the version and commit unset"
  exit 0
fi

# Same release tag lookup as ci_scripts/ci_post_clone.sh.
release_pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
while IFS= read -r candidate; do
  if [[ "$candidate" =~ $release_pattern ]]; then
    set_key CFBundleShortVersionString string "${candidate#v}"
    break
  fi
done < <(git tag --merged HEAD --sort=-version:refname --list 'v*')

set_key MactrixGitCommit string "$commit"

source_date=$(git log -1 --format=%ct HEAD)
if ! status=$(git --no-optional-locks status --porcelain); then
  echo "warning: git status failed, leaving the dirty flag unset"
elif [[ -z "$status" ]]; then
  set_key MactrixGitDirty bool false
else
  set_key MactrixGitDirty bool true
  while IFS= read -r -d '' path; do
    if [[ -f "$path" ]]; then
      modified=$(stat -f %m "$path")
      if ((modified > source_date)); then
        source_date=$modified
      fi
    fi
  done < <(git --no-optional-locks ls-files -z --modified --others --exclude-standard)
fi
set_source_date "$source_date"
