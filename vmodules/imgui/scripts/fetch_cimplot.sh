#!/bin/sh
# fetch_cimplot.sh - check out the pinned cimplot (and its ImPlot submodule) into
# build/cimplot. Idempotent: does nothing when the pinned commits are already there.
# cimplot's C API is generated against cimgui, so this pin goes with the one in
# fetch_cimgui.sh: bump them together and run `make gen`.
#
# Environment:
#   CIMPLOT_SRC  a local cimplot clone to fetch from instead of GitHub (its implot
#                submodule is used too, when it has one). Saves the network round trip.
#   CIMPLOT_URL  the cimplot remote (default https://github.com/cimgui/cimplot.git)
#   IMPLOT_URL   the ImPlot remote (default: the URL in cimplot's .gitmodules)
set -eu

# Pinned versions.
CIMPLOT_REV=999ce3e173aa0d7b5a3d08d6727dda028b7e8e25  # cimplot for ImPlot 1.1 WIP
IMPLOT_REV=1351ab2c46d7a05a60f3533047bfba8a953520a1   # epezent/implot

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/build/cimplot"

have_rev() { # dir rev
	[ -e "$1/.git" ] && [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" = "$2" ]
}

if have_rev "$DEST" "$CIMPLOT_REV" && have_rev "$DEST/implot" "$IMPLOT_REV"; then
	exit 0
fi

CIMPLOT_URL="${CIMPLOT_URL:-https://github.com/cimgui/cimplot.git}"
if [ -n "${CIMPLOT_SRC:-}" ]; then
	CIMPLOT_URL="$(cd "$CIMPLOT_SRC" && pwd)"
	if [ -z "${IMPLOT_URL:-}" ] && [ -e "$CIMPLOT_URL/implot/.git" ]; then
		IMPLOT_URL="$CIMPLOT_URL/implot"
	fi
fi

echo "fetching cimplot $CIMPLOT_REV from $CIMPLOT_URL"
mkdir -p "$DEST"
if [ ! -e "$DEST/.git" ]; then
	git -C "$DEST" init -q
	git -C "$DEST" remote add origin "$CIMPLOT_URL"
else
	git -C "$DEST" remote set-url origin "$CIMPLOT_URL"
fi
case "$CIMPLOT_URL" in
	http*|git@*|ssh:*) git -C "$DEST" fetch -q --depth 1 origin "$CIMPLOT_REV" ;;
	*) git -C "$DEST" fetch -q origin "$CIMPLOT_REV" ;;
esac
git -C "$DEST" -c advice.detachedHead=false checkout -q --force "$CIMPLOT_REV"

if [ -n "${IMPLOT_URL:-}" ]; then
	git -C "$DEST" config submodule.implot.url "$IMPLOT_URL"
fi
echo "fetching ImPlot $IMPLOT_REV"
case "${IMPLOT_URL:-https:}" in
	http*|git@*|ssh:*) git -C "$DEST" submodule update -q --init --depth 1 implot ;;
	*) git -C "$DEST" -c protocol.file.allow=always submodule update -q --init implot ;;
esac

if ! have_rev "$DEST/implot" "$IMPLOT_REV"; then
	echo "error: build/cimplot/implot is at $(git -C "$DEST/implot" rev-parse HEAD), expected $IMPLOT_REV" >&2
	exit 1
fi
echo "cimplot ready in $DEST"
