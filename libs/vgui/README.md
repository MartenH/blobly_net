# vgui — the app's UI facade over v-imgui

A small V module over **[v-imgui](https://github.com/MartenH/v-imgui)** (Dear ImGui with docking
and multi-viewport, and ImPlot, on a **GLFW + OpenGL3** host), vendored in `vmodules/imgui`.

**Status: this is the GUI layer of blobly_net.** `cmd/blobly_net` is built on it — every panel,
plot and widget in the app is a `vgui.*` call, and CI compile-links it on Linux and Windows on
every push. It started life as a spike to evaluate migrating off `vlang/gui` (structurally
single-window); that migration landed 2026-07-06 and the rationale is preserved in
**`docs/gui_toolkit_evaluation.md`**. Until v-imgui existed the same API sat on a C++ glue file
over cimgui and cimplot; it is V over v-imgui now, with no C or C++ of its own.

It stays a **standalone module** rather than app code: the API is generic ImGui/ImPlot, the
`examples/` build without the app, and the app's ~2400 calls go through a few hundred functions
here rather than through v-imgui's full API, which keeps an imgui or v-imgui bump in one place.

## Design

- **The app's vocabulary over v-imgui's**: string-and-scalar calls (`vgui.button('Start')`,
  `vgui.table_begin(...)`), the state ImGui keeps between frames held here, and the composites
  the app draws in several panels (the trace swimlane, sparklines, the splitters) written once.
- **Event-driven loop** (`glfwWaitEventsTimeout`, v-imgui's host) for low idle CPU. `VGUI_POLL=1`
  switches to a 60fps poll loop (high CPU — stress/screenshots only).

## Files

| file | what |
|------|------|
| `vgui.v`        | the module's types and the calls the app makes most |
| `host.v`        | the window, the frame loop, fonts, themes, screenshots and the settings file |
| `widgets.v`     | buttons, inputs, combos, trees, tables, menus, popups, tooltips |
| `layout.v`      | windows, children, docking, splitters, cursor and spacing |
| `plot.v`        | sparklines, line plots, snapping and the swimlane over v-imgui's `imgui.plot` |
| `examples/trace_chart/` | swimlane demo importing only `os` + `vgui`. **CI builds this with the repository root OFF the path** (this folder's own `v.mod` roots its imports), which is what proves this module has no app dependency |
| `shots/`        | screenshots from the toolkit evaluation, referenced by `docs/gui_toolkit_evaluation.md` |

## Build & run

v-imgui is found through `VMODULES` (through `-path`, V refuses its empty flag enums), and its
native libraries are installed into `vmodules/imgui/build` by its Makefile: the prebuilt package
of the vendored release where one fits, else a build from source. `scripts/run_gui.sh` does both
for the app.

Linux / WSL (`.github/workflows/ci.yml` is the source of truth for the packages):

```sh
sudo apt install g++ make curl pkg-config libglfw3-dev libfreetype-dev libgl1-mesa-dev
make -C vmodules/imgui
VMODULES=$PWD/vmodules v -cc gcc -path "@vlib|libs|@vmodules" run libs/vgui/examples/trace_chart/trace_chart.v
```

Windows, from an MSYS2 **UCRT64** shell (`.github/workflows/windows.yml` is the recipe; v-imgui's
Windows libraries carry GLFW and FreeType, linked statically, so the exe needs no MinGW DLLs):

```sh
pacman -S --needed git make curl mingw-w64-ucrt-x86_64-gcc
make -C vmodules/imgui
VMODULES="$(cygpath -m "$PWD/vmodules")" v -cc gcc -path "@vlib|libs|@vmodules" \
  -o trace_chart.exe libs/vgui/examples/trace_chart/trace_chart.v
```

Drag a panel's title bar out → it becomes its own OS window (drag to another monitor). In the
swimlane: **drag = pan, scroll = zoom, double-click = fit** (ImPlot native).

## Updating v-imgui

`scripts/vendor_vimgui.sh <commit>` copies a commit of the public repository into
`vmodules/imgui` (without its tests, examples, generators and CI) and records it in
`vmodules/imgui/VENDORED`. The copy is never edited here. v-imgui pins the V it is tested with;
move this repository's `.v-version` with it.

## Gotchas

- **WSLg capture:** `import -window` returns black for the *main* GL window but captures
  secondary viewport windows fine; the robust path is a read of the back buffer before the swap,
  exposed as `VGUI_SHOT=<path.ppm>`.
- **imgui 1.92.8 swapped `ImDrawList::AddRect` args** (`…, thickness, flags` now).
