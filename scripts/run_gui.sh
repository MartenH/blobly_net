#!/bin/sh
# run_gui.sh — build + run the GUI app (cmd/blobly_net) on Linux/WSL AND Windows.
# Dear ImGui + ImPlot through v-imgui (vendored at vmodules/imgui), under the `vgui` facade in libs/vgui.
#
# ONE script for both platforms AND the ONE build recipe: .github/workflows/{ci,windows}.yml
# both call it, so a CI build and a developer's build cannot drift apart.
#
# On Windows run it from Git Bash, or from the dedicated MSYS2 bash. The script cd's to the repo
# itself, so give it an ABSOLUTE path and the caller's cwd stops mattering:
#   /c/dev/msys64-ct/usr/bin/bash.exe --login -c /c/dev/blobly_net/scripts/run_gui.sh
# Do NOT lean on CHERE_INVOKING to hold the cwd: the dedicated MSYS2's /etc/profile does not
# honour it, so a --login shell starts in $HOME and a RELATIVE path is simply not found.
# On Linux/WSL just run it directly.
#
#   scripts/run_gui.sh                       # build + run (driver-free sim by default)
#   DEPS=1 scripts/run_gui.sh                # reinstall v-imgui's native libraries
#   RUN=0 scripts/run_gui.sh                 # build only -> build/blobly_net[.exe]
#   RELEASE=1 RUN=0 scripts/run_gui.sh       # the release build: C optimised (-O2), what CI and
#                                             #   the bundles build; ~110 s against ~30 s
#   DBG=1 RUN=0 scripts/run_gui.sh           # build with -g (asserts on) for gdb
#   NO_PARALLEL=1 scripts/run_gui.sh         # serialise the C compile (V's -no-parallel), which
#                                             #   the Windows CI runner builds with
#   BLOBLY_PROJECT=projects/doip-demo.blobnet scripts/run_gui.sh
#
# Prereqs (one-time) — these mirror what CI installs on a clean runner; see the README's
# Dependencies section, and .github/workflows/{ci,windows}.yml as the source of truth:
#   Linux/WSL : sudo apt install g++ make curl pkg-config libglfw3-dev libfreetype-dev libgl1-mesa-dev
#   Windows   : the dedicated C:\dev\msys64-ct with
#               pacman -S --needed git make mingw-w64-ucrt-x86_64-{gcc,pkgconf}
#               (UCRT64, not MINGW64: the two link different C runtimes, and v-imgui's
#               Windows libraries, GLFW and FreeType included, are built for UCRT64)
# The native libraries are v-imgui's prebuilt package of the vendored release, fetched once into
# vmodules/imgui/build/ (git-ignored); `make -C vmodules/imgui` builds them from source instead
# where no package fits.
set -e
# On Windows run this from Git Bash or a MSYS2 UCRT64 context, so coreutils + gcc are on PATH.
# Capture the CALLER's directory before moving: a project path given on the command line is
# relative to where the user ran this from, not to the repo root (codex #65 r4).
CALLER_PWD="$PWD"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HERE"
# Convenience: if the first arg is a .blobnet project (not a .v target), open THAT
# project instead of the sim-demo default. So `run_gui.sh path/to/system_full.blobnet`
# launches straight into that system. A .v arg still overrides the target as before.
target="${1:-cmd/blobly_net/}"
case "$target" in
	*.blobnet)
		# resolve against the caller's directory, since we have already cd'd to the repo root
		case "$target" in
		/*) ;;
		*) target="$CALLER_PWD/$target" ;;
		esac
		export BLOBLY_PROJECT="$target"
		target="cmd/blobly_net/"
		;;
esac

# --- platform: pin the dedicated mingw toolchain + v.exe on Windows/MSYS2 --------------
case "$(uname -s)" in
	MINGW* | MSYS* | CYGWIN*)
		# Dedicated toolchain lives BESIDE the repo (…/msys64-ct and …/v, per the project's
		# C:\dev layout convention — repo at C:\dev\blobly_net, MSYS2 at C:\dev\msys64-ct).
		# Derive it rather than hardcoding C:\dev; override with MSYS2_CT= / V= if yours live
		# elsewhere. WALK UP to find it: a git worktree — the workflow CLAUDE.md mandates —
		# sits at <repo>/.claude/worktrees/<name>, so "beside the repo" is four levels up, not
		# one, and deriving from the immediate parent finds nothing there.
		parent="$(cd "$HERE/.." && pwd)"
		d="$parent"
		# BOUNDED, and not by "the parent stopped changing". On MSYS2 `cd /.. && pwd` prints
		# `//` and `cd //.. && pwd` prints `/`, so at the root the two spellings alternate
		# forever and a plain nd != d test never fires. On a runner, where no msys64-ct exists
		# anywhere above the checkout, that spun silently until the job's 60-minute timeout
		# killed it — no output, no error, just a hung build. The hop limit is what makes a
		# hang impossible; the root and no-change cases below merely stop it sooner.
		hops=0
		while [ ! -d "$d/msys64-ct" ] && [ "$hops" -lt 12 ]; do
			hops=$((hops + 1))
			nd="$(cd "$d/.." 2>/dev/null && pwd)" || break
			case "$nd" in
				"$d" | / | //) break ;;        # the root, in either of its spellings
			esac
			d="$nd"
		done
		[ -d "$d/msys64-ct" ] && parent="$d"
		ct="${MSYS2_CT:-$parent/msys64-ct}"
		# Only prepend a toolchain that is actually there. CI installs UCRT64 via setup-msys2
		# (already on PATH, and no sibling msys64-ct exists); prepending a missing directory
		# would be silently useless there and hides a mistyped MSYS2_CT here.
		if [ -x "$ct/ucrt64/bin/gcc.exe" ]; then
			export PATH="$ct/ucrt64/bin:$PATH"             # gcc + static glfw/freetype libs
		fi
		if ! command -v gcc >/dev/null 2>&1; then
			echo "run_gui.sh: no gcc on PATH and no UCRT64 at $ct/ucrt64/bin" >&2
			echo "  install the dedicated MSYS2 (see Prereqs above) or set MSYS2_CT=" >&2
			exit 1
		fi
		# WHICH COMPILER WILL BUILD THIS, not where msys64-ct is: a UCRT64 shell from another MSYS2
		# is fine, and a MINGW64 gcc first on PATH is not, whichever directory it came from.
		if ! printf '#include <stdio.h>\n' | gcc -dM -E - 2>/dev/null | grep -q '^#define _UCRT'; then
			echo "run_gui.sh: gcc on PATH does not build for UCRT, but the Windows build is UCRT64 (CI's). Install it:" >&2
			echo "  pacman -S --needed make mingw-w64-ucrt-x86_64-{gcc,pkgconf}" >&2
			echo "  into $ct, or run from an MSYS2 UCRT64 shell" >&2
			exit 1
		fi
		export TMP="${TMP:-/tmp}" TEMP="${TEMP:-/tmp}"     # writable temp (not C:\Windows) for gcc
		# The pinned V is minted for C:\v-ct (scripts/mint_windows_v.sh, windows.yml); an older
		# checkout-side C:\dev\v is the fallback, then `v` on PATH.
		if [ -z "${V:-}" ]; then
			for c in /c/v-ct/v.exe "$parent/v/v.exe"; do
				if [ -x "$c" ]; then
					V="$c"
					break
				fi
			done
		fi
		[ -x "${V:-}" ] || V=v
		;;
	*)
		V="${V:-v}"
		;;
esac

# 1. v-imgui's native libraries (Dear ImGui, ImPlot; GLFW and FreeType too on Windows) into
#    vmodules/imgui/build/: its prebuilt package when it fits, else built from source. A second run
#    does nothing. DEPS=1 removes them first.
[ "${DEPS:-0}" = "1" ] && make -C vmodules/imgui --no-print-directory clean
make -C vmodules/imgui --no-print-directory V="$V"

# 2. build (+ run). v-imgui's #flags carry the link line; in-proc bus needs -enable-globals.
#    DBG=1 adds -g (source-level symbols for gdb). imgui is found through VMODULES, as v-imgui's
#    own Makefile finds it: through -path, V refuses its empty flag enums. VMODULES replaces
#    ~/.vmodules for this build; the app needs no module from there.
case "$(uname -s)" in
	MINGW* | MSYS* | CYGWIN*) VMODULES="$(cygpath -m "$HERE/vmodules")" ;;
	*) VMODULES="$HERE/vmodules" ;;
esac
export VMODULES
set -- -cc gcc -enable-globals -path "@vlib|libs|@vmodules"
[ "${DBG:-0}" = "1" ] && set -- "$@" -g
# The release flavour: gcc -O2 runs the engine 1.2-3x faster (decode, DBC parse, a .log or MF4 read)
# at ~4x the C compile. -cflags, never -prod: -prod is a different program (`$if prod`, its own GC
# build) and carries docs/known_issues.md's first entry.
# DBG=1 wins: a gdb build with its variables optimised away is no debug build.
[ "${RELEASE:-0}" = "1" ] && [ "${DBG:-0}" != "1" ] && set -- "$@" -cflags -O2
# Serialised C compile. The Windows CI runner builds with this; keep it a knob rather than a
# platform default so a local Windows build still gets the parallel (much faster) path.
[ "${NO_PARALLEL:-0}" = "1" ] && set -- "$@" -no-parallel
if [ "${RUN:-1}" = "0" ]; then
	mkdir -p build
	out="build/blobly_net"
	[ "${DBG:-0}" = "1" ] && out="build/blobly_net_dbg"
	exec "$V" "$@" -o "$out" "$target"
else
	export BLOBLY_PROJECT="${BLOBLY_PROJECT:-projects/sim-demo.blobnet}"
	exec "$V" "$@" run "$target"
fi
