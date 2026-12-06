#!/bin/sh
# fetch_deps.sh - check out the pinned GLFW and FreeType into build/glfw and
# build/freetype. On Windows and macOS the native build compiles both into static
# libraries (build/libglfw3.a, build/libfreetype.a), so that programs need nothing but
# the C compiler; Linux uses the system's packages instead and does not call this.
# Idempotent: does nothing when the pinned commits are already there.
#
# Environment:
#   GLFW_SRC      a local GLFW clone to fetch from instead of GitHub
#   FREETYPE_SRC  a local FreeType clone to fetch from instead of GitHub
#   GLFW_URL      the GLFW remote (default https://github.com/glfw/glfw.git)
#   FREETYPE_URL  the FreeType remote (default https://github.com/freetype/freetype.git,
#                 the official mirror of https://gitlab.freedesktop.org/freetype/freetype)
set -eu

# Pinned versions (bump them here; native.mk lists the source files of each).
GLFW_REV=d9d6f0f1f967807ffade6598ea9a631ebaf37a56      # GLFW 3.5.1 (tag 3.5.1)
FREETYPE_REV=0a0221a1347e2f1e07c395263540026e9a0aa7c7  # FreeType 2.14.3 (tag VER-2-14-3)

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

have_rev() { # dir rev
	[ -e "$1/.git" ] && [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" = "$2" ]
}

fetch() { # name dest rev url
	if have_rev "$2" "$3"; then
		return 0
	fi
	echo "fetching $1 $3 from $4"
	mkdir -p "$2"
	if [ ! -e "$2/.git" ]; then
		git -C "$2" init -q
		git -C "$2" remote add origin "$4"
	else
		git -C "$2" remote set-url origin "$4"
	fi
	case "$4" in
		http*|git@*|ssh:*) git -C "$2" fetch -q --depth 1 origin "$3" ;;
		*) git -C "$2" fetch -q origin "$3" ;;
	esac
	git -C "$2" -c advice.detachedHead=false checkout -q --force "$3"
	if ! have_rev "$2" "$3"; then
		echo "error: $2 is at $(git -C "$2" rev-parse HEAD), expected $3" >&2
		exit 1
	fi
	echo "$1 ready in $2"
}

local_or() { # local-clone default-url
	if [ -n "$1" ]; then
		(cd "$1" && pwd)
	else
		echo "$2"
	fi
}

fetch GLFW "$ROOT/build/glfw" "$GLFW_REV" \
	"$(local_or "${GLFW_SRC:-}" "${GLFW_URL:-https://github.com/glfw/glfw.git}")"
fetch FreeType "$ROOT/build/freetype" "$FREETYPE_REV" \
	"$(local_or "${FREETYPE_SRC:-}" "${FREETYPE_URL:-https://github.com/freetype/freetype.git}")"
