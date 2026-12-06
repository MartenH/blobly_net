#!/bin/sh
# check_c_warnings.sh LOG FUNC_REGEX
#
# LOG is the C compiler output of a V build made with -show-c-output (gcc). Fails
# when gcc reported a warning in a header of this module (c/vimgui*, c/vimplot*,
# cimgui, cimplot) or inside a C function whose name matches the awk regex FUNC_REGEX (the
# module's own functions and those of the test). Warnings in V's own runtime are
# ignored: they are not ours to fix, and V does not let us turn them off one by one.
set -eu
log=$1
own=$2
awk -v own="$own" '
	/: In function / { fn = $0; sub(/^.*: In function /, "", fn); sub(/:[ \t]*$/, "", fn); gsub(/[‘’'\'']/, "", fn); next }
	/: At top level:/ { fn = ""; next }
	/: (warning|error): / {
		file = $0; sub(/:.*$/, "", file)
		if (file ~ /(vimgui|cimgui|vimplot|cimplot)[^\/]*\.h$/ || (fn != "" && fn ~ own)) {
			print "in " (fn == "" ? "(top level)" : fn) ": " $0
			bad++
		}
		total++
	}
	END {
		printf "check_c_warnings: %d C compiler warnings, %d in v-imgui code\n", total, bad
		exit bad > 0
	}
' "$log"
