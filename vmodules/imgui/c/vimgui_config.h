// vimgui_config.h - the ONE Dear ImGui configuration used by every translation unit.
//
// The native build passes -DIMGUI_USER_CONFIG="vimgui_config.h" to every C++ file
// (imgui core, freetype loader, cimgui, backends, helpers), and the V side includes
// this header before cimgui.h. Dear ImGui aborts with "Mismatched struct layout" when
// translation units disagree on these flags, so they live here and nowhere else.
#ifndef VIMGUI_CONFIG_H
#define VIMGUI_CONFIG_H

#ifndef IMGUI_DISABLE_OBSOLETE_FUNCTIONS
#define IMGUI_DISABLE_OBSOLETE_FUNCTIONS 1
#endif

// FreeType rasterizer (crisp, hinted text). stb_truetype stays enabled as well:
// defining IMGUI_ENABLE_FREETYPE alone disables stb_truetype, and cimgui.cpp still
// references the stb font loader.
#ifndef IMGUI_ENABLE_FREETYPE
#define IMGUI_ENABLE_FREETYPE 1
#endif
#ifndef IMGUI_ENABLE_STB_TRUETYPE
#define IMGUI_ENABLE_STB_TRUETYPE 1
#endif

// cimgui.h marks its functions __declspec(dllexport) on Windows unless this is set; the
// libraries are static, so nothing is exported. (No effect elsewhere.)
#ifndef CIMGUI_NO_EXPORT
#define CIMGUI_NO_EXPORT 1
#endif

#ifdef __cplusplus
// The GLFW and OpenGL 3 backends export plain C symbols, so V (and cimgui_impl.h)
// can call ImGui_ImplGlfw_* / ImGui_ImplOpenGL3_* directly.
#ifndef IMGUI_IMPL_API
#define IMGUI_IMPL_API extern "C"
#endif
#endif

#endif // VIMGUI_CONFIG_H
