#!/bin/sh
# check_cmds.sh — type-check EVERY cmd/ entry point, for EVERY OS target, from one machine.
#
# Nothing else in CI compiles a CLI tool: `v test blobly/` covers the engine and runtests.sh
# runs the Lua suites through the headless runner. So a rename in blobly/ could break any of
# the tools in cmd/ and the build stayed green — #217 retired a helper and broke cmd/vectorcheck,
# the tool you reach for when you suspect the HARDWARE, and two smoke tools sat broken on
# Windows for months (#220). `-check` stops before C: no GLFW, no FreeType, no linker, so both
# targets run from either runner in under a minute.
#
#   V=/path/to/v             the compiler (default: `v` on PATH)
#   CHECK_OS="linux windows macos" targets to check (default: all three)
#   CHECK_JOBS=N             checks at once (default: one per core, at most 8)
set -u
V="${V:-v}"
targets="${CHECK_OS:-linux windows macos}"
cd "$(dirname "$0")/.." || exit 2
# the GUI imports v-imgui, vendored at vmodules/imgui and found through VMODULES as scripts/run_gui.sh
# finds it (-check reads only its V files, so its native libraries need not be installed)
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*) VMODULES="$(cygpath -m "$PWD/vmodules")" ;;
*) VMODULES="$PWD/vmodules" ;;
esac
export VMODULES
jobs="${CHECK_JOBS:-}"
if [ -z "$jobs" ]; then
	jobs="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)"
	[ "$jobs" -le 8 ] || jobs=8
fi
case "$jobs" in
0* | *[!0-9]*) echo "check_cmds: CHECK_JOBS is a number above 0, not '$jobs'" >&2; exit 2 ;;
esac
out="$(mktemp -d)" || exit 2
trap 'rm -rf "$out"' EXIT
trap 'exit 130' INT TERM # dash runs no EXIT trap for a signal
export V out
# one check: its output into a file, and a second file only where it passed
for d in cmd/*/; do
	for os in $targets; do printf '%s %s\n' "$os" "${d%/}"; done
done | xargs -n 2 -P "$jobs" sh -c '
	log="$out/$(basename "$2").$1"
	"$V" -os "$1" -enable-globals -path "@vlib|libs|@vmodules" -check "$2" >"$log" 2>&1 && : >"$log.ok"
	exit 0' check
fail=0
n=0
# judged by what each check left, so one that never ran is a failure too
for d in cmd/*/; do
	d="${d%/}"
	for os in $targets; do
		n=$((n + 1))
		log="$out/$(basename "$d").$os"
		if [ ! -e "$log.ok" ]; then
			fail=$((fail + 1))
			printf 'FAIL %s (-os %s)\n' "$d" "$os"
			cat "$log"
		fi
	done
done
# and one class -check cannot see: C's int is 32 bits and V3's 64, so an `&int` in a C declaration
# hands C half a value wherever V3 does not copy it through a C int itself (a forwarded pointer,
# an escaped local, an array). C's int* is `&i32` (docs/known_issues.md).
n=$((n + 1))
if bad=$(grep -rnE --include='*.v' '^[[:space:]]*(pub )?fn C\.[A-Za-z0-9_.]+\(.*&int\b' cmd blobly libs); then
	echo "FAIL fn C. declarations taking &int (a C int* is &i32):"
	echo "$bad"
	fail=$((fail + 1))
fi
# and $embed_file, which V3 does not embed outside -prod: it records the BUILD machine's path and
# reads that file at run time, panicking wherever the build tree is absent -- every user's machine.
# The shipped build is not -prod (#284), so one such constant killed the Windows bundle before its
# first frame (#455). Spell the bytes out instead (cmd/blobly_net/assets/gen.vsh).
# Comment lines are skipped (the reason is written down in several); grep exiting 2 is a FAILED
# scan, not a clean one.
n=$((n + 1))
# The TOKEN, not one spelling of the call: V takes `$embed_file ('x')`, and a call split after
# the name, alike (codex #456 r1).
# The vendored libraries too: a re-vendor must not bring one back.
hits=$(grep -rnE --include='*.v' --exclude-dir=build '\$embed_file([^A-Za-z0-9_]|$)' cmd blobly libs arxmodel flatxml)
st=$?
if [ "$st" -gt 1 ]; then
	echo "FAIL the \$embed_file scan itself (grep exit $st)"
	fail=$((fail + 1))
elif bad=$(printf '%s\n' "$hits" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//') && [ -n "$hits" ]; then
	echo "FAIL \$embed_file (V3 reads it from the build tree at run time outside -prod):"
	echo "$bad"
	fail=$((fail + 1))
fi
# and a local alias of a `mut` receiver or parameter: inside `fn (mut app App) f()`, `ap := app` is
# a COPY of the struct under V3 (`&app`, `fn [app]`, `spawn g(app)`, `unsafe { app }` share it).
# Handed to a closure on another thread it is a pointer into that thread's stack: the CAN
# diagnostic press crashed that way. The rule is scripts/mut_alias.awk (its fixtures:
# mut_alias_test.sh). A scan that cannot run is a FAILED check, not a clean one.
n=$((n + 1))
if ! files=$(find cmd blobly libs arxmodel flatxml -name '*.v' -not -path '*/build/*' -not -name '*_test.v'); then
	echo "FAIL the mut-alias scan could not list the sources"
	fail=$((fail + 1))
elif ! bad=$(printf '%s\n' "$files" | xargs awk -f scripts/mut_alias.awk); then
	echo "FAIL the mut-alias scan itself (awk)"
	fail=$((fail + 1))
elif [ -n "$bad" ]; then
	echo "FAIL a local alias of a mut receiver/parameter is a COPY under V3; spell it := &<name>"
	echo "     (or mark a deliberate snapshot with // copy:):"
	echo "$bad"
	fail=$((fail + 1))
fi
printf '%d checks, %d failed\n' "$n" "$fail"
[ "$fail" -eq 0 ]
