#!/bin/bash
# Works out the next release version and writes it into VERSION. The release
# workflow (.github/workflows/release.yml) runs it; run it yourself with
# --dry-run to see what the next release would be.
#
#   scripts/release-version.sh [--dry-run]
#
# The first release uses the version already in VERSION. After that, each
# release bumps the patch number, or the minor or major number when a commit
# since the last release says [minor] or [major].

set -euo pipefail
cd "$(dirname "$0")/.."

last=$(git tag --list 'v*' --sort=-v:refname | sed -n 1p)
if [ -z "$last" ]; then
  version=$(cat VERSION)
else
  IFS=. read -r major minor patch <<<"${last#v}"
  messages=$(git log "$last..HEAD" --format=%B)
  shopt -s nocasematch
  case $messages in
    *'[major]'*) version=$((major + 1)).0.0 ;;
    *'[minor]'*) version=$major.$((minor + 1)).0 ;;
    *) version=$major.$minor.$((patch + 1)) ;;
  esac
fi
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Not a version: $version" >&2
  exit 1
fi

if [ "${1:-}" != --dry-run ]; then echo "$version" >VERSION; fi
echo "$version"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'version=%s\nprevious=%s\n' "$version" "$last" >>"$GITHUB_OUTPUT"
fi
