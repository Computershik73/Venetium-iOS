#!/bin/bash
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
# Development helper for the patch series: the Chromium tree is a git
# repository that tracks only the files a patch touches (tools/apply-patches.sh
# sets it up), so each change is recorded on top of the files' pristine state.
#
#   tools/vt.sh track FILE...   record the state of files about to be edited
#                               (paths relative to the tree)
#   tools/vt.sh new FILE...     files the change adds
#   tools/vt.sh diff            the change so far
#   tools/vt.sh save NAME [PATH...]
#                               writes the change (to PATHs only, if given) to
#                               patches/ios/NNNN-NAME.patch, NNNN being the next
#                               free number, and commits it
set -e
source "$(dirname "$0")/env.sh"
cd "$VI_SRC"
git_() { git -c user.name=vi -c user.email=vi@localhost "$@"; }

cmd="$1"
shift || true
case "$cmd" in
  track)
    for f in "$@"; do
      if ! git ls-files --error-unmatch "$f" > /dev/null 2>&1; then
        git_ add -f "$f"
      fi
    done
    if ! git diff --cached --quiet; then
      git_ commit -q -m "track: $*"
    fi
    ;;
  new)
    git_ add -f -N "$@"
    ;;
  diff)
    git diff
    ;;
  save)
    name="$1"
    shift
    [ -n "$name" ] || { echo "save NAME [PATH...]" >&2; exit 1; }
    dir="$VI_ROOT/patches/ios"
    mkdir -p "$dir"
    last="$(ls "$dir" 2> /dev/null | sed -n 's/^\([0-9]\{4\}\)-.*/\1/p' | sort | tail -1)"
    n="$(printf '%04d' $((10#${last:-0} + 1)))"
    git diff --binary -- "$@" > "$dir/$n-$name.patch"
    [ -s "$dir/$n-$name.patch" ] || { rm "$dir/$n-$name.patch"; echo "nothing to save" >&2; exit 1; }
    # (Only files the repository knows: a PATH may be a directory of thousands.)
    git_ add -u -- "$@"
    git_ commit -q -m "$n-$name"
    echo "patches/ios/$n-$name.patch"
    ;;
  *)
    sed -n '2,13p' "$0"
    exit 1
    ;;
esac
