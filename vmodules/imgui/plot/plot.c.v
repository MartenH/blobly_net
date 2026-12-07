// Package plot: ImPlot (https://github.com/epezent/implot) for V, as module imgui.plot.
//
// - gen_*.v: the raw binding, generated from cimplot by tools/gen. Every cimplot
//   function is declared as `fn C.ImPlot_Xxx(...)` (all overloads, including the
//   per-type instances of the plotting templates: `C.ImPlot_PlotLine_FloatPtrInt`,
//   `C.ImPlot_PlotLine_doublePtrInt`, ...), every struct as `C.ImPlotXxx` (value types
//   with cimplot's C-mode name: `C.ImPlotPoint_c`, `C.ImPlotSpec_c`, ...), every enum
//   as a V enum without the `ImPlot` prefix (`Flags`, `AxisFlags`, `Col`, `Axis`, ...).
//   The Dear ImGui types they use come from module imgui (`C.ImVec2_c`, `imgui.MouseButton`).
//
// ImPlot needs its own context next to the Dear ImGui one: C.ImPlot_CreateContext()
// after imgui's, C.ImPlot_DestroyContext() before it.
//
// The native library (build/libvimplot.a: ImPlot and cimplot, built with the same flags
// and Dear ImGui configuration as build/libvimgui.a) is built by `make` in the module
// directory. Only programs that import imgui.plot link it.
module plot

// cimplot.h is in build/include, which module imgui adds to the include path.
// V puts these after module imgui's flags on the link line, so the libraries ImPlot
// needs are named again after it: static archives and --as-needed shared libraries
// only satisfy references made before them.
#flag linux @VMODROOT/build/libvimplot.a
#flag linux @VMODROOT/build/libvimgui.a
#flag linux -lstdc++ -lm
#flag windows @VMODROOT/build/libvimplot.a
#flag windows @VMODROOT/build/libvimgui.a
#flag windows @VMODROOT/build/libglfw3.a
#flag windows @VMODROOT/build/libfreetype.a
#flag windows -Wl,-Bstatic -lstdc++ -lwinpthread -Wl,-Bdynamic
#flag darwin @VMODROOT/build/libvimplot.a
#flag darwin @VMODROOT/build/libvimgui.a
#flag darwin @VMODROOT/build/libglfw3.a
#flag darwin @VMODROOT/build/libfreetype.a
#flag darwin -lc++
#include "vimplot.h"
