// Package imgui: Dear ImGui (docking branch) for V.
//
// - gen_*.v: the raw binding, generated from cimgui by tools/gen. Every cimgui function
//   is declared as `fn C.igXxx(...)`, every struct as `C.ImGuiXxx`; every enum is a V
//   enum without the `ImGui` prefix (`WindowFlags`, `Col`, `Key`, ...).
// - widgets.v, text.v, ...: the idiomatic layer (V strings, Vec2/Vec4, mut out-params).
// - host.c.v: a GLFW + OpenGL 3 window host with an event-driven frame loop.
//
// The native libraries (build/libvimgui.a; on Windows and macOS also build/libglfw3.a and
// build/libfreetype.a) and build/include are installed by `make` in the module
// directory, from a prebuilt package or built from source: the same files either way.
module imgui

#flag -I@VMODROOT/c
#flag -I@VMODROOT/build/include
// Linux: the system's GLFW, FreeType and OpenGL.
#flag linux @VMODROOT/build/libvimgui.a
#flag linux -lglfw -lGL -lfreetype -lstdc++ -lm
// Windows (MinGW-w64 gcc, UCRT): GLFW and FreeType are bundled; the C++ runtime, libgcc
// and winpthreads (which MSYS2's libstdc++ uses, e.g. in operator new[]) are linked
// statically, so programs need no MinGW DLLs.
#flag windows @VMODROOT/build/libvimgui.a
#flag windows @VMODROOT/build/libglfw3.a
#flag windows @VMODROOT/build/libfreetype.a
#flag windows -static-libgcc -Wl,-Bstatic -lstdc++ -lwinpthread -Wl,-Bdynamic
// gdi32 is passed through -Wl: V turns a program that links `-lgdi32` into a GUI
// (`-mwindows`) program without a console, whose println output is lost. Programs stay
// console programs; build with `v -subsystem windows` for one without a console window.
#flag windows -lopengl32 -Wl,-lgdi32 -luser32 -lshell32 -limm32 -lkernel32
// macOS: GLFW and FreeType are bundled; OpenGL and the windowing come from frameworks.
#flag darwin -DGL_SILENCE_DEPRECATION
#flag darwin @VMODROOT/build/libvimgui.a
#flag darwin @VMODROOT/build/libglfw3.a
#flag darwin @VMODROOT/build/libfreetype.a
#flag darwin -framework Cocoa -framework IOKit -framework CoreFoundation -framework CoreVideo
#flag darwin -framework QuartzCore -framework OpenGL -lc++
#include "vimgui.h"
