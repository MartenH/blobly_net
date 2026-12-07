#!/bin/sh
# vimgui_licenses.sh <dest-dir> — the licence texts of v-imgui and of what its libraries in
# vmodules/imgui/build were built from, into <dest-dir> (a bundle's licenses/). One list for the
# release bundles (scripts/stage_bundle.sh) and CI's Linux binary (.github/workflows/ci.yml).
#
# From build/licenses/ when the libraries are v-imgui's prebuilt package, else from the sources a
# build from source fetched into build/ (the names v-imgui's own packaging gives them). GLFW and
# FreeType only on Windows, where v-imgui links them statically; on Linux they are the
# distribution's shared libraries. Fails on any text it cannot find.
set -eu
dest="${1:?usage: vimgui_licenses.sh <dest-dir>}"
vim="$(cd "$(dirname "$0")/.." && pwd)/vmodules/imgui"
b="$vim/build"
mkdir -p "$dest"
# one text: its name in a package's licenses/, its path in a source build, its name in <dest-dir>
take() {
	if [ -s "$b/licenses/$1" ]; then
		cp "$b/licenses/$1" "$dest/$3"
	elif [ -s "$b/$2" ]; then
		cp "$b/$2" "$dest/$3"
	else
		echo "vimgui_licenses: no $1 in $b/licenses or $b/$2 (run make -C vmodules/imgui)" >&2
		exit 1
	fi
}
cp "$vim/LICENSE" "$dest/v-imgui-LICENSE.txt"
cp "$vim/THIRD_PARTY_NOTICES.md" "$dest/v-imgui-THIRD_PARTY_NOTICES.md"
take dear-imgui.txt cimgui/imgui/LICENSE.txt dear-imgui-LICENSE.txt
take cimgui.txt cimgui/LICENSE cimgui-LICENSE.txt
take implot.txt cimplot/implot/LICENSE implot-LICENSE.txt
take cimplot.txt cimplot/LICENSE cimplot-LICENSE.txt
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*)
	take glfw.txt glfw/LICENSE.md glfw-LICENSE.txt
	take freetype-LICENSE.txt freetype/LICENSE.TXT freetype-LICENSE.txt
	take freetype-FTL.txt freetype/docs/FTL.TXT freetype-FTL.txt
	;;
esac
