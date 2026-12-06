#!/usr/bin/env bash
# Copy v-imgui (Dear ImGui + ImPlot for V, module `imgui`) at a stated commit into vmodules/imgui/
# and record the commit in vmodules/imgui/VENDORED. The copy is never edited: to change it, vendor
# another commit. Left out: its tests, examples, coverage records, code generators and CI.
#
# It lives under vmodules/ and the GUI is built with VMODULES pointing there (scripts/run_gui.sh),
# as v-imgui's own Makefile builds it: found through -path instead, V refuses its empty flag enums.
# `make -C vmodules/imgui` puts the native libraries in vmodules/imgui/build/ (git-ignored).
#
#   scripts/vendor_vimgui.sh <full commit sha> [v-imgui checkout or URL]
set -euo pipefail
commit=${1:?usage: vendor_vimgui.sh <commit> [v-imgui checkout or URL]}
src=${2:-https://github.com/MartenH/v-imgui}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q
# a local checkout is accepted only as a copy of the public repository, and the commit is then
# fetched from that repository: a path on this machine or a commit not pushed never goes into VENDORED
public=https://github.com/MartenH/v-imgui
if [ -d "$src" ]; then
	origin=$(git -C "$src" remote get-url origin | sed -e 's#^git@github.com:#https://github.com/#' -e 's#\.git$##')
	if [ "$origin" != "$public" ]; then
		echo "$src: its origin is not $public; vendor from that URL instead" >&2
		exit 1
	fi
	src=$public
fi
git -C "$work" fetch -q --depth=1 "$src" "$commit"
full=$(git -C "$work" rev-parse FETCH_HEAD)
git -C "$work" checkout -q FETCH_HEAD -- .
rm -rf "$work/.git" "$work/.github" "$work/tests" "$work/testing" "$work/examples" "$work/coverage" \
	"$work/tools" "$work/COVERAGE.md" "$work/PLAN.md" "$work/CONTRIBUTING.md"
find "$work" -name '*_test.v' -delete
rm -rf "$root/vmodules/imgui"
mkdir -p "$root/vmodules"
cp -R "$work" "$root/vmodules/imgui"
printf 'v-imgui %s\nsource %s\nThe module at that commit, without its tests, examples, generators and CI. Do not edit; re-vendor.\n' \
	"$full" "$src" > "$root/vmodules/imgui/VENDORED"
echo "vendored v-imgui ${full}"
