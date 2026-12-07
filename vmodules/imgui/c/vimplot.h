// vimplot.h - the C view of ImPlot that module imgui.plot compiles against.
// It is vimgui.h (Dear ImGui, see there) followed by cimplot.h in plain C mode, plus the
// generated field accessors and the redirects of the functions that use a narrow enum
// (vimplot_narrow.h) or return a pointer to const (vimplot_unconst.h).
// ImPlot is built with the same Dear ImGui configuration (vimgui_config.h) as the rest.
#ifndef VIMPLOT_H
#define VIMPLOT_H

#include "vimgui.h"
#include "cimplot.h"
#include "vimplot_bitfields.h"
#include "vimplot_narrow.h"

// The struct layout as the C++ compiler sees it (c/vimplot_layout.cpp, generated), for
// tests/gen_plot_layout_test.v. Declared here because C99 and later have no implicit
// declarations (an error in clang and gcc 14+).
long long vimplot_cpp_layout(const char* name);
int vimplot_cpp_layout_count(void);

// Last: its macros rename the const-returning functions declared above.
#include "vimplot_unconst.h"

#endif // VIMPLOT_H
