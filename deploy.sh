#!/usr/bin/env bash
#
# deploy.sh — cut a dated, immutable tag and let the Forgejo runner publish it.
#
#   ./deploy.sh status               what shipped when, and what to roll back to
#   ./deploy.sh dev                  tag HEAD  dev2026.08.05.01 -> dev.my.fusestudio.net/sfx
#   ./deploy.sh prod                 tag HEAD  v2026.08.05.01   -> my.fusestudio.net/sfx
#   ./deploy.sh prod v2026.08.04.02  re-ship an older commit (rollback)
#
# PORTED from BlocklyDuino's deploy.sh (itself from the fuse-laravel app's
# my/deploy.sh) so every repo releases the same way. Keep them in step; the
# intended differences are the release branch and the URLs. Here `master` is
# upstream raysan5/rfxgen, kept clean for merging; FUSE's work is fuse-new-ui.
#
# Nothing here is ever force-pushed and no tag is ever moved. Every deploy gets
# its own tag, so the tag list IS the deploy log — and a rollback is a new prod
# tag on an older commit, not a pointer rewound over the top of the evidence.
#
# Refs:
#   fuse-new-ui      linear, fast-forward only. Everything ships from here.
#   v<date>.<nn>     a prod deploy. Immutable. Triggers publish-prod.
#   dev<date>.<nn>   a dev deploy — release candidate or experiment, either is
#                    fine. Immutable and disposable; may point anywhere.
#
# The trigger globs in .forgejo/workflows/publish.yml are 'v20*' and 'dev20*',
# not 'v*'/'dev*', so historical tags can never fire a publish. Keep the globs
# here and there in sync.

set -euo pipefail

REMOTE="${REMOTE:-origin}"
MAIN="${MAIN:-fuse-new-ui}"
PROD_PREFIX="v"
DEV_PREFIX="dev"
PROD_GLOB="${PROD_PREFIX}20*"
DEV_GLOB="${DEV_PREFIX}20*"
ACTIONS_URL="https://forge.fusestudio.net/FUSE/rfxgen/actions"

# The date in a tag is the deployer's *local* date — "the Aug 5 release" should
# mean the day whoever cut it was living in, not a UTC date that disagrees with
# them all evening. Export TZ=UTC before running to change that.
TODAY="$(date +%Y.%m.%d)"

die() { printf 'deploy: %s\n' "$*" >&2; exit 1; }

# Sequence resets daily. Version sort, so .10 correctly outranks .09, and
# 10#... so a zero-padded .08 isn't read as a bad octal literal.
next_tag() {
  local prefix="$1" last n
  last="$(git tag --list "${prefix}${TODAY}.*" --sort=-v:refname | head -n1)"
  n="${last##*.}"
  printf '%s%s.%02d' "$prefix" "$TODAY" "$((10#${n:-0} + 1))"
}

# Ceiling matches scripts/validate-release-tag.sh: one day of slack over UTC,
# covering a deployer whose local date runs ahead of it.
CEILING="$(date -u -v+1d +%Y.%m.%d 2>/dev/null || date -u -d tomorrow +%Y.%m.%d)"

# Would CI accept this tag? Mirrors the shape and ceiling rules in
# scripts/validate-release-tag.sh (the ratchet is remote state, so it lives
# only there). Keep the two in step.
tag_is_valid() {
  local prefix="$1" tag="$2"
  printf '%s' "$tag" \
    | grep -qE "^${prefix}20[0-9]{2}\.(0[1-9]|1[0-2])\.(0[1-9]|[12][0-9]|3[01])\.[0-9]{2}$" \
    || return 1
  # strip the prefix, keep YYYY.MM.DD, drop the .NN sequence
  if [ "$(printf '%s' "${tag#"$prefix"}" | cut -d. -f1-3)" \> "$CEILING" ]; then return 1; fi
  return 0
}

# Newest tag CI would actually honour.
#
# A tag pushed out of band is rejected by the workflow, but rejecting a deploy
# does not delete the tag — it stays in the ref list forever. Without this
# filter a single v2099.x tag would outrank every real release and quietly
# corrupt the "from" line and the rollback/shipping direction from then on.
#
# Plain `sort` is correct: every field is fixed-width, so lexical and version
# order agree. That is why the sequence is zero-padded.
latest_tag() {
  local prefix="$1" tag
  git tag --list "${prefix}20*" | while read -r tag; do
    tag_is_valid "$prefix" "$tag" && printf '%s\n' "$tag"
  done | sort | tail -n1
}

# Tags matching the workflow trigger that CI will refuse. Normally empty; a
# non-empty list means someone pushed a tag by hand and it wants deleting.
invalid_tags() {
  local prefix="$1" tag
  git tag --list "${prefix}20*" | while read -r tag; do
    tag_is_valid "$prefix" "$tag" || printf '%s\n' "$tag"
  done
}

# %(*...) derefs the annotated tag to the commit it points at.
show_tags() {
  git for-each-ref --sort=-v:refname --count="$2" \
    --format='  %(align:20,left)%(refname:short)%(end) %(*objectname:short)  %(creatordate:format:%Y-%m-%d %H:%M)  %(*subject)' \
    "refs/tags/$1"
}

require_clean_tree() {
  git update-index -q --refresh   # drop stale stat info, else false positives
  git diff-index --quiet HEAD -- || die "dirty working tree — commit or stash first"
}

confirm() {
  local reply
  read -r -p "$1 [y/N] " reply </dev/tty || die "aborted"
  case "$reply" in
    y | Y) ;;
    *) die "aborted" ;;
  esac
}

cut_and_push() {
  local tag="$1" target="$2" message="$3"
  # Run the exact check CI runs, before pushing. CI is the enforcement point —
  # this is only so a bad tag fails here in a second instead of as a red
  # run, and so the two can never drift apart in what they consider valid.
  "$(git rev-parse --show-toplevel)/scripts/validate-release-tag.sh" "$tag" >/dev/null \
    || die "$tag would be rejected by the workflow; nothing pushed"
  git tag -a "$tag" -m "$message" "$target"
  # No --force, ever. If this tag already exists on the remote the server
  # rejects the push; drop the local tag so a retry starts from clean.
  git push --quiet "$REMOTE" "refs/tags/$tag" \
    || { git tag -d "$tag" >/dev/null; die "push rejected — $tag was not created"; }
}

case "${1:-status}" in

  status)
    git fetch --quiet --prune --tags "$REMOTE"
    echo
    echo "last prod tag cut: $(latest_tag "$PROD_PREFIX")"
    echo "  (that is what was last *sent* to prod — confirm the run went green"
    echo "   at $ACTIONS_URL before treating it as what is actually live)"
    echo
    echo "prod:"
    show_tags "$PROD_GLOB" 8
    echo
    echo "dev:"
    show_tags "$DEV_GLOB" 5
    echo

    ROGUE="$(
      invalid_tags "$PROD_PREFIX"
      invalid_tags "$DEV_PREFIX"
    )"
    if [ -n "$ROGUE" ]; then
      echo "warning: these tags match the workflow trigger but CI will reject them."
      echo "They were not cut by this script. They are ignored above, but delete"
      echo "them so they stop cluttering the log:"
      printf '%s\n' "$ROGUE" | sed 's/^/    /'
      echo
      printf '%s\n' "$ROGUE" | sed "s|^|    git push $REMOTE --delete refs/tags/|"
      echo
    fi

    echo "roll back with:  ./deploy.sh prod <one of the prod tags above>"
    echo
    ;;

  dev)
    TARGET_REF="${2:-HEAD}"
    if [ "$TARGET_REF" = HEAD ]; then require_clean_tree; fi
    TARGET="$(git rev-parse --verify "${TARGET_REF}^{commit}")"
    BRANCH="$(git rev-parse --abbrev-ref HEAD)"

    git fetch --quiet --prune --tags "$REMOTE"
    TAG="$(next_tag "$DEV_PREFIX")"

    # Deliberately no gates. Dev is where experiments go, so any commit on any
    # branch is fair game — pushing the tag carries the objects with it, so CI
    # can build a commit that lives on no remote branch at all.
    cut_and_push "$TAG" "$TARGET" "dev deploy $(date -u +%FT%TZ)
commit: $TARGET
branch: $BRANCH"

    echo "deploy: $TAG -> dev.my.fusestudio.net/sfx  $(git log -1 --format='%h %s' "$TARGET")"
    echo "        watch it at $ACTIONS_URL"
    ;;

  prod)
    TARGET_REF="${2:-HEAD}"
    if [ "$TARGET_REF" = HEAD ]; then require_clean_tree; fi
    TARGET="$(git rev-parse --verify "${TARGET_REF}^{commit}")"

    git fetch --quiet --prune --tags "$REMOTE"

    # $MAIN is linear and fast-forward only, so ancestry is the whole of "this
    # commit is really on $MAIN". It also means a rollback can tag an old
    # commit without checking anything out.
    git merge-base --is-ancestor "$TARGET" "refs/remotes/$REMOTE/$MAIN" \
      || die "$(git rev-parse --short "$TARGET") is not on $REMOTE/$MAIN — push and rebase it first"

    LIVE="$(latest_tag "$PROD_PREFIX")"
    LIVE_SHA=""
    if [ -n "$LIVE" ]; then LIVE_SHA="$(git rev-parse --verify "${LIVE}^{commit}")"; fi

    TAG="$(next_tag "$PROD_PREFIX")"
    DEV_TAGS="$(git tag --list "$DEV_GLOB" --points-at "$TARGET" | paste -sd, -)"

    echo
    echo "  from   ${LIVE:-(nothing tagged yet)}"
    echo "  to     $TAG   $(git log -1 --format='%h %s' "$TARGET")"
    echo "  on dev ${DEV_TAGS:-never — this exact commit has not been deployed to dev}"
    echo

    if [ "$TARGET" = "$LIVE_SHA" ]; then
      echo "  no code change — this re-runs the prod publish on the same commit."
      echo
    elif [ -n "$LIVE_SHA" ] && git merge-base --is-ancestor "$TARGET" "$LIVE_SHA"; then
      echo "  ROLLBACK. These commits come back OUT of production:"
      git --no-pager log --oneline --no-decorate "$TARGET..$LIVE_SHA" | sed 's/^/    - /'
      echo
      echo "  The older build republishes under its own version directory and"
      echo "  index.html points back at it. Nothing server-side changes, but"
      echo "  check the Laravel side (compile endpoint, CSP) still suits it."
      echo
    elif [ -n "$LIVE_SHA" ]; then
      echo "  Shipping:"
      git --no-pager log --oneline --no-decorate "$LIVE_SHA..$TARGET" | sed 's/^/    + /'
      echo
    fi

    confirm "deploy $TAG to my.fusestudio.net/sfx?"

    cut_and_push "$TAG" "$TARGET" "prod deploy $(date -u +%FT%TZ)
commit:   $TARGET
previous: ${LIVE:-none}
on dev:   ${DEV_TAGS:-never}"

    echo "deploy: $TAG -> my.fusestudio.net/sfx  $(git log -1 --format='%h %s' "$TARGET")"
    echo "        watch it at $ACTIONS_URL"
    ;;

  *)
    die "usage: deploy.sh <status|dev|prod> [commit-ish]"
    ;;

esac
