module main

import os

#include <unistd.h>
#include <sys/wait.h>

fn C.fork() int
fn C.execv(path &char, argv &&char) int
fn C._exit(code int)
fn C.waitpid(pid int, status &i32, options int) int
fn C.close(fd int) int

// is_wsl reports whether we're under WSL, where no Linux browser or editor is around and the
// Windows side has to open the file.
fn is_wsl() bool {
	if os.getenv('WSL_DISTRO_NAME') != '' || os.getenv('WSL_INTEROP') != '' {
		return true
	}
	rel := os.read_file('/proc/sys/kernel/osrelease') or { return false }
	low := rel.to_lower()
	return low.contains('microsoft') || low.contains('wsl')
}

// system_open opens `path` with whatever the desktop associates with it. Under WSL that is the
// Windows side, through wslview (wslu) or explorer.exe with a wslpath UNC; elsewhere xdg-open, or `open` on macOS.
// Nothing here WAITS on the GUI thread: xdg-open's generic fallback returns only when the
// application it launched exits, which for a text editor is the whole edit. A later failure
// (a nonzero exit) reaches the app's Log from the reaper thread.
fn system_open(app &App, path string) (bool, string) {
	if is_wsl() {
		if exe := os.find_abs_path_of_executable('wslview') {
			// wslview's verdict comes from the reaper thread; a failure there opens `path`
			// through explorer.exe from that thread (explorer_fallback), so a broken wslu is
			// not the end.
			launch_with_fallback(app, [exe, path], path) or { return false, err.msg() }
			return true, 'opened ${path} on the Windows side (wslview)'
		}
		if exe := os.find_abs_path_of_executable('explorer.exe') {
			// wslpath is a short synchronous conversion, not the launch
			win := os.exec(['wslpath', '-w', path])
			if win.exit_code == 0 {
				launch_detached(app, [exe, win.output.trim_space()]) or {
					return false, err.msg()
				}
				return true, 'opened ${path} on the Windows side (explorer.exe)'
			}
		}
		return false, 'no way to open ${path} from WSL — install wslu for wslview, or set an editor in Settings ▸ Preferences…'
	}
	$if macos {
		// macOS has no xdg-open; `open` hands the file to its default application
		launch_detached(app, ['open', path]) or { return false, err.msg() }
		return true, 'opened ${path} (open)'
	}
	launch_detached(app, ['xdg-open', path]) or { return false, err.msg() }
	return true, 'opened ${path} (xdg-open)'
}

// explorer_fallback opens `path` through explorer.exe after a launcher failed with `msg`, and is
// the line the Log gets: the failure, and what came of the fallback.
fn explorer_fallback(app &App, path string, msg string) string {
	if exe := os.find_abs_path_of_executable('explorer.exe') {
		win := os.exec(['wslpath', '-w', path])
		if win.exit_code == 0 {
			launch_detached(app, [exe, win.output.trim_space()]) or {
				return '${msg}; explorer.exe: ${err.msg()}'
			}
			return '${msg}; opened through explorer.exe instead'
		}
	}
	return msg
}

// launch_detached runs `argv` without waiting for it. Its own fork/exec rather than
// os.new_process, for two things vlib's does not do: the executable is resolved FIRST, so a
// command that does not exist is an error here and not an exec failure in a forked child
// (which vlib reports by printing in the child and exiting it — the parent never learns); and
// the child CLOSES every descriptor above stderr before exec — vlib's sockets are not
// close-on-exec, so an editor left open across Stop would otherwise keep a copy of the run's
// sockets, and a CANsub channel, which admits one client, would refuse the next Start until
// the editor exited (codex #307 r3). The child is reaped on its own thread: waitpid is where a
// zombie ends and the exit code becomes known, and a nonzero one reaches the app's Log.
fn launch_detached(app &App, argv []string) ! {
	launch_with_fallback(app, argv, '')!
}

// launch_with_fallback is launch_detached with `fallback`: a path the reaper opens through
// explorer.exe when the command fails ('' for none).
fn launch_with_fallback(app &App, argv []string, fallback string) ! {
	exe := os.find_abs_path_of_executable(argv[0]) or {
		return error('${argv[0]}: not found on PATH — set the command in Settings ▸ Preferences…')
	}
	mut cargs := []&char{cap: argv.len + 1}
	cargs << exe.str
	for a in argv[1..] {
		cargs << a.str
	}
	cargs << &char(unsafe { nil })
	pid := C.fork()
	if pid < 0 {
		return error('fork failed: ${os.posix_get_error_msg(C.errno)}')
	}
	if pid == 0 {
		// The child: only async-signal-safe calls between fork and exec — no allocation, no
		// locks (the GUI's other threads hold them at this instant, and the child has copies).
		// up to the process limit, not a fixed 1024: a descriptor above it would be inherited
		// (codex #307 r15). sysconf is async-signal-safe on glibc and musl.
		mut top := int(C.sysconf(C._SC_OPEN_MAX))
		if top < 1024 {
			top = 1024
		}
		for fd := 3; fd < top; fd++ {
			C.close(fd)
		}
		C.execv(exe.str, unsafe { &&char(cargs.data) })
		C._exit(127)
	}
	spawn reap(app, pid, argv[0], fallback)
}

// reap waits for the launched child and puts a failure in the app's Log — after trying
// `fallback` through explorer.exe, when one is given.
fn reap(app &App, pid int, name string, fallback string) {
	mut status := i32(0)
	if C.waitpid(pid, &status, 0) < 0 {
		return
	}
	// WIFSIGNALED / WEXITSTATUS without the macros: a signal sits in the low 7 bits, a normal
	// exit's code in bits 8..15. A crash is a failure to report too (codex #307 r15).
	sig := status & 0x7f
	code := (status >> 8) & 0xff
	msg := if sig != 0 {
		'${name} was killed by signal ${sig}'
	} else if code != 0 {
		'${name} exited with ${code}'
	} else {
		''
	}
	if msg == '' {
		return
	}
	mut a := unsafe { app }
	a.notify(if fallback != '' { explorer_fallback(app, fallback, msg) } else { msg })
}

// replace_file moves `tmp` over `dst` in one step: rename(2) replaces atomically here.
fn replace_file(tmp string, dst string) ! {
	os.rename(tmp, dst)!
}

// wsl_windows_path is the Windows spelling of a Linux path under WSL (`\\wsl.localhost\...` or
// `C:\...` for /mnt/c), through wslpath; none elsewhere, or when wslpath cannot say.
fn wsl_windows_path(p string) ?string {
	if !is_wsl() {
		return none
	}
	win := os.exec(['wslpath', '-w', p])
	if win.exit_code != 0 {
		return none
	}
	return win.output.trim_space()
}
