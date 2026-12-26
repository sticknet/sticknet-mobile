#!/usr/bin/env bash
# Copies the iOS Stick protocol library from the stick-protocol repository into this module.
#
# The library has no registry; the repository is its only source and this directory a copy of it, so the copy is
# never edited by hand. Usage:
#
#   scripts/sync-ios-lib.sh [<path to stick-protocol checkout>] [<git ref, default: the checkout's HEAD>]
#
# The checkout is switched to <ref> for the copy and restored afterwards. One difference is kept on purpose: the
# `Serializable` protocol is called `SPSerializable` here, because another pod in the app declares a `Serializable`.
# The ref and commit copied are recorded in StickProtocolLib/VERSION.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
upstream="${1:-$here/../stick-protocol}"
ref="${2:-}"
dest="$here/modules/stick-protocol/ios/StickProtocolLib"
src="$upstream/ios/StickProtocol/StickProtocol"

[ -d "$src" ] || { echo "no library at $src" >&2; exit 1; }
[ -z "$(git -C "$upstream" status --porcelain -- ios/StickProtocol/StickProtocol)" ] || { echo "the library checkout has uncommitted changes" >&2; exit 1; }

restore=""
if [ -n "$ref" ]; then
  restore="$(git -C "$upstream" rev-parse --abbrev-ref HEAD)"
  [ "$restore" != "HEAD" ] || restore="$(git -C "$upstream" rev-parse HEAD)"
  git -C "$upstream" checkout -q "$ref"
fi
commit="$(git -C "$upstream" rev-parse HEAD)"
described="$(git -C "$upstream" describe --tags --always --match 'ios-*' HEAD 2>/dev/null || echo "$commit")"

rsync -a --delete --exclude '.DS_Store' "$src/" "$dest/"

# The one deliberate difference from upstream.
mv "$dest/Models/Serializable.h" "$dest/Models/SPSerializable.h"
grep -rl 'Serializable' "$dest" | while read -r file; do
  perl -pi -e 's/(?<![A-Za-z])Serializable\b/SPSerializable/g; s/SPSPSerializable/SPSerializable/g' "$file"
done

printf 'Copied from sticknet/stick-protocol ios/StickProtocol/StickProtocol at %s (%s) by scripts/sync-ios-lib.sh. Do not edit.\n' "$described" "$commit" > "$dest/VERSION"

if [ -n "$restore" ]; then
  git -C "$upstream" checkout -q "$restore"
fi
echo "synced $described ($commit) into $dest"
