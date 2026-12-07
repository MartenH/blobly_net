# v-imgui

[![CI](https://github.com/MartenH/v-imgui/actions/workflows/ci.yml/badge.svg)](https://github.com/MartenH/v-imgui/actions/workflows/ci.yml)

[Dear ImGui](https://github.com/ocornut/imgui) (docking branch) for V, with a
GLFW + OpenGL 3 window host.

- **The whole API, generated.** `tools/gen` reads [cimgui](https://github.com/cimgui/cimgui)'s
  JSON description of a pinned Dear ImGui and writes V declarations of the real C API:
  every function (`fn C.igButton`), struct (`C.ImGuiIO`) and enum. V uses the C
  compiler's layout of every struct, and the tests check every declaration against
  `cimgui.h` and the compiled C++.
  Upgrading Dear ImGui means regenerating, not editing a hand-written copy.
- **An idiomatic layer** on top, for the whole public API: V strings, `Vec2`/`Vec4`,
  option structs with Dear ImGui's defaults, enums for flags, `&bool` out-parameters,
  slices and growable text buffers, and never a V string as a format string. Coverage
  is measured, not guessed: [COVERAGE.md](COVERAGE.md) is generated, and the tests fail
  when a public function has no wrapper (or documented reason) or a wrapper is not
  tested.
- **A test harness**, `imgui.testing`: Dear ImGui frames without a window, with injected
  mouse and keyboard input and layout checks, for this module's tests and yours.
- **A host:** a GLFW + OpenGL 3 window, FreeType fonts scaled for the monitor, and an
  event-driven frame loop that sleeps while idle, with a thread-safe `wake()`.

Status: every public function and struct method of Dear ImGui 1.92.8 (`imgui.h`,
`imgui_freetype.h`) and of [ImPlot](https://github.com/epezent/implot) (`implot.h`,
module `imgui.plot`, see [ImPlot](#implot-imguiplot)) has an idiomatic wrapper, or a
documented reason why it is left to the raw layer, and every wrapper is called by a
test. Linux, Windows (MinGW-w64) and macOS (arm64), with prebuilt libraries for each
release (see [Platforms](#platforms)). See [PLAN.md](PLAN.md) for the milestones,
[COVERAGE.md](COVERAGE.md) for what is wrapped and [CONTRIBUTING.md](CONTRIBUTING.md)
for the binding conventions.

| [COVERAGE.md](COVERAGE.md) | functions | wrapped | raw-only | missing | wrappers tested |
|---|---:|---:|---:|---:|---:|
| Dear ImGui (`ImGui::`, struct methods, `ImGuiFreeType::`) | 751 | 618 | 133 | 0 | 636 of 636 |
| ImPlot (`ImPlot::`, struct methods, template instances) | 435 | 412 | 23 | 0 | 171 of 171 |

Raw-only means: printf-style and `va_list` variants (a V string is never a format;
the unformatted wrapper does the same), overloads that another wrapper covers,
`ImVector<T>` templates, constructors and destructors of types that Dear ImGui owns or
that V writes as struct literals, backend hooks, and a few internal
helpers; each with its reason in `coverage/raw_only/`.

## Supported V versions

v-imgui is tested with two V versions, by [CI](.github/workflows/ci.yml) on every push
and weekly:

| V | commit | |
|---|---|---|
| pinned | V 0.5.2 [`26dcf9e`](https://github.com/vlang/v/commit/26dcf9e474007a845354d4c428431639796864dd) (2026-12-02) | the version v-imgui is developed with |
| master | the newest commit at the time of each CI run; last tested locally: V 0.5.2 [`26dcf9e`](https://github.com/vlang/v/commit/26dcf9e474007a845354d4c428431639796864dd) (2026-12-02) | |

The same code works with both: there are no version-specific branches. Other recent V
versions probably work too; older ones may lack what the generated binding relies on.
`scripts/install_v.sh <commit> <dir>` builds any V commit into a directory of its own,
which is how CI installs both.

## Platforms

| platform | compiler | GLFW, FreeType | OpenGL | prebuilt package | tested |
|---|---|---|---|---|---|
| Linux x86-64 | gcc/g++ | the system's (apt packages), linked dynamically | 3.0, GLSL 130 | `linux-x86_64` (built on Ubuntu 22.04) | CI (Ubuntu 24.04, Mesa llvmpipe under xvfb) and locally (Ubuntu 24.04, WSLg) |
| Windows x86-64 | MinGW-w64 gcc with the UCRT runtime ([MSYS2](https://www.msys2.org) UCRT64) | bundled: built from pinned sources into static libraries | 3.0, GLSL 130 | `windows-x86_64-mingw-ucrt` | CI (`windows-2025`, Mesa llvmpipe for Windows) and locally (Windows 11, MSYS2 gcc 16, a GPU) |
| macOS arm64 (Apple silicon, macOS 11+) | Apple clang (Xcode command line tools) | bundled, as on Windows | 3.2 core, GLSL 150 | `macos-arm64` | CI only (`macos-14`): there is no maintainer Mac, and the runner has no accelerated OpenGL, so the host tests are skipped there (see [CI](#ci)) |

- **Windows:** only MinGW-w64 gcc with UCRT is supported, the compiler V users on Windows
  use with `-cc gcc` (MSVC, clang and the older msvcrt MinGW are not: the static
  libraries are compiled for this C and C++ runtime). Programs link libgcc, the C++
  runtime and winpthreads statically (`-static-libgcc`, static `libstdc++` and
  `libwinpthread`), so they need no MinGW DLLs, only Windows' own `opengl32.dll` and
  friends (CI checks the examples' DLL imports). The prebuilt package is built with the
  gcc of a current MSYS2 at release time; keep MSYS2 up to date (`pacman -Syu`) to link
  it, or build from source with your gcc (`VIMGUI_PREBUILT=0`).
- **macOS:** the host asks for an OpenGL 3.2 core, forward-compatible context (the only
  kind macOS has) with GLSL `#version 150`; the window size is in points and a Retina
  framebuffer has more pixels, which Dear ImGui's backends handle
  (`DisplayFramebufferScale`; fonts are rasterised at the framebuffer's density).
  OpenGL is deprecated on macOS but works; `GL_SILENCE_DEPRECATION` is set.
- **Fonts:** `find_font` asks fontconfig (`fc-match`) where it is installed (Linux), and
  otherwise looks in the system font directories: `C:\Windows\Fonts` (Segoe UI and
  Consolas are the sans-serif and monospace defaults) and `/System/Library/Fonts`,
  `/Library/Fonts` (Helvetica, Menlo). Without any font file the host uses Dear ImGui's
  built-in font.
- GLFW (3.5.1) and FreeType (2.14.3, its default configuration: no HarfBuzz, libpng,
  Brotli or bzip2; zlib is FreeType's own copy) are pinned in `scripts/fetch_deps.sh`.

## Install

The module is named `imgui`: clone it as `imgui` into a module path and run `make` there.
The current release is [v0.1.0](https://github.com/MartenH/v-imgui/releases/tag/v0.1.0),
and the commands below check out its tag (`--branch v0.1.0`). At a release `make`
downloads the **prebuilt package** of the native libraries for the platform
(`vimgui-<version>-<platform>.tar.gz`, about 2 MB): nothing is compiled but your own
program. It builds the native libraries **from source** instead when there is no package
for the platform or the version in `v.mod`, it cannot be downloaded, or it does not
match the checkout, as on a later commit of `main` that changed the native sources (see
[Prebuilt libraries](#prebuilt-libraries)). Building from source downloads the pinned
cimgui, Dear ImGui, cimplot and ImPlot (and on Windows and macOS GLFW and FreeType) from
GitHub and compiles them: a minute or two.

`make` (GNU make) is all it needs on every platform; there is no separate build script.
If you do not have V yet, build it from source as
[V's README](https://github.com/vlang/v#installing-v-from-source) describes, with the C
compiler named below.

### Linux

Requirements: V (see above), gcc/g++, git, make, curl, pkg-config, and the development
packages of GLFW 3, FreeType and OpenGL (the prebuilt package needs them too: it links
them from the system). `fc-match` (fontconfig) is used to find fonts when it is
installed. On Ubuntu or Debian (tested on Ubuntu 24.04):

```sh
sudo apt install build-essential git curl pkg-config libglfw3-dev libfreetype-dev libgl-dev \
	libx11-dev libxrandr-dev libwayland-dev fontconfig fonts-dejavu-core
git clone --branch v0.1.0 https://github.com/MartenH/v-imgui ~/.vmodules/imgui
make -C ~/.vmodules/imgui -j"$(nproc)"
```

`libx11-dev`, `libxrandr-dev` and `libwayland-dev` give the GLFW backend its native X11
and Wayland features (it compiles without them); the DejaVu fonts are the default sans
and monospace fonts. WSLg works.

### Windows

Install [MSYS2](https://www.msys2.org) and, in its **UCRT64** shell:

```sh
pacman -S --needed git make mingw-w64-ucrt-x86_64-gcc
git clone --branch v0.1.0 https://github.com/MartenH/v-imgui "$(cygpath -u "$USERPROFILE")/.vmodules/imgui"
make -C "$(cygpath -u "$USERPROFILE")/.vmodules/imgui" -j"$(nproc)"
```

V's module path on Windows is `%USERPROFILE%\.vmodules` (MSYS2's `~` is another
directory). Build V with the same gcc (in V's checkout: `make`, in the UCRT64 shell) and
compile your programs with `v -cc gcc`. They are console programs (`println` works);
`v -cc gcc -subsystem windows` makes one without a console window. GLFW and FreeType
are bundled as `build/libglfw3.a` and `build/libfreetype.a` (from the package, or
compiled from the pinned sources); nothing else needs to be installed.

### macOS (arm64)

With the Xcode command line tools (`xcode-select --install`, they include git, make
and clang):

```sh
git clone --branch v0.1.0 https://github.com/MartenH/v-imgui ~/.vmodules/imgui
make -C ~/.vmodules/imgui -j"$(sysctl -n hw.ncpu)"
```

`v -cc gcc` is Apple clang there. GLFW and FreeType are bundled as on Windows. This
platform is tested by CI only.

### Elsewhere, `v install`, and vpm

You can also keep the checkout elsewhere and link it: `ln -s ~/src/v-imgui ~/.vmodules/imgui`
(on Windows a directory junction: `mklink /J`).

`v install` with the repository's URL does the clone step (checked with the pinned V and
V master): `v install https://github.com/MartenH/v-imgui@v0.1.0` checks out the tag into
the module path as `imgui` (the name in `v.mod`), `~/.vmodules/imgui`. vpm does not run
`make`, so install the native libraries with `make -C ~/.vmodules/imgui` afterwards all
the same. v-imgui is not registered on [vpm](https://vpm.vlang.io) (the owner has to log
in there and register the repository, which has not been done), so install it by URL,
not by name.

### Prebuilt libraries

Each release (a tag `v<version>`, see [`release.yml`](.github/workflows/release.yml))
publishes one package per platform, `vimgui-<version>-<platform>.tar.gz` for
`linux-x86_64`, `windows-x86_64-mingw-ucrt` and `macos-arm64`, and `SHA256SUMS`, with a
build provenance attestation (`gh attestation verify <file> -R MartenH/v-imgui`). A
package holds the static libraries (`libvimgui.a`, `libvimplot.a`, and on Windows and
macOS `libglfw3.a` and `libfreetype.a`), `include/` (every header the V compilation
needs besides `c/`: `cimgui.h`, `cimgui_impl.h`, `cimplot.h`, and GLFW's on Windows and
macOS), the licences, and `manifest.txt`: version, platform, compiler and its version,
the pinned revisions, and the **source fingerprint**.

The fingerprint is a SHA-256 over every file the libraries are built from: `native.mk`
(the compiler flags and file lists), `scripts/fetch_*.sh` (the pinned revisions) and
every file of `c/`. `make` (`scripts/prebuilt.sh install`) computes it for the checkout
and uses a package only when it is the same. A checkout of a release tag therefore uses
that release's package, and so does a later commit as long as `v.mod` names the same
version and those files are unchanged; a modified checkout, or a commit after the
release whose native sources changed, builds from source instead. In order, `make`:

1. does nothing more when the package already installed in `build/` still matches:
   `build/prebuilt.txt` records the package's fingerprint and the SHA-256 of each
   library as installed, and is removed as soon as they no longer match or a source
   build starts, so libraries built from other sources never pass as the package.
   When the installed package no longer matches (the native sources changed), `make`
   removes it, its libraries, `include/` and `licenses/`, before it goes on, so that
   if no other package or source build replaces it, V finds no library to link rather
   than one built from other sources;
2. keeps building from source when it did so before (`build/obj/` exists; `make clean`
   removes it);
3. downloads the package for this platform and version and `SHA256SUMS` with curl
   (from `https://github.com/MartenH/v-imgui/releases/download/v<version>`), checks the
   SHA-256, unpacks it, checks the platform and the fingerprint, and puts the
   libraries, `include/` and `licenses/` into `build/`;
4. on any failure (offline, no such release, a checksum or fingerprint mismatch) says
   why and builds from source (`make native`).

| variable | |
|---|---|
| `VIMGUI_PREBUILT=0` | never use a prebuilt package: always build from source |
| `VIMGUI_PREBUILT=1` | require it: `make` fails instead of building from source |
| `VIMGUI_PREBUILT_URL` | where the packages are instead of the GitHub release: a URL (`https://`, `file://`) or a local directory holding the package and `SHA256SUMS` (a mirror, or a package built with `scripts/prebuilt.sh package <dir>`) |

`make native` always builds from source, `make prebuilt` only installs the package, and
`make clean` removes either from `build/` (keeping the source checkouts), so the next
`make` tries the package again. The module's `#flag` and `#include` lines are the same
for both: the libraries in `build/` and the headers in `build/include/`.

### In CI

A program whose CI checks out v-imgui at a release tag (or at a later commit whose
native sources are still the release's, see [Prebuilt libraries](#prebuilt-libraries))
gets the prebuilt package from `make`: no C++ is compiled, so the job spends no time on
v-imgui's native build and needs no cache for it (on Linux it still needs the
development packages listed above).
`VIMGUI_PREBUILT=1` makes the job fail instead of building from source when the package
cannot be used. For example in GitHub Actions (on Windows run the steps in the MSYS2
UCRT64 shell):

```yaml
      - uses: actions/checkout@v5
        with:
          repository: MartenH/v-imgui
          ref: v0.1.0
          path: vmodules/imgui
      - run: VIMGUI_PREBUILT=1 make -C vmodules/imgui
      - run: VMODULES="$PWD/vmodules" v -cc gcc test tests/
```

Name the directories that hold your own tests (here `tests/`) rather than running
`v test .`: the checkout in `vmodules/imgui` is inside the workspace, and `v test .`
would also run v-imgui's own tests, which are meant for `make test` in a source build
(they load files of the source checkouts in `build/`, for one) and fail there.

At a commit whose native sources are not a release's, `make` builds from source; to do
that once per v-imgui commit, cache `build/` and skip `make` when the cache is there:

```yaml
      - uses: actions/checkout@v5
        with:
          repository: MartenH/v-imgui
          ref: main            # a tag or commit
          path: vmodules/imgui
      - id: vimgui
        run: echo "commit=$(git -C vmodules/imgui rev-parse HEAD)" >> "$GITHUB_OUTPUT"
      - id: vimgui-cache
        uses: actions/cache@v5
        with:
          path: vmodules/imgui/build
          key: vimgui-${{ runner.os }}-${{ runner.arch }}-${{ steps.vimgui.outputs.commit }}
      - if: steps.vimgui-cache.outputs.cache-hit != 'true'
        run: make -C vmodules/imgui -j4
      - run: VMODULES="$PWD/vmodules" v -cc gcc test tests/
```

## Quick start

After installing, put this into `hello/main.v`:

```v
import imgui

fn main() {
	mut app := imgui.App.new(title: 'Hello', width: 480, height: 240)!
	app.run(fn (mut app imgui.App) {
		if imgui.begin('Hello') {
			imgui.text('Hello from V!')
			if imgui.button('Quit') {
				app.close()
			}
		}
		imgui.end()
	})
}
```

and run it with gcc (V's default compiler, tcc, cannot link the C++ library; V would
retry with `cc` after a warning):

```sh
v -cc gcc run hello
```

A window with a "Hello" panel opens; "Quit" closes it. [Usage](#usage) explains the
frame function and the app state, and `examples/` has more: `examples/demo` shows
every part of the API.

## Building

```sh
make            # the native libraries: the prebuilt package when it matches, else make native
make native     # from source: fetch the pinned cimgui + Dear ImGui into build/cimgui and
                # cimplot + ImPlot into build/cimplot (on Windows and macOS also GLFW and
                # FreeType), build build/libvimgui.a and build/libvimplot.a
make prebuilt   # install the prebuilt package, or fail
make gen        # regenerate the raw bindings from cimgui's and cimplot's JSON (no diff unless
                # they changed; files whose content is unchanged are not rewritten, so make
                # rebuilds nothing)
make coverage   # classify the public API (wrapped, raw-only, missing) and write COVERAGE.md
make test       # strict binding and scalar type check, layout check, enum values,
                # coverage report, headless frame tests, host smoke test
make test-strict    # the first half of make test: the strict binding checks
make test-main      # the second half: every other test
make test-headless  # the tests that need neither a window nor the source checkouts
make examples   # build/hello, build/demo and build/plot
make fmt-check  # v fmt -verify on the hand-written V files
```

- The native build is in `native.mk`. `make native` runs `scripts/fetch_cimgui.sh`,
  which checks out cimgui at the pinned commit with its Dear ImGui submodule, and
  `scripts/fetch_cimplot.sh`, which does the same for cimplot and its ImPlot submodule;
  on Windows and macOS `scripts/fetch_deps.sh` checks out GLFW and FreeType. To fetch
  from local clones instead of GitHub, set `CIMGUI_SRC=/path/to/cimgui`,
  `CIMPLOT_SRC=/path/to/cimplot`, `GLFW_SRC` and `FREETYPE_SRC`.
- The headers V compiles against besides `c/` are copied to `build/include/`
  (`cimgui.h`, `cimgui_impl.h`, `cimplot.h`, and GLFW's on Windows and macOS), exactly
  what a prebuilt package contains.
- C++ is compiled as `-std=gnu++17` without exceptions and RTTI; on macOS for
  macOS 11 and later (`-mmacosx-version-min=11.0`).
- Everything is compiled with the same flags. The Dear ImGui configuration lives only in
  `c/vimgui_config.h`: `IMGUI_DISABLE_OBSOLETE_FUNCTIONS`, FreeType and stb_truetype,
  and C linkage for the backends. Dear ImGui aborts with "Mismatched struct layout"
  when translation units disagree about it, so the V side includes the same header.
- The library holds Dear ImGui (core, tables, widgets, demo), the FreeType font loader,
  cimgui, and the GLFW, OpenGL 3 and null backends. The V module (`imgui.c.v`) links it
  - on Linux with `-lglfw -lGL -lfreetype -lstdc++ -lm`;
  - on Windows with `build/libglfw3.a build/libfreetype.a -static-libgcc` and a static
    `libstdc++` and `libwinpthread`, `-lopengl32 -lgdi32 -luser32 -lshell32 -limm32
    -lkernel32`;
  - on macOS with `build/libglfw3.a build/libfreetype.a -lc++` and the frameworks Cocoa,
    IOKit, CoreFoundation, CoreVideo, QuartzCore and OpenGL.
- ImPlot (core, items, demo) and cimplot go into a second library, `build/libvimplot.a`,
  compiled with the same flags and `c/vimgui_config.h`. Only module `imgui.plot` links
  it, so a program that does not import `imgui.plot` contains nothing of ImPlot.
- `make test` and `make examples` run V with `VMODULES=build/vmodules`. That directory
  only holds this checkout, so they use it even when another copy is installed.
- Build V programs with gcc (`-cc gcc`). With this V, set `V_MACOS_V3_NO_FALLBACK=1`
  (the Makefile does). V then reports C errors instead of retrying with another compiler.

## Usage

```v
import imgui

struct State {
mut:
	clicks int
}

fn main() {
	mut app := imgui.App.new(title: 'Hello', width: 480, height: 240)!
	mut st := &State{}
	app.run(fn [mut st] (mut app imgui.App) {
		if imgui.begin('Hello') {
			imgui.text('Hello from V!')
			if imgui.button('Click me') {
				st.clicks++
			}
			imgui.same_line()
			imgui.text('${st.clicks} clicks')
		}
		imgui.end()
	})
	println('${st.clicks} clicks')
}
```

Keep the app's state behind a reference (`&State{}`). A closure's `[mut x]` captures a
copy of `x`: a plain `mut clicks := 0` would count inside the frame function, but still
be 0 after `app.run()` returns.

`examples/hello` is this program. `examples/demo` shows:

- tabs, and a sortable, filterable table
- text input and wrapped text
- a context menu, a modal and a menu bar
- shortcuts and a monospace font
- a worker thread that wakes the UI
- Dear ImGui's demo window
- a tab per part of the API: value widgets (drags, sliders, number fields, flags, plots),
  colours and style, trees, combo and list boxes, multi-select and text filters;
  layout (columns, tables, scrolling, popups, tooltips); custom drawing with
  `ImDrawList` and an OpenGL texture as an image and image button; mouse and keyboard
  state, an input text callback, ini settings and logging; the font atlas and font
  metrics; drag and drop between two lists, a dock space with docked windows; and a
  plot tab (`imgui.plot`)

`VIMGUI_DEMO_TOUR=1` makes the demo show every tab in turn (30 frames each).

`examples/plot` shows ImPlot (`imgui.plot`): lines, scatter, shaded regions, bar
groups with tick labels, a heatmap with its colour scale, a histogram, a pie chart,
draggable tools with annotations, and ImPlot's demo window. Its frame loop is
`app.run()` written out, so that it can destroy the ImPlot context before
`app.shutdown()` destroys Dear ImGui's.

`VIMGUI_MAX_FRAMES=N` makes any app exit after N frames:

```sh
make examples && VIMGUI_MAX_FRAMES=60 build/demo
VIMGUI_DEMO_TOUR=1 VIMGUI_MAX_FRAMES=300 build/demo   # every tab of the demo
```

## Layout

Everything is in the one module `imgui`, except ImPlot (`imgui.plot`, in `plot/`) and
the test harness (`imgui.testing`).
- The raw layer is C declarations, which V makes global: a program that imports
  `imgui` can call any of them.
- The idiomatic functions are ordinary V functions in the same module.

| file | what |
|------|------|
| `gen_funcs.c.v` | generated: every cimgui function, e.g. `fn C.igBegin(name &char, p_open &bool, flags WindowFlags) bool` |
| `gen_structs.c.v` | generated: every struct as `C.ImGuiIO`, `C.ImDrawList`, `C.ImVector_ImWchar`, ... |
| `gen_enums.v` | generated: every enum as a V enum, plus the multi-bit flag constants |
| `gen_bitfields.c.v` | generated: accessors for C bit-fields and narrow-enum fields |
| every other `*.v` in the root | the idiomatic layer, one file per area (see [the overview](#the-idiomatic-layer)) |
| `host.c.v`, `host_textures.c.v` | the GLFW + OpenGL 3 host, and OpenGL textures for images |
| `plot/` | module `imgui.plot`: ImPlot's raw binding (`plot/gen_*.v`, generated), `plot.c.v` (what it links and includes) and the idiomatic layer (`types.v`, `context.v`, `begin.v`, `setup.v`, `items.v` and `item_cfgs.v` (the generic items and their options), `items_g.v`, `tools.v`, `utils.v`, `style.v`) |
| `testing/` | module `imgui.testing`, the headless test harness |
| `c/` | `vimgui_config.h` (the one Dear ImGui configuration), `vimgui.h` (what V includes), `vimplot.h` (what `imgui.plot` includes), `vimgui_host.cpp` (`wake()`, the GLFW error callback), generated helpers (`vimgui_*`, `vimplot_*`) |
| `tools/gen/` | the generator |
| `tools/coverage/`, `coverage/` | the coverage tool, and its inputs: the groups and the raw-only functions |
| `scripts/` | `fetch_cimgui.sh`, `fetch_cimplot.sh`; `check_c_warnings.sh` (used by `make test`) |
| `tests/` | the tests (the `gen_*` ones except `gen_tool_test.v` are generated) |

### The raw layer

- **Functions** keep cimgui's names. Where C++ overloads a function, cimgui adds a
  suffix (`igPushID_Str`, `igPushID_Int`). Call them as `C.igButton(c'OK', C.ImVec2_c{})`.
  Each declaration has the original C signature in a comment above it. The raw layer
  also has Dear ImGui's internal API (`imgui_internal.h`), the FreeType loader, and the
  GLFW, OpenGL 3 and null backends.
- **Structs** are `C.ImGuiIO`, `C.ImGuiStyle`, ... with all their fields.
  - cimgui renames some value types in C, and V uses those names: `C.ImVec2_c`,
    `C.ImVec4_c`, `C.ImRect_c`, `C.ImColor_c`, `C.ImTextureRef_c`.
  - V cannot declare bit-fields. Read and write them with accessors:
    `glyph.get_codepoint()`, `glyph.set_visible(1)`, or
    `C.vimgui_ImFontGlyph_get_Codepoint(glyph)`.
  - **Narrow enums.** `ImGuiSortDirection` is 1 byte in C++ (`enum : ImU8`) but
    int-sized in cimgui's C mode. A struct field of that type
    (`ImGuiTableColumnSortSpecs.SortDirection`) is left out of the V struct, because
    reading the C field would include padding bytes that C++ never writes; use
    `spec.get_sort_direction()` / `set_sort_direction()`. The functions that take or
    return it (`igTableGetColumnNextSortDirection`, `igTableSetColumnSortDirection`)
    keep their names, but `c/vimgui_narrow.h` redirects them to C++ wrappers that pass
    the enum as one byte.
- **Enums** drop the `ImGui`/`Im` prefix and use snake_case members:
  `ImGuiCol_FrameBgHovered` is `imgui.Col.frame_bg_hovered`, and `ImGuiKey_A` is
  `imgui.Key.a`.
  - Flag enums (`WindowFlags`, `TableFlags`, ...) are `@[flag]` enums: they combine with
    `|` and have `.has()`.
  - Bits that Dear ImGui leaves unnamed are `reserved_bit_N`.
  - Multi-bit values are constants, such as `imgui.table_flags_borders` or
    `imgui.window_flags_no_decoration`.
  - The single-bit internal flags of `imgui_internal.h` (`ImGuiDockNodeFlags_DockSpace`,
    `ImGuiButtonFlags_PressedOnDoubleClick`, ...) are members of the public flag enum,
    so they combine with the public ones: `C.igDockBuilderAddNode(id, .dock_space)`.
    The `*FlagsPrivate` enums exist too, and the internal masks are constants
    (`imgui.dock_node_flags_saved_flags_mask`).
  - Some flags hold a small number rather than bits: the mouse button of
    `PopupFlags` and the sizing policy of `TableFlags`. Their values are constants
    (`imgui.popup_flags_mouse_button_left`, `imgui.table_flags_sizing_fixed_fit`), and
    their bits are named `<field>_bit_N`. Pass one value; OR-ing two gives a third
    (left | right is middle).
  - Parameters and fields of a flag type take the enum:
    `C.igBegin(c'x', unsafe { nil }, .no_title_bar | .no_move)`.
- **Type mapping**: C `int` is `i32` and `size_t` is `uint` (in this V, `int` is
  64-bit). `const char*` is `&char`, `T*` is `&T`, and arrays in parameters are pointers.
  - **Pointers to const.** V cannot declare `const`, so `const T*` is `&T`, a `T*` in
    C, and storing a `const T*` in it makes gcc warn (`-Wdiscarded-qualifiers`). The
    functions that return a `const T*` (`igGetClipboardText`, `igGetStyleColorVec4`,
    ...) keep their names, but `c/vimgui_unconst.h` redirects them through
    `vimgui_unconst_T(const T* p)`, which returns the pointer as `T*` (the C compiler
    still checks `T`). Struct fields cannot be redirected: read a `const T*` field with
    `C.vimgui_unconst_T(p.Field)`, for example
    `C.vimgui_unconst_ImGuiTableColumnSortSpecs(specs.Specs)`.
  - Where V cannot spell the C pointer type, the parameter is `voidptr`: callbacks,
    `va_list`, `const char**`, `const char* const[]`.
  - Pointers to `ImS64`/`ImU64` are `voidptr` too, because those are `long long` while
    V's `i64` is `int64_t`.
- Functions with a format string (`igText`, `igSetTooltip`, ...) are declared variadic.
  **Never pass a V string as the format.** Use the idiomatic functions, or `c'%s'`.

### ImPlot (`imgui.plot`)

`import imgui.plot` adds [ImPlot](https://github.com/epezent/implot): every public
function of `implot.h` has a V function (COVERAGE.md, part ImPlot), following the same
conventions as module imgui (option structs with ImPlot's defaults, V strings, enums
for flags, no format strings).

```v
import imgui
import imgui.plot

// ImPlot has its own context: create it after Dear ImGui's (imgui.App.new() or
// imgui.create_context()) and destroy it before Dear ImGui's.
//   ctx := plot.create_context()  ...  plot.destroy_context(ctx)

fn charts(xs []f64, ys []f64, counts []i32) {
	if plot.begin_plot('Signal', size: imgui.vec2(-1, 300)) {
		plot.setup_axes('time [s]', 'value')
		plot.setup_axes_limits(0, 10, -1, 1)
		plot.plot_line_xy('sin', xs, ys, line_weight: 2, marker: .circle)
		plot.plot_shaded_xy('area', xs, ys, yref: -1, fill_alpha: 0.25)
		plot.end_plot()
	}
	if plot.begin_plot('Counts') {
		plot.setup_axis_ticks(.x1, [0.0, 1, 2], labels: ['a', 'b', 'c'])
		plot.plot_bars('n', counts, bar_size: 0.5)
		plot.end_plot()
	}
}
```

- **Plot items are generic** over the element type of their slices: `f32`, `f64`,
  `i8`, `u8`, `i16`, `u16`, `i32`, `u32`, `i64`, `u64` and `int`. Each calls cimplot's
  instance for that type (`plot_line[f32]` calls `ImPlot_PlotLine_FloatPtrInt`).
  `plot_line(label, values)` plots values against their index (`xscale`, `xstart`),
  `plot_line_xy(label, xs, ys)` against xs; likewise scatter, stairs, stems, bars,
  bubbles, shaded (`plot_shaded_between` for two lines), error bars, polygons,
  infinite lines, pie charts, heatmaps, histograms (`plot_histogram`,
  `plot_histogram_2d`) and digital signals. `plot_*_g` take a `plot.Getter` callback,
  `plot_image` (an `imgui.TextureRef`, as `imgui.image` takes), `plot_text` and
  `plot_dummy` complete the set.
- **Style and data layout** are ImPlot's `ImPlotSpec`, the V struct `plot.Spec`, which
  every item's option struct embeds: `line_color`, `fill_color`, `marker`,
  `marker_size`, per-point colour and size arrays, `offset`, `stride` (bytes) and
  `item_flags`, next to the item's own `flags` (`plot.LineFlags.shaded`, ...). The
  number of points is the length of the shortest slice, and with a stride it is
  limited so that ImPlot never reads past a slice.
- **Setup and tools**: `setup_axis*`, `setup_axes*`, `setup_legend`, the `set_next_*`
  functions, subplots (`begin_subplots`, and `begin_subplots_ratios` with in-out row
  and column ratio arrays that ImPlot updates when the user resizes the grid) and
  aligned plots, drag tools that update `&f64` values and
  return what the user did (`drag_point`, `drag_line_x`/`_y`, `drag_rect`),
  annotations and axis tags (`annotation_text`, `tag_x_text`: drawn as given),
  conversions (`plot_to_pixels`, `pixels_to_plot`), queries (`plot_limits`,
  `is_plot_hovered`, `plot_selection`, ...), legend popups, drag and drop, style
  colours and variables, colormaps (built-in and `add_colormap`), and ImPlot's demo,
  metrics, style editor and selectors.
- **Values**: `plot.Point`, `plot.Range` and `plot.Rect` are V structs (with `.c()`
  and `from_c()` for the raw layer). `plot.axis_auto`, `plot.colormap_auto` and
  `plot.auto_col` are ImPlot's `IMPLOT_AUTO` and `IMPLOT_AUTO_COL`.
- **Callbacks** (`Getter`, `Formatter`, `Transform`) must be top-level V functions,
  not closures; `plot.format_into` writes a V string into a formatter's buffer.

`examples/plot` shows several plot kinds, drag tools and the demo window. The raw
binding is generated from [cimplot](https://github.com/cimgui/cimplot) the same way
as module imgui's and checked by the same kind of tests (`tests/gen_plot_*_test.v`):

- **Functions** keep cimplot's names, including the per-type instances of ImPlot's
  templates: `C.ImPlot_BeginPlot`, `C.ImPlot_PlotLine_FloatPtrInt`,
  `C.ImPlot_PlotLine_doublePtrdoublePtr`, `C.ImPlot_PlotBars_S32PtrInt`, ...
  (`S8`..`U64`, `Float`, `double`). Pointers to `ImS64`/`ImU64` data are `voidptr`.
- **Structs** are `C.ImPlotStyle`, `C.ImPlotContext`, ...; cimplot renames its value
  types in C like cimgui: `C.ImPlotPoint_c`, `C.ImPlotRange_c`, `C.ImPlotRect_c`,
  `C.ImPlotSpec_c` (`plot.Spec{}.c()`), `C.ImPlotTime_c`. The Dear ImGui types they
  use are module imgui's (`C.ImVec2_c`).
- **Enums** drop `ImPlot`: `ImPlotFlags_NoLegend` is `plot.Flags.no_legend`,
  `ImPlotAxisFlags_LockMin` is `plot.AxisFlags.lock_min`, `ImAxis_Y1` is `plot.Axis.y1`,
  `ImPlotCol_Line` is `plot.Col.line`. Parameters of a Dear ImGui enum type take
  module imgui's enum (`imgui.MouseButton`).

### The idiomatic layer

V strings are used everywhere.
- Text (`text`, `text_wrapped`, `text_colored`, tooltips, ...) goes to Dear ImGui as a
  (begin, end) pair, or as the argument of a constant `"%.*s"`. A `%` in user data is
  therefore printed as typed.
- Labels and ids use the string's bytes directly, because V strings are NUL-terminated.

Optional arguments are option structs with Dear ImGui's defaults:

```v
if imgui.begin_table('issues', 3, flags: imgui.table_flags_borders | .row_bg | .sortable) {
	imgui.table_setup_column('Title', flags: .width_stretch, user_id: 1)
	imgui.table_headers_row()
	if specs := imgui.table_sort_specs() { /* sort by specs[0].user_id, .ascending */ }
	...
	imgui.end_table()
}
mut title := imgui.TextBuffer.new('')
imgui.input_text('##title', mut title, hint: 'Title')    // grows as needed; title.str()
imgui.checkbox('Draft', &draft)                           // &bool out-parameter
if imgui.shortcut(imgui.chord(.mod_ctrl, .enter)) { ... } // Ctrl+Enter
```

Every C++ parameter with a default is such an option, with the same default:
`imgui.pop_style_color(count: 2)`, `imgui.set_next_window_pos(pos, cond: .first_use_ever,
pivot: imgui.vec2(0.5, 0.5))`, `imgui.drag_float('x', &x, speed: 0.1)`,
`imgui.is_key_pressed(.enter, repeat: false)`. A `bool* p_open` that may be NULL is a
`_closable` variant instead: `imgui.show_demo_window()` and
`imgui.show_demo_window_closable(&open)`.

Struct types follow three patterns ([CONTRIBUTING.md](CONTRIBUTING.md#struct-types)):
objects that Dear ImGui owns get methods on the C type
(`imgui.window_draw_list().add_line(...)`, `imgui.io().add_key_event(...)`), objects
that V code creates are V structs with `T.new()`, `free()` and `raw()`
(`imgui.TextFilter.new()`, `imgui.ListClipper.new(n)`), and value types are V structs
(`Vec2`, `Vec4`, `TextureRef`, `WindowClass`).

The API by area (the groups of [COVERAGE.md](COVERAGE.md); function by function there):

| area | files | what |
|---|---|---|
| core | `context.v`, `widgets.v`, `containers.v`, `text.v`, `input_text.v`, `fonts.v`, `types.v` | contexts and frames, windows and child windows, layout and ids, text, buttons, checkboxes, selectables, sliders, drags, number fields, trees and headers, tooltips, tables (with sort specs), tab bars, popups, modals and menus, keyboard chords and shortcuts, scrolling, the clipboard, the list clipper, themes, fonts from files |
| values | `widgets_drag.v`, `widgets_slider.v`, `widgets_input.v`, `widgets_value.v`, `values.v` | drags, sliders and number fields with 2, 3 and 4 components (`&[3]f32`), ranges, vertical sliders, angles, `f64`, generic scalars of every number type (`drag_scalar[u8]`), flag checkboxes, int radio buttons, `value_*`, `plot_lines` / `plot_histogram` of `[]f32` or a getter |
| color_style | `color.v`, `style.v`, `tool_window.v` | colour edits and pickers, colour buttons, RGB/HSV/`u32` conversions, colour options, `color_u32_*` and `push_style_*` variants, style colour names, `Style` (a V-owned ImGuiStyle to save and restore), the style editor and selectors, the about, user guide, debug log and ID stack windows |
| trees_lists | `trees.v`, `combo_list.v`, `multi_select.v`, `storage.v`, `text_filter.v` | tree nodes with separate ids, tree push, closable headers, tree open state, combo and list boxes (slices or getters), multi-select with `SelectionBasicStorage` / `SelectionExternalStorage`, `ImGuiStorage` and state storage, `TextFilter`, text ranges, `GuiTextBuffer` |
| windows_layout | `windows.v`, `layout.v`, `items.v`, `popups.v`, `tooltips.v`, `tables.v`, `columns.v` | window position, size, constraints, scroll and focus (also by name), cursor and scrolling in X and Y, item flags and queries, ids from pointers and ints, popups by id and on item click, `set_tooltip`, table queries and colours, angled headers, legacy columns |
| io_input | `io.v`, `input.v`, `input_text_callback.v`, `clipper.v`, `settings.v`, `logging.v`, `debug_tools.v`, `memory.v` | ImGuiIO input events (as methods of `&C.ImGuiIO`), mouse and keyboard queries, key names and owners, mouse cursor, input text callbacks, the rest of the list clipper, ini settings on disk and in memory, logging, debug tools, contexts and the allocator |
| fonts | `font_atlas.v`, `font.v`, `font_glyphs.v`, `fonts.v` | `FontAtlas` (fonts from files, memory and compressed data, custom rectangles, removal, sharing between contexts), `ImFont` and `ImFontBaked` (text size, word wrap, glyphs, rendering), glyph range builders, the FreeType loader flags, the font selector |
| drawing | `draw_list.v`, `draw_data.v`, `images.v`, `host_textures.c.v` | every `ImDrawList` primitive and path method, clip rectangles, channels and splitters, draw data and commands, window/background/foreground draw lists, `DrawList` for V-built geometry, `image` / `image_button` with a `TextureRef`, texture data; the host creates OpenGL textures from RGBA pixels or image files (`app.load_texture`) |
| dnd_docking | `drag_drop.v`, `docking.v`, `viewports.v` | drag and drop with payloads as bytes or plain values, dock spaces, window classes and dock ids, viewports, platform windows (multi-viewport: `AppConfig.viewports`) |
| plot | `plot/` | ImPlot, see [ImPlot](#implot-imguiplot) |

The raw layer stays available for everything, including Dear ImGui's internal API.

### The host

`imgui.App.new(cfg)` opens the window and sets everything up. `app.run(frame_fn)` calls
`frame_fn` once per frame until the window closes, then shuts down. For your own loop,
use `app.begin_frame()`, `app.end_frame()` and `app.shutdown()`.

- **Event-driven loop.** While nothing happens, the loop sleeps in
  `glfwWaitEventsTimeout(idle_timeout)`.
  - The timeout is 0.5 s by default, and shorter while a text field has focus, so the
    cursor blinks.
  - After any event, the loop renders `settle_frames` more frames.
  - `app.request_frames(n)` keeps it drawing (animations, progress).
- **`imgui.wake()`** makes the loop draw a frame. It is safe to call from any thread: a
  worker thread can push a result into a channel and call `wake()`, and the next frame
  reads the result. It is also safe while and after the app shuts down (then it does
  nothing): a lock serialises it with `glfwTerminate`.
- **Scale.** The window size, style sizes and fonts are multiplied by the primary
  monitor's content scale, once (on macOS that scale is 1: sizes are in points, and a
  Retina framebuffer is handled by the backends). (GLFW's `GLFW_SCALE_TO_MONITOR` is not used: on X11 it
  would scale the size a second time.) `scale:` or the environment variable
  `VIMGUI_SCALE` overrides it.
- **Popups.** `begin_popup_context_item`/`_window` open on a right-click; for another
  button pass e.g. `flags: imgui.popup_flags_mouse_button_left`.
- **Fonts.** FreeType renders all fonts.
  - The main font is `font_path`, or else the installed `font_family` (`sans-serif`,
    found with `fc-match` or in the system's font directories, see
    [Platforms](#platforms)).
  - `merge_fonts` add their glyphs to the main font, e.g. a symbol font.
  - `mono_family` is loaded as `app.mono_font`; use it with
    `imgui.push_font(app.mono_font, 0)`.
  - Without any font file, Dear ImGui's built-in font is used. A font file that cannot
    be loaded (missing, empty, not a font) falls back the same way.
  - To load more fonts, use `imgui.add_font_family('Noto Sans', size_pixels: 15)` (an
    installed family) or `imgui.add_font_file(path, size_pixels: 15)`; both take a
    `FontConfig`, as the font atlas methods do.
- **Textures.** `app.create_texture(pixels, w, h)`, `app.load_texture(path)` (PNG,
  JPEG, ... through stb_image) and `app.update_texture` make OpenGL textures;
  `tex.ref()` is the `TextureRef` for `imgui.image`, `image_button` and draw lists.
  Free them with `app.destroy_texture(mut tex)` before `app.shutdown()`.
- **Multi-viewport.** With `docking: true, viewports: true`, a window dragged out of the
  main window gets an OS window of its own (X11, Windows, macOS; Wayland does not let
  applications place windows, and Dear ImGui turns it off there).
- Other options: `vsync`, `theme`, `clear_color`, `docking`, `keyboard_nav`, `ini_path`
  (`''` means the window layout is not saved), and `max_frames` (or `VIMGUI_MAX_FRAMES`).
- **Screenshots.** With `max_frames`, `screenshot: 'x.ppm'` (or `VIMGUI_SCREENSHOT`)
  saves the last frame as a binary PPM, read back before it is shown: a way to see a
  window that no screen capture sees (WSLg, a CI display).
  `VIMGUI_MAX_FRAMES=60 VIMGUI_SCREENSHOT=demo.ppm build/demo`

## Testing your UI: `imgui.testing`

`import imgui.testing` runs Dear ImGui frames without a window: a context with the null
renderer (it accepts the 1.92 dynamic font textures, so fonts work without a GPU) and
input queued through ImGuiIO, as a platform backend would. Each frame's `ui` function
runs inside a window that covers the display (`window: false` to draw your own
windows).

```v
import imgui
import imgui.testing

struct Clicks {
mut:
	n int
}

fn test_ok_button() {
	mut h := testing.Harness.new() // display 800x600, 60 fps
	defer {
		h.free()
	}
	mut c := &Clicks{}
	ui := fn [mut c] (mut h testing.Harness) {
		if imgui.button('OK') {
			c.n++
		}
		h.record('ok') // remember the last item's rectangle
		imgui.same_line()
		imgui.button('Cancel')
		h.record('cancel')
	}
	h.frame(ui)               // lay out
	h.click_item('ok', ui)    // move, press, release: three frames
	assert c.n == 1
	assert h.overlaps() == [] // no two recorded items overlap
	assert h.clipped() == []  // every recorded item is fully visible
}
```

- `Harness.new(cfg)`: `display_size`, `delta_time`, `config_flags`, `freetype`,
  `window`, `window_size`, `window_flags`, `macos_behaviors`. One harness is current at
  a time; `free()` destroys its context. Dear ImGui's macOS input behaviour (Cmd for
  Ctrl in shortcuts and multi-selection, Alt to move by words), which it turns on by
  default on macOS, is off unless `macos_behaviors: true`, so a test's input means the
  same on every platform.
- Frames: `frame(ui)`, `run(n, ui)`.
- Input for the next frame: `mouse_move`, `mouse_down`, `mouse_up`, `mouse_wheel`,
  `key_down`, `key_up`, `input_chars` (text is never a format string).
- Interactions that run their frames: `click(pos, ui, button: .right)`,
  `click_item(name, ui)`, `double_click`, `drag(from, to, ui, steps: 5)`,
  `wheel(pos, delta, ui)`, `press(imgui.chord(.mod_ctrl, .s), ui)`,
  `type_text(s, ui)`.
- Items: `record(name)` inside a frame saves `testing.last_item()` (id, rectangle,
  clip rectangle); `item(name)`, `has_item`, `item_names`, `forget`; `ItemRect` has
  `size()`, `center()`, `contains()`, `overlaps()`, `clipped()`; `h.overlaps(names...)`
  and `h.clipped(names...)` check all recorded items (or the named ones).

A popup is positioned on its second frame: run one more frame after opening it before
clicking its items.

Tests that open a real window (`imgui.App`) can use the same skip rules as v-imgui's
own host tests:

```v
fn test_my_window() {
	if testing.skip_host_test('my window test') { // VIMGUI_SKIP_HOST_TEST=1, or no display
		return
	}
	mut app := imgui.App.new(title: 'test', hidden: true, max_frames: 3) or {
		if testing.skip_on_no_display(err, 'my window test') { // GLFW found no display
			return
		}
		assert false, err.msg()
		return
	}
	// ...
}
```

With `VIMGUI_REQUIRE_HOST_TEST=1` (for CI) both panic instead of skipping, so a test
cannot pass without having run.

A test that needs an installed font family gets its file from
`testing.system_font(family, what)`, which returns none (and says that `what` is
skipped) when the family is not installed, and panics instead with
`VIMGUI_REQUIRE_FONTS=1` or `VIMGUI_REQUIRE_HOST_TEST=1`:

```v
path := testing.system_font('sans-serif', 'my font test') or { return }
```

## Tests

`make test` runs:

- `tests/gen_binding_test.v` (generated) calls **every** generated function with typed
  arguments and reads **every** struct field into a typed variable. These run in a
  branch that is never taken.
  - It is compiled with `-cstrict` (`-Wall -Wextra`) plus
    `-Werror=incompatible-pointer-types -Werror=int-conversion`, so a wrong pointer or
    struct type in a declaration is a C error.
  - C converts scalars silently (a `float` return assigned to a V `bool` compiles), so
    the test also compares the size, float-ness and signedness of every scalar
    parameter, return value and field (about 3000) with its C type
    (`c/vimgui_typecheck.h`). The V side of that comparison is the generator's type
    table, i.e. the types it writes into the declarations; a hand edit of a generated
    file is caught by `tests/gen_tool_test.v` instead, which requires the committed
    files to equal fresh generator output. Signedness is not compared for enums: V flag
    enums are `u32`, C's flag typedefs `int`.
  - The program links, so every function exists in the library.
  - On Windows, `-Werror=incompatible-pointer-types` is left out (V's own Windows
    runtime has such a mismatch) and on macOS clang's discarded-const variant of it;
    both are still warnings, which the next point turns into failures for v-imgui's
    code. clang's messages do not name the C function they are in, so on macOS only
    the module's headers are checked that way.
  - gcc must not warn about anything in this module's code or headers, here or when
    all of the module is compiled with `-cstrict -no-skip-unused` (through
    `examples/demo`, and `examples/plot` for `imgui.plot`). `scripts/check_c_warnings.sh` reads the C compiler output
    (`-show-c-output`, kept in `build/strict-*.log`) and ignores only the warnings in
    V's own runtime, which `-Werror` would otherwise turn into errors.
- `tests/gen_layout_test.v` (generated) compares the layout of every struct with what
  the C++ compiler that built Dear ImGui sees (`c/vimgui_layout.cpp`): `sizeof` of the
  struct and `offsetof` of each field as V's C compiler sees them (cimgui.h, C mode),
  and the size of each field's V type.
- `tests/gen_enum_test.v` (generated) checks that every V enum member and constant has
  the value of its C enumerator.
- `tests/gen_plot_binding_test.v`, `tests/gen_plot_layout_test.v` and
  `tests/gen_plot_enum_test.v` (generated) do the same for ImPlot's binding (strict
  compile of every function and field, scalar types against `c/vimplot_typecheck.h`,
  layout against `c/vimplot_layout.cpp`, enum values), and `tests/plot_raw_test.v` runs
  headless frames with an ImPlot context next to the Dear ImGui one: a plot with a line,
  its size and fitted axes.
- `tests/plot_items_test.v` draws every generic plot item for every element type and
  checks the axes fitted to the data (all types must agree with `f64`);
  `tests/plot_test.v` covers the rest of `imgui.plot`: setup, subplots and aligned
  plots, drag tools moved by injected mouse drags, the legend (hiding items, popups),
  hovering, box selection, pixel/plot conversions, drag and drop, styles, colormaps and
  the tool windows. `make test-strict` also compiles `examples/plot` (all of the
  module) and `tests/plot_items_test.v` (every instance) without gcc warnings.
- `tests/gen_tool_test.v` runs the generator into an empty directory and checks that
  its output equals the committed files, that a second run writes nothing and leaves
  every modification time alone, and that after one file is edited only that one is
  written back.
- `tests/coverage_test.v` runs `tools/coverage` and checks that `COVERAGE.md` is
  current, that every entry of `coverage/` is valid (no unknown function, nothing both
  wrapped and raw-only, raw-only reasons that apply, every entry in its owner's file)
  and that every group is within its thresholds; also that the coverage figures quoted
  by hand in this README and in PLAN.md are the current ones. It also checks the
  C++-defaults rule: every argument that a wrapper passes for a C++ parameter with a
  default is an option with the same default, or accepted by a documented rule or by
  `coverage/defaults_allow.txt` with a reason (the Defaults sections of COVERAGE.md).
  `tools/coverage/coverage_test.v` and `tools/coverage/defaults_test.v` test the tool
  itself (call graphs through private helpers, raw-only parsing, rejected names, the
  classification of defaulted arguments and the allow-list). See
  [CONTRIBUTING.md](CONTRIBUTING.md).
- `tests/warnings_test.v` runs V's checker with `-W` (warnings are errors) on every
  example, test and tool, so V reports no warning about this module's code.
- `tests/core_test.v` and `tests/core_options_test.v` call every wrapper of the `core`
  group and check its effect; `tests/<group>_test.v` do the same for each group
  (`values`, `color_style`, `trees_lists`, `windows_layout`, `io_input`, `fonts`,
  `drawing`, `dnd_docking`), driving the widgets with injected mouse and keyboard input
  and checking values, layout, draw-list vertices and rendered text.
  `tests/drawing_host_test.v` and `tests/dnd_docking_host_test.v` need a display: OpenGL
  textures and image files, and multi-viewport platform windows. Argument checks that
  panic run in a copy of the test binary (`tests/drawing_panics_test.v`,
  `tests/plot_checks_test.v`, ...). `tests/testing_test.v` checks the harness (input,
  overlap and clipping detection).
- `tests/headless_test.v` runs frames without a window through `imgui.testing`. It
  checks that:
  - a button reports a click exactly on the release frame
  - a checkbox toggles
  - text input receives characters and grows its buffer
  - `%s %n` in text is drawn as text
  - tables, tabs, popups and the list clipper lay out
  - multi-column sort specs report the right direction, with every allocation filled
    with garbage first
  - a context popup opens on the requested mouse button only
  - internal dock node flags combine with public ones
  - FreeType fonts load (Dear ImGui's own fonts from the cimgui checkout, so no system
    font is needed), and empty or tiny font files are rejected instead of aborting
- `tests/host_test.v` opens a real window and renders frames. The frames only come
  quickly if `wake()` from a worker thread works; the worker keeps calling `wake()`
  through the shutdown. It also checks that the window size is scaled once. It is
  skipped only when there is no display (no `DISPLAY`/`WAYLAND_DISPLAY`, or GLFW cannot
  connect) or with `VIMGUI_SKIP_HOST_TEST=1`; any other failure to open the window
  fails it. With `VIMGUI_REQUIRE_HOST_TEST=1` a missing display fails the host tests
  instead of skipping them (`imgui.testing.skip_host_test`), and on X11 the
  multi-viewport test also requires multi-viewport support.

### CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every push and pull
request and weekly (so that a V master change that breaks v-imgui shows up), for each
[supported V version](#supported-v-versions) on each platform:

- **Linux** (`ubuntu-24.04`, pinned rather than `ubuntu-latest`, so that a new runner
  image cannot change the build):
  1. installs the apt packages and builds V with `scripts/install_v.sh` (cached per V
     commit);
  2. `make` from source (the cimgui and cimplot checkouts are cached per pinned
     revision);
  3. `make gen` and `make coverage`, each followed by `git diff --exit-code`: the
     committed binding and COVERAGE.md must be what the tools produce;
  4. `make fmt-check`;
  5. `make test` under `xvfb-run` with Mesa's llvmpipe (software OpenGL 4.5) and
     `VIMGUI_REQUIRE_HOST_TEST=1` and `VIMGUI_REQUIRE_FONTS=1`, so the host tests and the
     tests that need a system font really run;
  6. `make examples`, and runs each example for a few frames under xvfb
     (`VIMGUI_MAX_FRAMES`), the demo also through every tab (`VIMGUI_DEMO_TOUR=1`).
- **Windows** (`windows-2025`, MSYS2 UCRT64 with its MinGW-w64 gcc): builds V from source
  with that gcc (`scripts/install_v.sh` runs V's own makefile, which supports MSYS2),
  installs [Mesa for Windows](https://github.com/pal1000/mesa-dist-win) system-wide
  (its MinGW build, llvmpipe, `GALLIUM_DRIVER=llvmpipe`) for OpenGL 3+, then `make`, `make test` with
  the host tests required, `make examples`, checks that the examples import no MinGW
  DLL (`objdump -p`), and runs them with only the Windows directories on the `PATH`.
- **macOS** (`macos-14`, arm64, Apple clang): builds V, then `make`, `make test`,
  `make examples` and runs the examples. GLFW on macOS only accepts a
  hardware-accelerated OpenGL renderer, and the runners are virtual machines without
  one (`NSGL: Failed to find a suitable pixel format`). `scripts/macos_gl_probe.c`
  checks for one first: without it the job sets `VIMGUI_SKIP_HOST_TEST=1`, skips running
  the examples and says so in a warning annotation on the run; with one (a real Mac)
  the host tests are required as elsewhere. Everything else runs, including the
  headless tests and building the examples. (`macos-15` was probed too, on 2026-11-04:
  macOS 15.8, a software OpenGL 3.2 core renderer only.)

[`.github/workflows/release.yml`](.github/workflows/release.yml) builds and tests the
[prebuilt packages](#prebuilt-libraries) on every push (a dry run that uploads them as
workflow artifacts), and for a tag `v*` publishes them as the release:

1. builds each package from source on its platform and packs it with
   `scripts/prebuilt.sh package` (Linux on `ubuntu-22.04`, so that the libraries work
   with its glibc and newer ones, and with the X11 and Wayland headers, so that the GLFW
   backend has the same features as in a source build: `package` refuses a Linux
   library without them);
2. writes `SHA256SUMS` over the three packages;
3. on each platform (Linux on `ubuntu-24.04`), in a fresh checkout whose source fetches
   fail on purpose, installs the package with `VIMGUI_PREBUILT=1
   VIMGUI_PREBUILT_URL=<the artifacts>`, runs `make test-headless` and builds the
   examples against it; then checks the fallbacks: without a package to download, with
   a modified `c/` file (fingerprint mismatch; with `VIMGUI_PREBUILT=1` that fails
   instead) and with `VIMGUI_PREBUILT=0`, `make` turns to building from source;
4. for a tag: checks that it is the version in `v.mod`, attests the packages' build
   provenance and creates the GitHub release with the packages and `SHA256SUMS`.

## Pinned versions

| what | version |
|------|---------|
| cimgui | `053280dfff63a74cc56a3e493671bee4bb6c60e4` |
| Dear ImGui | 1.92.8 docking, `b61e56346a92cfcaf1f43a545ca37b0b32239654` |
| cimplot | `999ce3e173aa0d7b5a3d08d6727dda028b7e8e25` |
| ImPlot | 1.1 WIP, `1351ab2c46d7a05a60f3533047bfba8a953520a1` |
| GLFW (Windows, macOS) | 3.5.1, `d9d6f0f1f967807ffade6598ea9a631ebaf37a56` |
| FreeType (Windows, macOS) | 2.14.3, `0a0221a1347e2f1e07c395263540026e9a0aa7c7` |

They are set in `scripts/fetch_cimgui.sh`, `scripts/fetch_cimplot.sh` and
`scripts/fetch_deps.sh`. cimplot is generated against cimgui, so upgrade them together.
A new pin changes the source fingerprint, so a release made before it is no longer
used as a prebuilt package. To upgrade:
1. Change the pins.
2. Run `make`, `make gen` and `make test`.
3. Fix what the strict check reports in the idiomatic layer.

## Licences

v-imgui is MIT licensed (see `LICENSE`).
- The library it builds contains Dear ImGui (MIT, Omar Cornut) and cimgui (MIT, Stephan
  Dilly); the ImPlot library contains ImPlot (MIT, Evan Pezent) and cimplot (MIT,
  Victor Bombí). All are downloaded at build time, or come compiled in the prebuilt
  package, whose licences `make` installs into `build/licenses/`.
- On Linux, FreeType (FreeType License or GPLv2) and GLFW (zlib) are linked dynamically
  from the system. On Windows and macOS they are built from source and linked
  statically: GLFW under the zlib licence (with SDL_GameControllerDB's gamepad mappings,
  zlib, Sam Lantinga), FreeType under the FreeType License, whose credit requirement
  applies to programs built with v-imgui there (see the notices).

See `THIRD_PARTY_NOTICES.md`.

## Next steps

[PLAN.md](PLAN.md): coverage is measured (M1), the whole public Dear ImGui API (M2) and
ImPlot (M3) are wrapped and tested. M4, a public module, and M5, platforms and prebuilt
releases, are done: v-imgui works with V master as well as the pinned V, CI on GitHub
Actions is green on Linux, Windows and macOS, and the first release,
[v0.1.0](https://github.com/MartenH/v-imgui/releases/tag/v0.1.0), publishes the
prebuilt packages for the three platforms (release run
[41941704494](https://github.com/MartenH/v-imgui/actions/runs/41941704494)). Still to
do: registering the module on vpm, a manual step for the owner, and running the host on
a real Mac.
