#!/bin/sh
# prebuilt.sh - the prebuilt native libraries of a v-imgui release.
#
#   scripts/prebuilt.sh install         install the prebuilt package of this version into
#                                       build/, if it fits this checkout (`make` runs this
#                                       first and builds from source when it fails)
#   scripts/prebuilt.sh package <dir>   pack the libraries that `make native` built into
#                                       <dir>/vimgui-<version>-<platform>.tar.gz (CI)
#   scripts/prebuilt.sh platform        print this platform's name ('' when none is built)
#   scripts/prebuilt.sh version         print the version in v.mod
#   scripts/prebuilt.sh fingerprint     print the source fingerprint of this checkout
#
# A package is made for linux-x86_64, windows-x86_64-mingw-ucrt and macos-arm64. It holds
# the static libraries, build/include and a manifest.txt with the source fingerprint: a
# SHA-256 over everything that the libraries are built from (native.mk with its
# compiler flags and file lists, the fetch scripts with the pinned revisions, and every
# file of c/). `install` uses a package only when its fingerprint is that of the
# checkout, so a modified checkout, or one whose native sources changed since the
# release, builds from source instead.
#
# Environment:
#   VIMGUI_PREBUILT=0     never use a prebuilt package (always build from source)
#   VIMGUI_PREBUILT=1     the package must be used: `make` fails instead of building
#   VIMGUI_PREBUILT_URL   where the packages are: a URL (http, https or file://) or a local
#                         directory holding vimgui-<version>-<platform>.tar.gz and
#                         SHA256SUMS. Default: the GitHub release of this version,
#                         https://github.com/MartenH/v-imgui/releases/download/v<version>
#
# POSIX sh with portable tools only (Linux, MSYS2 on Windows, macOS's bash 3.2 and BSD
# tools): curl, tar, gzip, and sha256sum or shasum.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
STAMP="$BUILD/prebuilt.txt"
RELEASES=https://github.com/MartenH/v-imgui/releases/download
# The libraries a package holds, besides include/.
LIBS_COMMON="libvimgui.a libvimplot.a"
LIBS_BUNDLED="libglfw3.a libfreetype.a"

say() {
	echo "v-imgui: $*" >&2
}

sha256() { # file -> hash
	if command -v sha256sum > /dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	elif command -v shasum > /dev/null 2>&1; then
		shasum -a 256 "$1" | cut -d' ' -f1
	else
		openssl dgst -sha256 "$1" | sed 's/^.*= *//'
	fi
}

platform() {
	os="$(uname -s 2>/dev/null || echo unknown)"
	arch="$(uname -m 2>/dev/null || echo unknown)"
	case "$os/$arch" in
		Linux/x86_64) echo linux-x86_64 ;;
		Darwin/arm64) echo macos-arm64 ;;
		MINGW*/x86_64 | MSYS*/x86_64)
			# Only MinGW-w64 gcc with the UCRT C runtime (MSYS2's UCRT64): a library
			# built for it does not link with the older msvcrt runtime.
			if printf '#include <stdio.h>\n' | "${CC:-gcc}" -dM -E - 2> /dev/null \
				| grep -q '^#define _UCRT'; then
				echo windows-x86_64-mingw-ucrt
			fi
			;;
	esac
}

libs_of() { # platform
	case "$1" in
		linux-*) echo "$LIBS_COMMON" ;;
		*) echo "$LIBS_COMMON $LIBS_BUNDLED" ;;
	esac
}

version() {
	sed -n "s/^[[:space:]]*version:[[:space:]]*'\([^']*\)'.*/\1/p" "$ROOT/v.mod" | head -n 1
}

# The files the native libraries are built from, relative to the root, sorted.
fingerprint_files() {
	echo native.mk
	echo scripts/fetch_cimgui.sh
	echo scripts/fetch_cimplot.sh
	echo scripts/fetch_deps.sh
	(cd "$ROOT" && LC_ALL=C ls c | sed 's|^|c/|')
}

fingerprint() {
	list="$BUILD/fingerprint.$$"
	mkdir -p "$BUILD"
	: > "$list"
	for f in $(fingerprint_files); do
		echo "$f $(sha256 "$ROOT/$f")" >> "$list"
	done
	sha256 "$list"
	rm -f "$list"
}

manifest_value() { # file key
	sed -n "s/^$2=//p" "$1" | head -n 1
}

fetch() { # source dest
	case "$1" in
		http://* | https://*)
			# quiet: install() says what failed
			curl -fsL --retry 2 --connect-timeout 20 -o "$2" "$1" 2> /dev/null
			;;
		file://*)
			cp "${1#file://}" "$2"
			;;
		*)
			cp "$1" "$2"
			;;
	esac
}

# installed_ok reports whether build/prebuilt.txt says that the package of platform $1
# with fingerprint $2 is installed, and the libraries in build/ are the ones it installed
# (their SHA-256 is in the stamp).
installed_ok() { # platform fingerprint
	[ -f "$STAMP" ] || return 1
	[ "$(manifest_value "$STAMP" fingerprint)" = "$2" ] || return 1
	[ "$(manifest_value "$STAMP" platform)" = "$1" ] || return 1
	for l in $(libs_of "$1"); do
		[ -f "$BUILD/$l" ] || return 1
		want="$(manifest_value "$STAMP" "installed_sha256_$l")"
		[ -n "$want" ] && [ "$want" = "$(sha256 "$BUILD/$l")" ] || return 1
	done
	return 0
}

# drop_package removes the package that build/prebuilt.txt says is installed: the
# libraries it installed (those still as installed; a library of another build stays),
# include/, licenses/ and the stamp. install calls it whenever it does not use that
# package, as a source build follows (or, with VIMGUI_PREBUILT=1, make fails): so that
# when that build fails too, no library of other native sources is left in build/ for
# V to link against the checkout's c/ headers.
drop_package() {
	[ -f "$STAMP" ] || return 0
	for l in $LIBS_COMMON $LIBS_BUNDLED; do
		want="$(manifest_value "$STAMP" "installed_sha256_$l")"
		if [ -n "$want" ] && [ -f "$BUILD/$l" ] && [ "$want" = "$(sha256 "$BUILD/$l")" ]; then
			rm -f "$BUILD/$l"
		fi
	done
	rm -rf "$BUILD/include" "$BUILD/licenses"
	rm -f "$STAMP"
}

# install installs the package, or returns 1 (and `make` builds from source). The stamp
# build/prebuilt.txt says that the libraries in build/ are the package's: it is removed
# whenever they are not, or may soon not be (a source build follows any failure), with
# the package (drop_package), and written only after the package is in place.
install() {
	case "${VIMGUI_PREBUILT:-}" in
		0)
			drop_package
			say "VIMGUI_PREBUILT=0: building the native libraries from source"
			return 1
			;;
		'' | 1) ;;
		*)
			drop_package
			say "VIMGUI_PREBUILT must be 0, 1 or unset (it is '${VIMGUI_PREBUILT}')"
			return 1
			;;
	esac
	fb='building from source'
	if [ "${VIMGUI_PREBUILT:-}" = 1 ]; then
		fb='not building from source (VIMGUI_PREBUILT=1)'
	fi
	plat="$(platform)"
	if [ -z "$plat" ]; then
		drop_package
		say "no prebuilt libraries for this platform ($(uname -sm)); $fb"
		return 1
	fi
	ver="$(version)"
	fp="$(fingerprint)"
	if installed_ok "$plat" "$fp"; then
		return 0 # already installed
	fi
	# The libraries in build/ are not (or no longer) the package that fits this checkout:
	# what is left of an installed package goes.
	drop_package
	if [ -z "${VIMGUI_PREBUILT:-}" ] && [ -d "$BUILD/obj" ]; then
		# Built from source before: keep doing so (incrementally). `make clean` undoes it.
		return 1
	fi

	name="vimgui-$ver-$plat"
	base="${VIMGUI_PREBUILT_URL:-$RELEASES/v$ver}"
	base="${base%/}"
	tmp="$BUILD/prebuilt-download"
	rm -rf "$tmp"
	mkdir -p "$tmp"
	say "fetching the prebuilt libraries $name.tar.gz from $base"
	if ! fetch "$base/$name.tar.gz" "$tmp/$name.tar.gz" || ! fetch "$base/SHA256SUMS" "$tmp/SHA256SUMS"; then
		say "cannot fetch $base/$name.tar.gz (offline, or no release v$ver for $plat); $fb"
		rm -rf "$tmp"
		return 1
	fi
	want="$(awk -v n="$name.tar.gz" '$2 == n || $2 == "*" n { print $1 }' "$tmp/SHA256SUMS" | head -n 1)"
	got="$(sha256 "$tmp/$name.tar.gz")"
	if [ -z "$want" ] || [ "$want" != "$got" ]; then
		say "$name.tar.gz does not match its SHA-256 in SHA256SUMS (${want:-none}, file $got); $fb"
		rm -rf "$tmp"
		return 1
	fi
	if ! (cd "$tmp" && gzip -dc "$name.tar.gz" | tar -xf -) || [ ! -f "$tmp/$name/manifest.txt" ]; then
		say "$name.tar.gz is not a v-imgui package; $fb"
		rm -rf "$tmp"
		return 1
	fi
	man="$tmp/$name/manifest.txt"
	if [ "$(manifest_value "$man" platform)" != "$plat" ]; then
		say "$name.tar.gz is for $(manifest_value "$man" platform), not $plat; $fb"
		rm -rf "$tmp"
		return 1
	fi
	if [ "$(manifest_value "$man" fingerprint)" != "$fp" ]; then
		say "the prebuilt libraries of v$ver were built from other native sources than this checkout"
		say "(fingerprint $(manifest_value "$man" fingerprint), this checkout $fp); $fb"
		rm -rf "$tmp"
		return 1
	fi
	for l in $(libs_of "$plat"); do
		if [ ! -f "$tmp/$name/$l" ]; then
			say "$name.tar.gz has no $l; $fb"
			rm -rf "$tmp"
			return 1
		fi
	done
	rm -rf "$BUILD/include"
	for l in $(libs_of "$plat"); do
		cp "$tmp/$name/$l" "$BUILD/$l"
	done
	cp -R "$tmp/$name/include" "$BUILD/include"
	rm -rf "$BUILD/licenses"
	cp -R "$tmp/$name/licenses" "$BUILD/licenses"
	# the stamp: the manifest and the SHA-256 of the libraries as installed, written
	# last (under set -e a failed copy above ends the script without one)
	{
		cat "$man"
		for l in $(libs_of "$plat"); do
			echo "installed_sha256_$l=$(sha256 "$BUILD/$l")"
		done
	} > "$STAMP.tmp"
	mv "$STAMP.tmp" "$STAMP"
	rm -rf "$tmp"
	say "installed the prebuilt libraries $name (built by $(manifest_value "$STAMP" compiler))"
}

package() { # outdir
	out="$1"
	plat="$(platform)"
	if [ -z "$plat" ]; then
		say "no package is made for this platform ($(uname -sm))"
		exit 1
	fi
	ver="$(version)"
	name="vimgui-$ver-$plat"
	stage="$BUILD/package/$name"
	rm -rf "$BUILD/package"
	mkdir -p "$stage/licenses" "$out"
	for l in $(libs_of "$plat"); do
		if [ ! -f "$BUILD/$l" ]; then
			say "build/$l is missing: run \`make native\` first"
			exit 1
		fi
		cp "$BUILD/$l" "$stage/$l"
	done
	case "$plat" in
		linux-*)
			# Dear ImGui's GLFW backend compiles its X11 and Wayland code only when their
			# headers are installed (libx11-dev, libxrandr-dev, libwayland-dev; README).
			# Without it the library behaves differently from a source build (the content
			# scale on Wayland, the X11 window types of viewports): no such package.
			und="$(nm -u "$BUILD/libvimgui.a" 2> /dev/null || true)"
			if ! echo "$und" | grep -q 'glfwGetX11Display$' \
				|| ! echo "$und" | grep -Eq 'glfw(GetVersionString|GetPlatform)$'; then
				say "build/libvimgui.a was built without the GLFW backend's X11 and Wayland support:"
				say "install libx11-dev, libxrandr-dev and libwayland-dev and run \`make clean native\`"
				exit 1
			fi
			;;
	esac
	cp -R "$BUILD/include" "$stage/include"
	cp "$ROOT/LICENSE" "$stage/licenses/v-imgui.txt"
	cp "$ROOT/THIRD_PARTY_NOTICES.md" "$stage/licenses/THIRD_PARTY_NOTICES.md"
	cp "$BUILD/cimgui/imgui/LICENSE.txt" "$stage/licenses/dear-imgui.txt"
	cp "$BUILD/cimgui/LICENSE" "$stage/licenses/cimgui.txt"
	cp "$BUILD/cimplot/implot/LICENSE" "$stage/licenses/implot.txt"
	cp "$BUILD/cimplot/LICENSE" "$stage/licenses/cimplot.txt"
	case "$plat" in
		linux-*) ;;
		*)
			cp "$BUILD/glfw/LICENSE.md" "$stage/licenses/glfw.txt"
			cp "$BUILD/freetype/LICENSE.TXT" "$stage/licenses/freetype-LICENSE.txt"
			cp "$BUILD/freetype/docs/FTL.TXT" "$stage/licenses/freetype-FTL.txt"
			;;
	esac
	pin() { # script variable
		sed -n "s/^$2=\([0-9a-f]*\).*/\1/p" "$ROOT/scripts/$1"
	}
	cc="${CXX:-g++}"
	{
		echo "name=vimgui"
		echo "version=$ver"
		echo "platform=$plat"
		echo "fingerprint=$(fingerprint)"
		echo "compiler=$("$cc" --version | head -n 1)"
		echo "cimgui=$(pin fetch_cimgui.sh CIMGUI_REV)"
		echo "imgui=$(pin fetch_cimgui.sh IMGUI_REV)"
		echo "cimplot=$(pin fetch_cimplot.sh CIMPLOT_REV)"
		echo "implot=$(pin fetch_cimplot.sh IMPLOT_REV)"
		case "$plat" in
			linux-*)
				echo "glfw=system"
				echo "freetype=system"
				# the headers the libraries were compiled against
				echo "glfw_headers=$(pkg-config --modversion glfw3 2> /dev/null || echo unknown)"
				echo "freetype_headers=$(pkg-config --modversion freetype2 2> /dev/null || echo unknown)"
				echo "glfw_backend=x11 wayland"
				;;
			*)
				echo "glfw=$(pin fetch_deps.sh GLFW_REV)"
				echo "freetype=$(pin fetch_deps.sh FREETYPE_REV)"
				;;
		esac
		echo "source_commit=$(git -C "$ROOT" rev-parse HEAD 2> /dev/null || echo unknown)"
		echo "fingerprint_files=$(fingerprint_files | tr '\n' ' ' | sed 's/ $//')"
	} > "$stage/manifest.txt"
	(cd "$BUILD/package" && tar -cf - "$name" | gzip -9 > "$out/$name.tar.gz")
	(cd "$out" && echo "$(sha256 "$name.tar.gz")  $name.tar.gz" > "$name.tar.gz.sha256")
	cat "$stage/manifest.txt" >&2
	rm -rf "$BUILD/package"
	say "packed $out/$name.tar.gz"
}

case "${1:-}" in
	install) install ;;
	package)
		[ $# -eq 2 ] || { echo "usage: $0 package <dir>" >&2; exit 2; }
		mkdir -p "$2"
		package "$(cd "$2" && pwd)"
		;;
	platform) platform ;;
	version) version ;;
	fingerprint) fingerprint ;;
	*)
		echo "usage: $0 install | package <dir> | platform | version | fingerprint" >&2
		exit 2
		;;
esac
