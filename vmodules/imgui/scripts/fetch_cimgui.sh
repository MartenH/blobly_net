#!/bin/sh
# fetch_cimgui.sh - check out the pinned cimgui (and its Dear ImGui submodule) into
# build/cimgui. Idempotent: does nothing when the pinned commits are already there.
#
# Environment:
#   CIMGUI_SRC   a local cimgui clone to fetch from instead of GitHub (its imgui
#                submodule is used too, when it has one). Saves the network round trip.
#   CIMGUI_URL   the cimgui remote (default https://github.com/cimgui/cimgui.git)
#   IMGUI_URL    the Dear ImGui remote (default: the URL in cimgui's .gitmodules)
set -eu

# Pinned versions. Bumping these and running `make gen` is how Dear ImGui is upgraded.
CIMGUI_REV=053280dfff63a74cc56a3e493671bee4bb6c60e4  # cimgui for Dear ImGui 1.92.8 (docking)
IMGUI_REV=b61e56346a92cfcaf1f43a545ca37b0b32239654   # ocornut/imgui docking, 1.92.8

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/build/cimgui"

have_rev() { # dir rev
	[ -e "$1/.git" ] && [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" = "$2" ]
}

if have_rev "$DEST" "$CIMGUI_REV" && have_rev "$DEST/imgui" "$IMGUI_REV"; then
	exit 0
fi

CIMGUI_URL="${CIMGUI_URL:-https://github.com/cimgui/cimgui.git}"
if [ -n "${CIMGUI_SRC:-}" ]; then
	CIMGUI_URL="$(cd "$CIMGUI_SRC" && pwd)"
	if [ -z "${IMGUI_URL:-}" ] && [ -e "$CIMGUI_URL/imgui/.git" ]; then
		IMGUI_URL="$CIMGUI_URL/imgui"
	fi
fi

echo "fetching cimgui $CIMGUI_REV from $CIMGUI_URL"
mkdir -p "$DEST"
if [ ! -e "$DEST/.git" ]; then
	git -C "$DEST" init -q
	git -C "$DEST" remote add origin "$CIMGUI_URL"
else
	git -C "$DEST" remote set-url origin "$CIMGUI_URL"
fi
case "$CIMGUI_URL" in
	http*|git@*|ssh:*) git -C "$DEST" fetch -q --depth 1 origin "$CIMGUI_REV" ;;
	*) git -C "$DEST" fetch -q origin "$CIMGUI_REV" ;;
esac
git -C "$DEST" -c advice.detachedHead=false checkout -q --force "$CIMGUI_REV"

if [ -n "${IMGUI_URL:-}" ]; then
	git -C "$DEST" config submodule.imgui.url "$IMGUI_URL"
fi
echo "fetching Dear ImGui $IMGUI_REV"
case "${IMGUI_URL:-https:}" in
	http*|git@*|ssh:*) git -C "$DEST" submodule update -q --init --depth 1 imgui ;;
	*) git -C "$DEST" -c protocol.file.allow=always submodule update -q --init imgui ;;
esac

if ! have_rev "$DEST/imgui" "$IMGUI_REV"; then
	echo "error: build/cimgui/imgui is at $(git -C "$DEST/imgui" rev-parse HEAD), expected $IMGUI_REV" >&2
	exit 1
fi
echo "cimgui ready in $DEST"
