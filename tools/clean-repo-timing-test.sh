#!/usr/bin/env bash
# Times a first build: clones this repository's HEAD into copycopy, with no
# assets and nothing built, and runs `zig build` there with a Zig cache of
# its own (copycopy-cache, which is kept: delete it for a wholly cold run).
# The clone is left to look at, and is replaced on the next run. Only what
# is committed is cloned. Arguments go to `zig build`. Each command is
# shown as it is run (-x), and none is asked to be quiet.
set -euxo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
clone="$repo/copycopy"
cache="$repo/copycopy-cache"

rm -rf "$clone"
git clone "$repo" "$clone"

cd "$clone"
time zig build --global-cache-dir "$cache" "$@"
