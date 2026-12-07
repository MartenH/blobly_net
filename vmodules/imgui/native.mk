# native.mk - how the native libraries are built from source (included by the Makefile).
#
#   build/libvimgui.a    Dear ImGui, its FreeType loader, cimgui, the GLFW, OpenGL 3 and
#                        null backends, c/vimgui_*.cpp
#   build/libvimplot.a   ImPlot, cimplot, c/vimplot_*.cpp (only module imgui.plot links it)
#   build/libglfw3.a     GLFW (Windows and macOS only: Linux uses the system's GLFW)
#   build/libfreetype.a  FreeType (Windows and macOS only: Linux uses the system's)
#   build/include/       the headers the V compilation needs besides c/: cimgui.h,
#                        cimgui_impl.h, cimplot.h (and GLFW/ on Windows and macOS)
#
# A prebuilt package (scripts/prebuilt.sh) holds exactly these files, so the module's
# #flag and #include lines are the same for both. This file, c/* and the fetch scripts
# are what the source fingerprint of a prebuilt package hashes: whatever changes the
# libraries must be in one of them.
#
# Every C++ file (ImPlot's included) is compiled with the same flags, and the Dear ImGui
# configuration lives in c/vimgui_config.h only: imgui aborts at startup when
# translation units disagree about it ("Mismatched struct layout").

BUILD    := build
CIMGUI   := $(BUILD)/cimgui
IMGUI    := $(CIMGUI)/imgui
OBJ      := $(BUILD)/obj
LIB      := $(BUILD)/libvimgui.a
CIMPLOT  := $(BUILD)/cimplot
IMPLOT   := $(CIMPLOT)/implot
PLOT_LIB := $(BUILD)/libvimplot.a
INC      := $(BUILD)/include
GLFW     := $(BUILD)/glfw
FREETYPE := $(BUILD)/freetype
GLFW_LIB := $(BUILD)/libglfw3.a
FT_LIB   := $(BUILD)/libfreetype.a

# The platform: linux, windows (MSYS2/MinGW-w64 gcc) or macos.
UNAME_S := $(shell uname -s 2>/dev/null || echo unknown)
ifneq ($(filter MINGW% MSYS% UCRT% CLANG%,$(UNAME_S)),)
PLATFORM_OS := windows
else ifeq ($(UNAME_S),Darwin)
PLATFORM_OS := macos
else
PLATFORM_OS := linux
endif

# make's built-in default for CC is `cc`, which MinGW-w64 does not always have.
ifeq ($(origin CC),default)
CC := gcc
endif
ifeq ($(origin CXX),default)
CXX := g++
endif

CFLAGS   ?= -O2
CXXFLAGS ?= -O2
# C++17 with GNU extensions: g++'s default, which Apple clang's (C++98) is not.
CXXFLAGS += -std=gnu++17 -fno-threadsafe-statics -fno-exceptions -fno-rtti

ifeq ($(PLATFORM_OS),linux)
# The system's GLFW 3 and FreeType (pkg-config), as the V module links them.
FT_CFLAGS := $(shell pkg-config --cflags freetype2 2>/dev/null || echo -I/usr/include/freetype2)
GLFW_CFLAGS := $(shell pkg-config --cflags glfw3 2>/dev/null)
CXXFLAGS += -fPIC
DEP_LIBS :=
DEP_HEADERS :=
else
# GLFW and FreeType from the pinned sources (scripts/fetch_deps.sh), linked statically.
FT_CFLAGS := -I$(FREETYPE)/include
GLFW_CFLAGS := -I$(GLFW)/include
DEP_LIBS := $(GLFW_LIB) $(FT_LIB)
DEP_HEADERS := $(INC)/GLFW/glfw3.h $(INC)/GLFW/glfw3native.h
endif

ifeq ($(PLATFORM_OS),macos)
# arm64 (Apple silicon) for macOS 11 and later; OpenGL is deprecated there but works.
MACOS_FLAGS := -mmacosx-version-min=11.0 -DGL_SILENCE_DEPRECATION
CFLAGS += -fPIC $(MACOS_FLAGS)
CXXFLAGS += -fPIC $(MACOS_FLAGS)
endif

CPPFLAGS := -Ic -I$(CIMGUI) -I$(IMGUI) -I$(IMGUI)/backends -I$(CIMPLOT) -I$(IMPLOT) \
	-DIMGUI_USER_CONFIG='"vimgui_config.h"' $(FT_CFLAGS) $(GLFW_CFLAGS)

# Dear ImGui core, the FreeType font loader, the cimgui C API and the backends.
IMGUI_SRC := $(IMGUI)/imgui.cpp $(IMGUI)/imgui_draw.cpp $(IMGUI)/imgui_tables.cpp \
	$(IMGUI)/imgui_widgets.cpp $(IMGUI)/imgui_demo.cpp \
	$(IMGUI)/misc/freetype/imgui_freetype.cpp
CIMGUI_SRC_FILES := $(CIMGUI)/cimgui.cpp
BACKEND_SRC := $(IMGUI)/backends/imgui_impl_glfw.cpp $(IMGUI)/backends/imgui_impl_opengl3.cpp \
	$(IMGUI)/backends/imgui_impl_null.cpp
VIMGUI_SRC := c/vimgui_layout.cpp c/vimgui_narrow.cpp c/vimgui_host.cpp
SRC := $(IMGUI_SRC) $(CIMGUI_SRC_FILES) $(BACKEND_SRC) $(VIMGUI_SRC)
OBJS := $(addprefix $(OBJ)/,$(notdir $(SRC:.cpp=.o)))

# ImPlot, the cimplot C API and the generated helpers of module imgui.plot (same flags).
PLOT_SRC := $(CIMPLOT)/cimplot.cpp $(IMPLOT)/implot.cpp $(IMPLOT)/implot_items.cpp \
	$(IMPLOT)/implot_demo.cpp c/vimplot_layout.cpp c/vimplot_narrow.cpp
PLOT_OBJS := $(addprefix $(OBJ)/,$(notdir $(PLOT_SRC:.cpp=.o)))

# GLFW 3.5 (src/CMakeLists.txt of the pinned version): the shared part, the null
# platform, and the OS's own platform, time, thread and module code.
GLFW_COMMON := context.c init.c input.c monitor.c platform.c vulkan.c window.c \
	egl_context.c osmesa_context.c null_init.c null_monitor.c null_window.c null_joystick.c
ifeq ($(PLATFORM_OS),windows)
GLFW_OS_SRC := win32_time.c win32_module.c win32_thread.c win32_init.c win32_joystick.c \
	win32_monitor.c win32_window.c wgl_context.c
GLFW_DEFS := -D_GLFW_WIN32 -DUNICODE -D_UNICODE
else
GLFW_OS_SRC := macos_time.c posix_module.c posix_thread.c cocoa_init.m cocoa_joystick.m \
	cocoa_monitor.m cocoa_window.m nsgl_context.m
GLFW_DEFS := -D_GLFW_COCOA
endif
GLFW_SRC_FILES := $(addprefix $(GLFW)/src/,$(GLFW_COMMON) $(GLFW_OS_SRC))
GLFW_OBJS := $(addprefix $(OBJ)/glfw/,$(addsuffix .o,$(basename $(GLFW_COMMON) $(GLFW_OS_SRC))))

# FreeType 2.14 with its default options (include/freetype/config/ftoption.h): no
# HarfBuzz, libpng, Brotli or bzip2; zlib (for WOFF fonts) is the copy inside FreeType's
# own sources. The modules are those of c/vimgui_ftmodule.h: the outline formats, the
# hinters and the renderers Dear ImGui uses.
FT_SRC := src/autofit/autofit.c src/base/ftbase.c src/base/ftbbox.c src/base/ftbdf.c \
	src/base/ftbitmap.c src/base/ftcid.c src/base/ftfstype.c src/base/ftgasp.c \
	src/base/ftglyph.c src/base/ftgxval.c src/base/ftinit.c src/base/ftmm.c \
	src/base/ftotval.c src/base/ftpatent.c src/base/ftpfr.c src/base/ftstroke.c \
	src/base/ftsynth.c src/base/fttype1.c src/base/ftwinfnt.c src/cff/cff.c \
	src/cid/type1cid.c src/gzip/ftgzip.c src/psaux/psaux.c src/pshinter/pshinter.c \
	src/psnames/psnames.c src/raster/raster.c src/sfnt/sfnt.c src/smooth/smooth.c \
	src/truetype/truetype.c src/type1/type1.c src/type42/type42.c
FT_CONFIG := -DFT2_BUILD_LIBRARY -DFT_CONFIG_MODULES_H='"vimgui_ftmodule.h"' -Ic
ifeq ($(PLATFORM_OS),windows)
FT_SRC += builds/windows/ftsystem.c builds/windows/ftdebug.c
FT_DEFS := $(FT_CONFIG) -D_CRT_SECURE_NO_WARNINGS -D_CRT_NONSTDC_NO_WARNINGS
else
FT_SRC += src/base/ftsystem.c src/base/ftdebug.c
FT_DEFS := $(FT_CONFIG) -fvisibility=hidden
endif
FT_SRC_FILES := $(addprefix $(FREETYPE)/,$(FT_SRC))
FT_OBJS := $(addprefix $(OBJ)/freetype/,$(notdir $(FT_SRC:.c=.o)))

# The headers of build/include.
HEADERS := $(INC)/cimgui.h $(INC)/cimgui_impl.h $(INC)/cimplot.h $(DEP_HEADERS)

.PHONY: native fetch unstamp

# The libraries and headers, from source.
native: $(LIB) $(PLOT_LIB) $(DEP_LIBS) $(HEADERS)
	@rm -f $(BUILD)/prebuilt.txt

# build/prebuilt.txt says that the libraries in build/ are a prebuilt package's
# (scripts/prebuilt.sh): it goes before anything of a source build is written, so that
# a source build, even one that fails halfway, never leaves a library under it. Every
# object, library and header rule has it as an order-only prerequisite.
unstamp:
	@rm -f $(BUILD)/prebuilt.txt

fetch: $(CIMGUI)/.fetched $(CIMPLOT)/.fetched $(if $(DEP_LIBS),$(BUILD)/.deps-fetched)

$(CIMGUI)/.fetched: scripts/fetch_cimgui.sh
	./scripts/fetch_cimgui.sh
	touch $@

$(CIMPLOT)/.fetched: scripts/fetch_cimplot.sh
	./scripts/fetch_cimplot.sh
	touch $@

$(BUILD)/.deps-fetched: scripts/fetch_deps.sh
	./scripts/fetch_deps.sh
	touch $@

$(SRC): | $(CIMGUI)/.fetched
$(PLOT_SRC): | $(CIMGUI)/.fetched $(CIMPLOT)/.fetched
$(GLFW_SRC_FILES) $(FT_SRC_FILES) $(GLFW)/include/GLFW/glfw3.h $(GLFW)/include/GLFW/glfw3native.h: | $(BUILD)/.deps-fetched

# One rule per object, with the source's full path (no vpath: the sources do not exist
# before they are fetched, and make 3.81, macOS's, does not search for them then).
# On Windows and macOS the backends and c/vimgui_host.cpp include the bundled GLFW's
# header, and imgui_freetype.cpp the bundled FreeType's: fetch them first.
define cxx_rule
$(OBJ)/$(notdir $(1:.cpp=.o)): $(1) c/vimgui_config.h $(CIMGUI)/.fetched $(if $(DEP_LIBS),$(BUILD)/.deps-fetched) | $(OBJ) unstamp
	$$(CXX) $$(CPPFLAGS) $$(CXXFLAGS) -c $$< -o $$@
endef
$(foreach f,$(SRC) $(PLOT_SRC),$(eval $(call cxx_rule,$(f))))

$(PLOT_OBJS): $(CIMPLOT)/.fetched

$(OBJ) $(OBJ)/glfw $(OBJ)/freetype $(INC)/GLFW:
	mkdir -p $@

$(LIB): $(OBJS) | unstamp
	rm -f $@
	ar rcs $@ $(OBJS)
	@echo "built $@"

$(PLOT_LIB): $(PLOT_OBJS) | unstamp
	rm -f $@
	ar rcs $@ $(PLOT_OBJS)
	@echo "built $@"

$(OBJ)/glfw/%.o: $(GLFW)/src/%.c $(BUILD)/.deps-fetched | $(OBJ)/glfw unstamp
	$(CC) $(CFLAGS) $(GLFW_DEFS) -I$(GLFW)/include -c $< -o $@

$(OBJ)/glfw/%.o: $(GLFW)/src/%.m $(BUILD)/.deps-fetched | $(OBJ)/glfw unstamp
	$(CC) $(CFLAGS) $(GLFW_DEFS) -I$(GLFW)/include -c $< -o $@

$(GLFW_LIB): $(GLFW_OBJS) | unstamp
	rm -f $@
	ar rcs $@ $(GLFW_OBJS)
	@echo "built $@"

# FreeType's sources are in several directories: one pattern rule per object, by name.
define ft_rule
$(OBJ)/freetype/$(notdir $(1:.c=.o)): $(FREETYPE)/$(1) $(BUILD)/.deps-fetched | $(OBJ)/freetype unstamp
	$$(CC) $$(CFLAGS) $$(FT_DEFS) -I$(FREETYPE)/include -c $$< -o $$@
endef
$(foreach f,$(FT_SRC),$(eval $(call ft_rule,$(f))))

$(FT_LIB): $(FT_OBJS) | unstamp
	rm -f $@
	ar rcs $@ $(FT_OBJS)
	@echo "built $@"

$(INC)/cimgui.h $(INC)/cimgui_impl.h: $(INC)/%: $(CIMGUI)/.fetched | unstamp
	mkdir -p $(INC)
	cp $(CIMGUI)/$* $@

$(INC)/cimplot.h: $(CIMPLOT)/.fetched | unstamp
	mkdir -p $(INC)
	cp $(CIMPLOT)/cimplot.h $@

$(INC)/GLFW/%.h: $(BUILD)/.deps-fetched | $(INC)/GLFW unstamp
	cp $(GLFW)/include/GLFW/$*.h $@
