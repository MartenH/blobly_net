# v-imgui native libraries, code generation and tests.
#
#   make          install the native libraries: the prebuilt package of this release when
#                 it matches this checkout (scripts/prebuilt.sh), else build them from
#                 source: fetch the pinned cimgui + Dear ImGui and cimplot + ImPlot (and on
#                 Windows and macOS GLFW and FreeType) and build build/libvimgui.a (Dear
#                 ImGui) and build/libvimplot.a (ImPlot)
#   make native   build the native libraries from source (native.mk)
#   make prebuilt install the prebuilt package, or fail
#   make gen      regenerate the raw bindings from cimgui's and cimplot's JSON (deterministic)
#   make test     run the V tests (strict binding check, coverage, no V warnings, headless frames,
#                 host smoke test)
#   make test-strict, make test-main  the two halves of make test
#   make test-headless  the tests that need neither a window nor the cimgui/cimplot
#                 checkouts (what CI runs against a prebuilt package)
#   make coverage measure the public API coverage and write COVERAGE.md (deterministic)
#   make examples build the examples into build/
#   make fmt-check  check that the hand-written V files are formatted (v fmt -verify)
#   make clean    remove the objects, libraries, headers and licences of build/ (keeps the
#                 source checkouts), so the next `make` tries the prebuilt package again
#
# ImPlot is a second library, build/libvimplot.a, that only module imgui.plot links:
# a program that does not import imgui.plot links nothing of it.

V        ?= v
VFLAGS   ?= -cc gcc

.DEFAULT_GOAL := all
include native.mk

.PHONY: all prebuilt gen coverage test test-strict test-main test-headless examples fmt-check fmt-files \
	clean distclean

# The libraries: the prebuilt package of this version when it matches this checkout
# (VIMGUI_PREBUILT=0 never uses one, VIMGUI_PREBUILT=1 requires one), else from source.
all:
	@./scripts/prebuilt.sh install || { [ "$${VIMGUI_PREBUILT:-}" != 1 ] && \
		$(MAKE) --no-print-directory native; }

prebuilt:
	VIMGUI_PREBUILT=1 ./scripts/prebuilt.sh install

# V runs with a private module path whose only entry is this checkout (as `imgui`),
# so the tests and examples use this copy even if another one is in ~/.vmodules.
# The link must never lead to another checkout (this one moved or copied): on POSIX it
# is relative (../..), and made again when it is anything else (an older absolute one).
# On Windows it is a directory junction (MSYS2's ln -s would copy the checkout), which
# is always absolute: its directory is named after this checkout's path, so a moved or
# copied checkout makes a new one. V, a Windows program, is given Windows paths. The
# paths are quoted: the checkout's path may have spaces (C:\Users\First Last\...).
ifeq ($(PLATFORM_OS),windows)
VMODS    := $(BUILD)/vmodules/$(shell printf '%s' "$(CURDIR)" | cksum | cut -d' ' -f1)
VENV     := VMODULES="$(shell cygpath -m "$(abspath $(VMODS))")" V_MACOS_V3_NO_FALLBACK=1
else
VMODS    := $(BUILD)/vmodules
VENV     := VMODULES="$(abspath $(VMODS))" V_MACOS_V3_NO_FALLBACK=1
endif
STRICT_CFLAGS := -Werror=incompatible-pointer-types -Werror=int-conversion
ifeq ($(PLATFORM_OS),macos)
# clang counts a discarded const among the incompatible pointer types (gcc warns about it
# separately), and V's own runtime has such conversions. clang's messages do not name
# the C function they are in, so check_c_warnings.sh can only check the headers there.
STRICT_CFLAGS += -Wno-error=incompatible-pointer-types-discards-qualifiers
endif
# For all of the module (examples/demo, examples/plot): these as warnings.
STRICT_MODULE_CFLAGS := -Wincompatible-pointer-types -Wint-conversion
ifeq ($(PLATFORM_OS),windows)
# V's Windows runtime passes a handler of another pointer type to
# AddVectoredExceptionHandler. Such a mismatch stays a warning there, and
# check_c_warnings.sh fails on every one in this module's functions and headers (gcc
# names the function), so v-imgui's code is held to the same rule.
STRICT_CFLAGS := -Wno-error=incompatible-pointer-types -Werror=int-conversion
# (gcc 14 and later make it an error by default)
STRICT_MODULE_CFLAGS += -Wno-error=incompatible-pointer-types
endif
# C functions that come from this module or the binding tests, for check_c_warnings.sh:
# imgui__* and plot__* (functions and methods of imgui and imgui.plot: V names a
# submodule's functions after its last part), static methods (V hex-encodes their
# names; 696d6775692e is "imgui.", 706c6f742e "plot.") and the functions of
# tests/gen_binding_test.v and tests/gen_plot_binding_test.v.
OWN_C_FUNCS := ^(imgui__|plot__|__v3_internal_symbol_static_(696d6775692e|706c6f742e)|call_every_|read_fields_|read_every_field|v_scalar_types|test_)

ifeq ($(PLATFORM_OS),windows)
$(VMODS)/imgui:
	mkdir -p "$(VMODS)"
	cmd //c mklink //J "$$(cygpath -w "$@")" "$$(cygpath -w "$(CURDIR)")" > /dev/null
else
# (phony: checked by every target that uses it)
.PHONY: $(VMODS)/imgui
$(VMODS)/imgui:
	@mkdir -p "$(VMODS)"
	@[ "$$(readlink "$@")" = ../.. ] || ln -sfn ../.. "$@"
endif

# Regenerate the raw bindings (gen_*.v, c/vimgui_bitfields.h, c/vimgui_narrow.{h,cpp},
# c/vimgui_unconst.h, c/vimgui_layout.cpp, c/vimgui_typecheck.h, tests/gen_*_test.v)
# from build/cimgui/generator/output/*.json, and the ImPlot ones (plot/gen_*.v,
# c/vimplot_*, tests/gen_plot_*_test.v) from build/cimplot/generator/output/*.json.
# Files whose content is unchanged are not rewritten (tests/gen_tool_test.v checks this).
gen: $(CIMGUI)/.fetched $(CIMPLOT)/.fetched
	V_MACOS_V3_NO_FALLBACK=1 $(V) $(VFLAGS) run tools/gen .

# Which public Dear ImGui functions the idiomatic layer wraps, which are raw-only (with a
# reason) and which are missing, which wrappers the tests call, and whether every C++
# parameter with a default is an option with that default: writes COVERAGE.md (only
# when it changed) and fails when coverage/ is invalid, a group is over its thresholds
# or an argument breaks the defaults rule without an entry in
# coverage/defaults_allow.txt. See CONTRIBUTING.md; tests/coverage_test.v checks the
# committed report.
coverage: $(CIMGUI)/.fetched $(CIMPLOT)/.fetched
	V_MACOS_V3_NO_FALLBACK=1 $(V) $(VFLAGS) run tools/coverage .

# The strict binding check: every generated declaration is used with typed arguments
# and compiled by gcc with -Wall -Wextra and pointer/integer mismatches as errors; the
# scalar types (which C converts silently) are compared with c/vimgui_typecheck.h
# (c/vimplot_typecheck.h for ImPlot).
# Then all of the module (-no-skip-unused, through the demo) is compiled the same way,
# and imgui.plot through examples/plot and, for every element type of its generic plot
# items, tests/plot_items_test.v.
# gcc must not warn about anything in this module's code or headers (V's own runtime
# has warnings of its own, so -Werror cannot be used for the rest).
test-strict: all $(VMODS)/imgui
	$(VENV) $(V) $(VFLAGS) -gc none -cstrict -show-c-output -cflags '$(STRICT_CFLAGS)' \
		test tests/gen_binding_test.v > $(BUILD)/strict-binding.log 2>&1 \
		|| { cat $(BUILD)/strict-binding.log; exit 1; }
	@tail -n 1 $(BUILD)/strict-binding.log
	./scripts/check_c_warnings.sh $(BUILD)/strict-binding.log '$(OWN_C_FUNCS)'
	$(VENV) $(V) $(VFLAGS) -gc none -cstrict -show-c-output -cflags '$(STRICT_CFLAGS)' \
		test tests/gen_plot_binding_test.v > $(BUILD)/strict-plot-binding.log 2>&1 \
		|| { cat $(BUILD)/strict-plot-binding.log; exit 1; }
	@tail -n 1 $(BUILD)/strict-plot-binding.log
	./scripts/check_c_warnings.sh $(BUILD)/strict-plot-binding.log '$(OWN_C_FUNCS)'
	$(VENV) $(V) $(VFLAGS) -cstrict -no-skip-unused -show-c-output \
		-cflags '$(STRICT_MODULE_CFLAGS)' -o $(BUILD)/demo-strict examples/demo \
		> $(BUILD)/strict-module.log 2>&1 || { cat $(BUILD)/strict-module.log; exit 1; }
	./scripts/check_c_warnings.sh $(BUILD)/strict-module.log '$(OWN_C_FUNCS)'
	$(VENV) $(V) $(VFLAGS) -cstrict -no-skip-unused -show-c-output \
		-cflags '$(STRICT_MODULE_CFLAGS)' -o $(BUILD)/plot-strict examples/plot \
		> $(BUILD)/strict-plot.log 2>&1 || { cat $(BUILD)/strict-plot.log; exit 1; }
	./scripts/check_c_warnings.sh $(BUILD)/strict-plot.log '$(OWN_C_FUNCS)'
	$(VENV) $(V) $(VFLAGS) -gc none -cstrict -show-c-output -cflags '$(STRICT_CFLAGS)' \
		test tests/plot_items_test.v > $(BUILD)/strict-plot-items.log 2>&1 \
		|| { cat $(BUILD)/strict-plot-items.log; exit 1; }
	./scripts/check_c_warnings.sh $(BUILD)/strict-plot-items.log '$(OWN_C_FUNCS)'

test: test-strict
	$(MAKE) --no-print-directory test-main

# Every test but the strict ones (test-strict runs those).
test-main: all $(VMODS)/imgui
	$(VENV) $(V) $(VFLAGS) test $(filter-out tests/gen_binding_test.v tests/gen_plot_binding_test.v,$(wildcard tests/*_test.v)) \
		tools/coverage/coverage_test.v tools/coverage/defaults_test.v

# The tests that open a window, and those that read files of the cimgui/cimplot
# checkouts (imgui's fonts in misc/fonts, the generators' JSON).
HOST_TESTS := tests/host_test.v tests/drawing_host_test.v tests/dnd_docking_host_test.v
SOURCE_TESTS := tests/core_options_test.v tests/coverage_test.v tests/fonts_test.v \
	tests/gen_tool_test.v tests/headless_test.v tests/testing_test.v

# Every other test: the headless frames, the binding, layout and enum checks. They need
# only the libraries and build/include, so they also run against a prebuilt package.
test-headless: all $(VMODS)/imgui
	$(VENV) $(V) $(VFLAGS) test $(filter-out $(HOST_TESTS) $(SOURCE_TESTS),$(wildcard tests/*_test.v))

examples: all $(VMODS)/imgui
	$(VENV) $(V) $(VFLAGS) -o $(BUILD)/hello examples/hello
	$(VENV) $(V) $(VFLAGS) -o $(BUILD)/demo examples/demo
	$(VENV) $(V) $(VFLAGS) -o $(BUILD)/plot examples/plot

# The generated files are formatted by tools/gen already: they are the ones that start
# with the generator's header ("// Code generated by tools/gen ... DO NOT EDIT."). A file
# that only contains the marker elsewhere (tools/gen/main.v writes it) is checked.
fmt-check:
	$(V) fmt -verify $$($(MAKE) -s --no-print-directory fmt-files)

# The V files fmt-check checks, one per line (tests/repo_test.v checks the selection).
fmt-files:
	@for f in $$(git ls-files '*.v'); do \
		head -n 1 "$$f" | grep -q '^// Code generated by tools/gen ' || echo "$$f"; done

# Everything a source build or scripts/prebuilt.sh install writes into build/ (the
# libraries, include/, licenses/ and the stamp, and what an interrupted install or
# package leaves behind), and the programs and logs of the tests and examples. The
# source checkouts (build/cimgui, build/cimplot, build/glfw, build/freetype, their
# .fetched markers) and build/vmodules stay.
clean:
	rm -rf $(OBJ) $(LIB) $(PLOT_LIB) $(GLFW_LIB) $(FT_LIB) $(INC) $(BUILD)/licenses \
		$(BUILD)/prebuilt.txt $(BUILD)/prebuilt.txt.tmp $(BUILD)/prebuilt-download \
		$(BUILD)/package $(BUILD)/fingerprint.* $(BUILD)/hello $(BUILD)/demo \
		$(BUILD)/plot $(BUILD)/demo-strict $(BUILD)/plot-strict $(BUILD)/strict-*.log

distclean:
	rm -rf $(BUILD)
