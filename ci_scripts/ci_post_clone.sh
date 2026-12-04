#!/bin/bash
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing CI_PRIMARY_REPOSITORY_PATH}"
commit="${CI_COMMIT:?Missing CI_COMMIT}"
output=Mactrix/Config/CloudMetadata.generated.xcconfig
tag="${CI_TAG:-}"
release_pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

if [[ -z "$tag" ]]; then
  git fetch --unshallow --tags origin

  # Only consider releases in this commit's history, ordered by numeric version.
  candidates=$(git tag --merged "$commit" --sort=-version:refname --list 'v*')
  while IFS= read -r candidate; do
    if [[ "$candidate" =~ $release_pattern ]]; then
      tag="$candidate"
      break
    fi
  done <<< "$candidates"
  if [[ -z "$tag" ]]; then
    printf 'No vMAJOR.MINOR.PATCH release tag is reachable from %s\n' "$commit" >&2
    exit 1
  fi
elif [[ ! "$tag" =~ $release_pattern ]]; then
  printf 'Invalid release tag: %s (expected vMAJOR.MINOR.PATCH)\n' "$tag" >&2
  exit 1
fi

{
  printf 'MACTRIX_GIT_COMMIT = %s\n' "$commit"
  printf 'MARKETING_VERSION = %s\n' "${tag#v}"
} > "$output"
