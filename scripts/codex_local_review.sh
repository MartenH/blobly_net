#!/usr/bin/env bash
# A local codex review of this branch, run BEFORE `@codex review` is requested on the PR.
#
#   scripts/codex_local_review.sh            # gpt-6.1-sol, high effort, against origin/main
#   scripts/codex_local_review.sh --astra    # gpt-6-astra, xhigh (slower; for risky changes)
#   scripts/codex_local_review.sh --model M --effort E --base REF --dry-run
#   scripts/codex_local_review.sh --check-codex   # which codex it would run, and its version
#
# Reviews merge-base(REF, HEAD)..HEAD and refuses a dirty tree, because the review runs tests
# against the working tree and they must be the commits under review. Asks for EVERY defect,
# hands the review the pinned V, allows sockets in its sandbox, prints the findings, and keeps
# one transcript (and its findings) per run in the main checkout's .claude/reviews/.
#
# The codex CLI: $CODEX if set (a path, or a command name; it must run, or the script stops), else
# the first that runs of every `codex` on PATH and the copies the VS Code extension bundles (remote
# and desktop, codex or codex.exe), newest first. "Runs" = executable and answering --version with
# something within $CODEX_PROBE_TIMEOUT s (default 10; no limit where `timeout` is missing): an
# interrupted extension update once left a 0-byte copy, which the old newest-first pick ran — it
# exited 0 with nothing written, and the review failed only as "codex wrote no final message".
#
# One review at a time per user (#568): two `codex exec review` runs at once share the user's codex
# state, and one run once printed the other's summary as its own. A run holds an exclusive flock(2)
# on ~/.codex-local-review.lock (the flock command, else perl's flock) from before the tree is
# checked until it exits, and says "waiting for another local review (pid N) to finish" while it
# waits; CODEX_REVIEW_NO_WAIT=1 refuses instead (exit 5).
# --check-codex and --dry-run take no lock. And the summary is checked against what codex recorded for
# this run — the transcript's workdir and prompt, and the summary's first line in it — and printed
# under a WARNING where they disagree.
#
# Exit: 0 reviewed; 1 setup failed; 2 usage; 3 no codex CLI that runs (with --check-codex, 0 is a
# codex found and 3 none, besides the usage and setup exits; a review's own exit can be codex's,
# which may be any number); 4 the review left the tree dirty or HEAD moved; 5 another local review
# holds the lock and CODEX_REVIEW_NO_WAIT=1; otherwise codex's own failure, with the transcript's
# tail instead of findings.
set -eu

# Before the cd below, everything relative is made the caller's: each relative PATH entry (an
# empty one is the current directory; ~ and ~user are expanded as bash's own lookup would, and a
# ~name with no such user is relative like the rest), so a candidate and whatever it runs through PATH resolve
# as they would at the call site; then $CODEX, a command name through that PATH or a relative path.
abs_path=
IFS=: read -r -d '' -a path_dirs < <(printf '%s:\0' "$PATH") # the whole value, newlines and all
for d in "${path_dirs[@]}"; do
	case "$d" in
	/*) ;;
	'') d=$PWD ;;
	'~'*)
		t=${d%%/*}
		h=$t
		# the name is checked to be a user name first, so expanding it runs nothing else
		[[ $t =~ ^~[A-Za-z0-9._][A-Za-z0-9._-]*$|^~$ ]] && eval "h=$t"
		if [ "$h" != "$t" ]; then d=$h${d#"$t"}; else d=$PWD/$d; fi
		;;
	*) d=$PWD/$d ;;
	esac
	abs_path=${abs_path:+$abs_path:}$d
done
PATH=$abs_path
codex_env=${CODEX:-}
case "$codex_env" in
'' | /* | [A-Za-z]:[/\\]*) ;; # absolute, a Windows drive path included
*/*) codex_env=$PWD/$codex_env ;;
*) codex_env=$(type -P "$codex_env" || printf '%s' "$codex_env") ;; # a file, never a function or alias
esac

self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
cd "$(dirname "$self")/.."

usage() {
	sed -n '2,/^set -eu$/p' "$self" | sed '$d' | sed 's/^# \{0,1\}//'
}

model=gpt-6.1-sol
effort=high
base=origin/main
dry_run=0
check_codex=0
while [ $# -gt 0 ]; do
	case "$1" in
	--model | --effort | --base)
		if [ $# -lt 2 ] || [ "${2#--}" != "$2" ]; then
			echo "codex-local-review: $1 needs a value" >&2
			exit 2
		fi
		case "$1" in
		--model) model=$2 ;;
		--effort) effort=$2 ;;
		--base) base=$2 ;;
		esac
		shift 2
		;;
	--astra) model=gpt-6-astra; effort=xhigh; shift ;;
	--dry-run) dry_run=1; shift ;;
	--check-codex) check_codex=1; shift ;;
	-h | --help) usage; exit 0 ;;
	*) echo "codex-local-review: unknown argument: $1" >&2; usage >&2; exit 2 ;;
	esac
done

# the probe's deadline in seconds: CODEX_PROBE_TIMEOUT when a positive whole number (0 would mean
# no deadline to `timeout`), else 10
probe_s=${CODEX_PROBE_TIMEOUT:-10}
[[ $probe_s =~ ^[0-9]+$ ]] && ((10#$probe_s > 0)) || probe_s=10

# the wall clock now in microseconds: EPOCHREALTIME's digits (bash 5; its separator is the
# locale's), so a candidate that exits 124 at once is not read as the deadline passing when its run
# straddles a second — an older bash's whole SECONDS still can be
now_us() {
	if [ -n "${EPOCHREALTIME:-}" ]; then echo "${EPOCHREALTIME//[!0-9]/}"; else echo "$((SECONDS * 1000000))"; fi
}

# runs <path>: prints its --version (the first non-empty line) when the binary runs; otherwise
# prints why not and fails. Its stdout goes to a file, not a pipe — a child it leaves behind cannot
# hold the capture open — within the probe's deadline (TERM, then KILL 2 s later). No file-size
# limit: `ulimit -f` would bind every file a real codex writes (a cache, a log), not only the capture.
runs() {
	local v f d rc t0
	if [ -z "$1" ] || [ ! -e "$1" ]; then echo "not found"; return 1; fi
	if [ ! -f "$1" ] || [ ! -x "$1" ]; then echo "not an executable file"; return 1; fi
	if [ ! -s "$1" ]; then echo "an empty file"; return 1; fi
	# in a throwaway directory: a candidate being probed must not leave a cache or core file in the
	# worktree whose cleanliness the review then checks
	d=$(mktemp -d) || { echo "no temporary directory to probe it in"; return 1; }
	f=$d/version
	t0=$(now_us)
	if command -v timeout >/dev/null 2>&1; then
		(cd "$d" && exec timeout -k 2 "$probe_s" "$1" --version) </dev/null >"$f" 2>/dev/null
	else
		(cd "$d" && exec "$1" --version) </dev/null >"$f" 2>/dev/null
	fi
	rc=$?
	v=$(grep -m 1 '[^[:space:]]' "$f" || true)
	rm -rf "$d"
	# 124 / 137 are timeout's, but a candidate may exit with them too: the deadline must have passed
	if { [ "$rc" = 124 ] || [ "$rc" = 137 ]; } && [ $((($(now_us) - t0) / 1000000)) -ge "$probe_s" ]; then
		echo "no answer to --version within $probe_s s (CODEX_PROBE_TIMEOUT raises it)"
	elif [ "$rc" != 0 ]; then
		echo "--version exited $rc"
	elif [ -z "$v" ]; then
		echo "--version printed nothing"
	else
		printf '%s\n' "$v"
		return 0
	fi
	return 1
}

codex=
codex_version=
if [ -n "$codex_env" ]; then
	if ! codex_version=$(runs "$codex_env"); then
		echo "codex-local-review: \$CODEX=$CODEX does not run: $codex_version" >&2
		exit 3
	fi
	codex=$codex_env
else
	while IFS= read -r candidate; do
		if codex_version=$(runs "$candidate"); then
			codex=$candidate
			break
		fi
		echo "codex-local-review: skipping $candidate: $codex_version" >&2
	done < <(
		type -ap codex 2>/dev/null || true
		# newest first by the extension's own version, whichever tree (remote or desktop) holds it:
		# sorting the whole path would put every desktop copy ahead of every server one
		find "$HOME"/.vscode-server/extensions "$HOME"/.vscode/extensions \( -path '*/openai.chatgpt-*/bin/*/codex' \
			-o -path '*/openai.chatgpt-*/bin/*/codex.exe' \) -type f 2>/dev/null |
			sed 's|.*/openai\.chatgpt-\([^/]*\)/.*|\1\t&|' | sort -t "$(printf '\t')" -k1,1rV | cut -f2- || true
	)
	if [ -z "$codex" ]; then
		echo "codex-local-review: no codex CLI that runs (reload the Codex extension, or set CODEX=/path/to/codex)" >&2
		exit 3
	fi
fi
if [ "$check_codex" = 1 ]; then
	printf '%s\n%s\n' "$codex" "$codex_version"
	exit 0
fi

# The per-user review lock: flock(2) on fd 9 over ~/.codex-local-review.lock, through the flock
# command or, where that is missing, perl's flock — one kernel lock either way, so two runs whose
# PATHs differ exclude each other, and the kernel lets go of it however the run ends. codex inherits
# fd 9, so a codex that outlives a killed run keeps the lock until it ends too; the fetch does not,
# since an ssh master it leaves running would hold the lock for good. Taken before the tree is
# checked and HEAD read, so a run that waited reviews the branch as it is once its turn comes.
lock_file=$HOME/.codex-local-review.lock
lock_fd() { # lock_fd nb|wait: 0 locked, 1 held by another run, other: no lock could be asked for
	if command -v flock >/dev/null 2>&1; then
		if [ "$1" = nb ]; then flock -n 9 || return 1; else flock 9 || return 2; fi
	elif command -v perl >/dev/null 2>&1; then
		# the lock belongs to the open file this shell's fd 9 shares, so it outlives perl
		perl -e 'use Fcntl qw(:flock); open(my $f, ">&=", 9) or exit 2;
			flock($f, LOCK_EX | ($ARGV[0] eq "nb" ? LOCK_NB : 0)) or exit($ARGV[0] eq "nb" ? 1 : 2)' "$1"
	else
		return 3
	fi
}
take_lock() {
	local holder rc=0
	exec 9>>"$lock_file"
	lock_fd nb || rc=$?
	if [ "$rc" = 1 ]; then
		holder=$(tr -cd 0-9 2>/dev/null <"$lock_file" || true)
		holder="pid ${holder:-unknown}"
		# the run that took it has gone: what holds it is a process the run started (its codex)
		if [ "$holder" != "pid unknown" ] && ! kill -0 "${holder#pid }" 2>/dev/null; then
			holder="$holder, ended; a process it started holds $lock_file"
		fi
		if [ "${CODEX_REVIEW_NO_WAIT:-}" = 1 ]; then
			echo "codex-local-review: another local review ($holder) is running; CODEX_REVIEW_NO_WAIT=1 refuses to wait" >&2
			exit 5
		fi
		echo "codex-local-review: waiting for another local review ($holder) to finish" >&2
		rc=0
		lock_fd wait || rc=$?
	fi
	if [ "$rc" = 3 ]; then
		echo "codex-local-review: WARNING: no flock or perl to take the per-user lock with; reviewing without it" >&2
		return
	elif [ "$rc" != 0 ]; then
		echo "codex-local-review: WARNING: the per-user lock on $lock_file could not be taken; reviewing without it" >&2
		return
	fi
	printf '%s\n' "$$" >"$lock_file" # the locked file itself, so a waiter can name the holder
}
release_lock() { exec 9>&-; }
if [ "$dry_run" = 0 ]; then
	trap release_lock EXIT
	take_lock
fi

if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
	echo "codex-local-review: the working tree is not clean; commit or remove these first:" >&2
	git status --porcelain --untracked-files=normal >&2
	exit 1
fi
# without the lock descriptor: an ssh master the fetch leaves running must not hold the lock
if [ "$base" = origin/main ] && ! git fetch -q origin 9>&-; then
	echo "codex-local-review: could not fetch origin; refusing to review against a stale origin/main" >&2
	exit 1
fi
head=$(git rev-parse HEAD)
merge_base=$(git merge-base "$base" "$head")

# The V the pins name, by the repo's one answer to that question (scripts/v_toolchain.sh).
. scripts/v_toolchain.sh
v_pin=$(tr -d '[:space:]' < .v-version)
vc_pin=$(tr -d '[:space:]' < .vc-version)
v_bin=
for vdir in "${V_DIR:-}" "$HOME/v" "$HOME/vpin"; do
	if [ -n "$vdir" ] && [ -z "$(v_toolchain_build_reason "$vdir" "$v_pin" "$vc_pin")" ]; then
		v_bin=$vdir/v
		break
	fi
done
probe_note="Put any probe or scratch files under /tmp, never in the repository."
if [ -n "$v_bin" ]; then
	v_note="The V toolchain is \`$v_bin\` (built at the pins in .v-version and .vc-version). Run it with \`V_MACOS_V3_NO_FALLBACK=1\`, e.g. \`V_MACOS_V3_NO_FALLBACK=1 $v_bin -enable-globals test blobly/<module>/\`. Do not look for other V installations. Network sockets are allowed, so the UDP/TCP tests can run. $probe_note"
else
	v_note="No V built at the pinned commits was found on this machine; review statically and say that tests were not run. $probe_note"
	echo "codex-local-review: warning: no pinned V in \$V_DIR, ~/v or ~/vpin; the review will not run tests" >&2
fi

prompt="Review the changes on this branch: \`git diff $merge_base $head\`.

Report EVERY defect you find, not only the most important ones. Include minor ones and edge cases: wire-level and protocol behaviour, inputs at or past their limits, timing and deadlines, error paths, data that is accepted and then lost or silently altered, and inconsistencies between what an API accepts and what it can actually do. Do not filter for importance or for how likely the case is; the author triages. Exclude pure style with no behavioural consequence, and values no caller could plausibly pass (an integer near its type's overflow) unless they arrive from outside (a file, the wire, a project).

For each finding give a priority (P1/P2/P3), the file and line range, and a concrete scenario: the input or state, and the wrong result.

$v_note"

reviews=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)/.claude/reviews
branch=$(git symbolic-ref --quiet --short HEAD || echo detached)
name="local-$branch-${head:0:9}-$model-$effort-$(date +%Y%m%d-%H%M%S)-$$"
out=$reviews/${name//[^A-Za-z0-9._-]/-}.txt
findings=${out%.txt}.findings.md
cmd=("$codex" exec review - --output-last-message "$findings"
	-c "model=$model" -c "review_model=$model" -c "model_reasoning_effort=$effort"
	-c 'sandbox_mode="workspace-write"'
	-c sandbox_workspace_write.network_access=true
	-c "sandbox_workspace_write.writable_roots=[\"$HOME/.vmodules/.cache\"]")

if [ "$dry_run" = 1 ]; then
	printf '%q ' "${cmd[@]}"
	printf '\n\n%s\n' "$prompt"
	exit 0
fi

mkdir -p "$reviews" "$HOME/.vmodules/.cache" # a writable root that does not exist stops the sandbox
# Whatever the review's outcome, a working tree it changed must not pass unnoticed: a moved HEAD or
# a dirty tree is exit 4 even when the review itself also failed.
dirty_check() {
	rc=$?
	if [ "$(git rev-parse HEAD)" != "$head" ]; then
		echo "codex-local-review: HEAD moved during the review; these findings are for ${head:0:9}, not the branch as it is now" >&2
		rc=4
	fi
	if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
		echo "codex-local-review: the review left the working tree dirty; inspect before committing:" >&2
		git status --porcelain --untracked-files=normal >&2
		rc=4
	fi
	release_lock
	exit "$rc"
}
trap dirty_check EXIT
echo "codex-local-review: $model ($effort) on ${head:0:9} against $base, $codex_version; transcript: $out" >&2
start=$(date +%s)
status=0
printf '%s\n' "$prompt" | "${cmd[@]}" > "$out" 2>&1 || status=$?
echo "codex-local-review: finished in $(( $(date +%s) - start )) s, exit $status" >&2

if [ "$status" != 0 ]; then
	echo "codex-local-review: the review did NOT complete; these are not findings. Transcript tail:" >&2
	tail -20 "$out" >&2
	exit "$status"
fi
if [ ! -s "$findings" ]; then
	echo "codex-local-review: codex wrote no final message; see the transcript" >&2
	exit 1
fi
cat "$findings"
echo
# The summary is the one codex recorded for THIS run (#568), by what codex itself writes: the
# transcript names this checkout as its workdir and echoes this run's prompt, and the summary's
# first line is in it (codex prints its final message there too). Nothing asks the model to say so:
# a review's final message has a fixed shape codex renders itself.
mismatch=
grep -qxF -e "workdir: $PWD" -e "workdir: $(pwd -P)" "$out" || mismatch="$mismatch; the transcript is not of this checkout"
grep -qF "\`git diff $merge_base $head\`" "$out" || mismatch="$mismatch; the transcript does not hold this run's prompt"
first=$(grep -m 1 '[^[:space:]]' "$findings" || true)
grep -qxF -- "$first" "$out" || mismatch="$mismatch; the summary is not the transcript's"
if [ -n "$mismatch" ]; then
	{
		echo "codex-local-review: WARNING: this summary may be another review's, not ${head:0:9}'s: ${mismatch#; }."
		echo "codex-local-review: WARNING: check the transcript: $out"
	} >&2
fi
