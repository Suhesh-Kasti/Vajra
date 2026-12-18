#!/usr/bin/env bash
# Compute the next semantic version from tags + commits since the last tag,
# write release notes, and expose outputs for GitHub Actions.
set -euo pipefail

OUT="${GITHUB_OUTPUT:-/dev/null}"
RUN_NUMBER="${GITHUB_RUN_NUMBER:-1}"
REPO="${GITHUB_REPOSITORY:-Suhesh-Kasti/Vajra}"

git fetch --tags --force --quiet 2>/dev/null || true

LAST="$(git tag --list 'v*' --sort=-v:refname | head -n1 || true)"
if [ -z "$LAST" ]; then
  MAJOR=1; MINOR=0; PATCH=0; PREV=""
else
  PREV="$LAST"
  V="${LAST#v}"
  V="${V%%-*}"
  IFS=. read -r MAJOR MINOR PATCH <<< "$V"
  MAJOR="${MAJOR:-1}"; MINOR="${MINOR:-0}"; PATCH="${PATCH:-0}"
  LOG="$(git log "${LAST}..HEAD" --pretty=format:%s || true)"
  if printf '%s\n' "$LOG" | grep -qE '(^|[[:space:]])([A-Za-z]+!|BREAKING CHANGE|breaking|#major)([[:space:]:]|$)|!:' ; then
    MAJOR=$((MAJOR + 1)); MINOR=0; PATCH=0
  elif printf '%s\n' "$LOG" | grep -qE '(^|[[:space:]])(feat|feature|#minor)(\(|:|[[:space:]]|$)' ; then
    MINOR=$((MINOR + 1)); PATCH=0
  else
    PATCH=$((PATCH + 1))
  fi
fi

VERSION="${MAJOR}.${MINOR}.${PATCH}"
TAG="v${VERSION}"

# A manual re-run on the same commit must not reuse an existing tag.
while git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null 2>&1; do
  PATCH=$((PATCH + 1))
  VERSION="${MAJOR}.${MINOR}.${PATCH}"
  TAG="v${VERSION}"
done

mkdir -p build
{
  echo "## VAJRA ${TAG}"
  echo
  if [ -n "$PREV" ]; then
    echo "### Changes since ${PREV}"
    echo
    git log "${PREV}..HEAD" --pretty=format:'- %s (%h)' | sed '/^$/d'
    echo
    echo
    echo "**Full Changelog**: https://github.com/${REPO}/compare/${PREV}...${TAG}"
  else
    echo "### Initial release"
    echo
    git log --pretty=format:'- %s (%h)' | sed '/^$/d'
  fi
  echo
} > build/changelog.md

{
  echo "version=${VERSION}"
  echo "tag=${TAG}"
  echo "version_code=${RUN_NUMBER}"
  echo "prev=${PREV}"
} >> "$OUT"

echo "VERSION=${VERSION} TAG=${TAG} VERSION_CODE=${RUN_NUMBER}"
cat build/changelog.md
