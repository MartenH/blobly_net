// vimgui.h - the C view of Dear ImGui that the V module compiles against.
// It is cimgui.h (+ the GLFW/OpenGL 3 part of cimgui_impl.h) in plain C mode, with
// the shared configuration from vimgui_config.h, plus the generated field accessors
// and the redirects of the functions that use a narrow enum (vimgui_narrow.h) or
// return a pointer to const (vimgui_unconst.h).
#ifndef VIMGUI_H
#define VIMGUI_H

#include "vimgui_config.h"

#ifndef CIMGUI_DEFINE_ENUMS_AND_STRUCTS
#define CIMGUI_DEFINE_ENUMS_AND_STRUCTS
#endif
#ifndef CIMGUI_USE_GLFW
#define CIMGUI_USE_GLFW
#endif
#ifndef CIMGUI_USE_OPENGL3
#define CIMGUI_USE_OPENGL3
#endif

#include "cimgui.h"
#include "cimgui_impl.h"
#include "vimgui_bitfields.h"
#include "vimgui_narrow.h"

// Dear ImGui's null backend (backends/imgui_impl_null.cpp, built with C linkage):
// a renderer that accepts textures without drawing, for headless use and tests.
// cimgui does not wrap it, so it is declared here.
CIMGUI_API bool ImGui_ImplNull_Init(void);
CIMGUI_API void ImGui_ImplNull_Shutdown(void);
CIMGUI_API void ImGui_ImplNull_NewFrame(void);
CIMGUI_API bool ImGui_ImplNullPlatform_Init(void);
CIMGUI_API void ImGui_ImplNullPlatform_Shutdown(void);
CIMGUI_API void ImGui_ImplNullPlatform_NewFrame(void);
CIMGUI_API bool ImGui_ImplNullRender_Init(void);
CIMGUI_API void ImGui_ImplNullRender_Shutdown(void);
CIMGUI_API void ImGui_ImplNullRender_NewFrame(void);
CIMGUI_API void ImGui_ImplNullRender_RenderDrawData(ImDrawData* draw_data);

// The struct layout as the C++ compiler sees it (c/vimgui_layout.cpp, generated), for
// tests/gen_layout_test.v. Declared here because C99 and later have no implicit
// declarations (an error in clang and gcc 14+).
long long vimgui_cpp_layout(const char* name);
int vimgui_cpp_layout_count(void);

// Last: its macros rename the const-returning functions declared above.
#include "vimgui_unconst.h"

#endif // VIMGUI_H
