#!/bin/sh
# install_v.sh - build V from source at a given commit (or branch) into a directory.
# CI uses it for each V version of its matrix; it also works locally, for example to
# try a V version without touching the V you normally use.
#
#   scripts/install_v.sh <ref> <dir>
#
# <ref> is a full commit hash or a branch name (master). V bootstraps from a C snapshot
# of itself (github.com/vlang/vc); a commit of V is built from the snapshot made from
# that commit when vc has one (its subject names the V commit), else from the newest
# snapshot made before it, so an older V does not depend on the newest snapshot still
# being able to compile it. Prints the V commit.
#
# Environment:
#   V_URL   the V remote (default https://github.com/vlang/v)
#   VC_URL  the vc remote (default https://github.com/vlang/vc)
set -eu

if [ $# -ne 2 ]; then
	echo "usage: $0 <ref> <dir>" >&2
	exit 2
fi
REF="$1"
DEST="$2"
V_URL="${V_URL:-https://github.com/vlang/v}"
VC_URL="${VC_URL:-https://github.com/vlang/vc}"

mkdir -p "$DEST"
if [ ! -e "$DEST/.git" ]; then
	git -C "$DEST" init -q
	git -C "$DEST" remote add origin "$V_URL"
fi
git -C "$DEST" fetch -q --depth 1 origin "$REF"
git -C "$DEST" -c advice.detachedHead=false checkout -q --force FETCH_HEAD
SHA="$(git -C "$DEST" rev-parse HEAD)"
echo "V $SHA ($REF)"

rm -rf "$DEST/vc"
git clone -q --filter=blob:none "$VC_URL" "$DEST/vc"
VC_SHA="$(git -C "$DEST/vc" log -1 --format=%H --grep="\[v:master\] $SHA" || true)"
if [ -n "$VC_SHA" ]; then
	echo "vc snapshot $VC_SHA (made from V $SHA)"
	git -C "$DEST/vc" -c advice.detachedHead=false checkout -q "$VC_SHA"
else
	VC_SHA="$(git -C "$DEST/vc" log -1 --format=%H --before="$(git -C "$DEST" log -1 --format=%cI)")"
	echo "vc has no snapshot of V $SHA; using the newest one made before it, $VC_SHA"
	git -C "$DEST/vc" -c advice.detachedHead=false checkout -q "$VC_SHA"
fi

# `make` would update vc to its newest snapshot; fetch tcc on its own, then build with
# local=1 so that the chosen vc snapshot is used.
make -C "$DEST" latest_tcc
make -C "$DEST" local=1
"$DEST/v" version
