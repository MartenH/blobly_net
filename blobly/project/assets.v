module project

import os

// What a project file SAYS about the files it uses (#440): a database, a telemetry manifest, a
// replay recording. resolve_asset reads a reference against the project's directory first; these
// write one, so a project names its files from where it lives rather than from wherever the
// program happened to be started — which is what the GUI wrote until #440, so a project opened
// from another directory loaded an empty database.

// asset_ref is how a project in `dir` names the file at `path`: relative to `dir`, climbing with
// `../` where the two share more than their root, and absolute where they do not (another drive,
// another share, or nothing in common). An unsaved project has no directory (`dir` == ''): its
// references are relative to the working directory where the file lies under it, as they always
// were, and Save As rebases them once the project has a home. Computed over REAL paths where they
// exist, because the kernel walks a `../` physically: through a symlinked directory a lexical
// climb lands somewhere else. A database's `#Cluster` rides on the last component untouched
// (it never holds a `/`). Separators are `/`, so the file is portable.
pub fn asset_ref(dir string, path string) string {
	// a UNC path stays absolute: resolve_asset joins with os.join_path, which collapses the
	// `\\server` prefix, so a relative reference under a share would resolve nowhere
	if is_unc(path) || (dir != '' && is_unc(dir)) {
		return path
	}
	abs := slash(physical(path))
	if dir == '' {
		cwd := slash(physical(os.getwd()))
		return if under(abs, cwd) { abs[cwd.len + 1..] } else { abs }
	}
	base := slash(physical(dir)) // a directory: resolved whole, the kernel walks it
	a := abs.split('/')
	b := base.split('/')
	mut common := 0
	for common < a.len - 1 && common < b.len && same_component(a[common], b[common]) {
		common++
	}
	// the root is one component (`''` on Unix, `C:` on Windows): sharing only that names
	// nothing a climb can reach usefully, so share more or go absolute
	if common <= 1 {
		return abs
	}
	mut parts := []string{len: b.len - common, init: '..'}
	parts << a[common..]
	return parts.join('/')
}

// physical is `p` made absolute with the symlinks of its DIRECTORIES resolved, and its own last
// component kept as named: a file that is itself a link (`current.dbc -> v1.dbc`) stays the link,
// so retargeting it still moves the project, and a `#Cluster` or a file not there yet keeps its
// spelling. Made absolute by concatenation, not os.abs_path, which collapses `..` on paper before
// real_path can walk it: `link/../x` through a symlink names the file beside the link's TARGET.
fn physical(p string) string {
	return unprivate(physical_path(p))
}

// unprivate spells a macOS path the way its user does: `/etc`, `/tmp` and `/var` are links into
// `/private`, so `real_path` turns `/etc/hosts` into `/private/etc/hosts` and every temporary
// directory into `/private/var/...`. Left that way, two paths whose only shared component is the
// system root share `/private` too and get a `../../..` climb between them, and an absolute
// reference comes back in a spelling nobody wrote. Elsewhere the identity.
fn unprivate(p string) string {
	$if macos {
		if p.starts_with('/private/') {
			rest := p['/private'.len..]
			top := '/' + rest.all_after('/').all_before('/')
			if os.is_link(top) && os.real_path(top) == '/private' + top {
				return rest
			}
		}
	}
	return p
}

fn physical_path(p string) string {
	abs := if os.is_abs_path(p) { p } else { os.getwd() + os.path_separator + p }
	if os.is_dir(abs) {
		return os.real_path(abs)
	}
	// the longest EXISTING ancestor resolved, the components below it (the file, and any
	// directories not made yet) appended as named — concatenated, not os.join_path, which
	// rewrites a literal `\\` in a Unix name
	mut head := abs
	mut tail := []string{}
	for {
		parent := os.dir(head)
		tail.prepend(os.file_name(head))
		if parent == head || parent == '' {
			return os.abs_path(abs)
		}
		if os.is_dir(parent) {
			return os.real_path(parent) + os.path_separator + tail.join(os.path_separator)
		}
		head = parent
	}
	return os.abs_path(abs)
}

// slash spells a path with `/`. On Windows only: on Unix a backslash is a character of the name.
fn slash(p string) string {
	$if windows {
		return p.replace('\\', '/').trim_right('/')
	} $else {
		return p.trim_right('/')
	}
}

fn is_unc(p string) bool {
	return p.starts_with('\\\\') || p.starts_with('//')
}

// absolute_anywhere is os.is_abs_path for a reference a project may have been WRITTEN on another
// host: a Windows drive path (`C:/…`, `C:\\…`) or a UNC one is absolute whatever this host's
// grammar says, so a Windows project Save-As'd on Linux does not rewrite one as relative.
fn absolute_anywhere(p string) bool {
	if os.is_abs_path(p) || is_unc(p) {
		return true
	}
	return p.len >= 3 && p[0].is_letter() && p[1] == `:` && p[2] in [`/`, `\\`]
}

// under says whether `p` lies below the directory `dir`, by the same component rule
fn under(p string, dir string) bool {
	$if windows {
		return p.to_lower().starts_with(dir.to_lower() + '/')
	} $else {
		return p.starts_with(dir + '/')
	}
}

fn same_component(a string, b string) bool {
	$if windows {
		return a.to_lower() == b.to_lower()
	} $else {
		return a == b
	}
}

// rebase_ref is `ref`, written for a project in `old_dir`, as a project in `new_dir` names the
// same thing. Read by resolve_asset's own rule — the whole reference first, then a database
// fragment split off, then the working directory — so the file it names now is the file it names
// after. A reference that resolves nowhere today keeps naming the place resolve_asset would look
// first (the old project's directory), so a file that appears later is still found. An absolute
// reference is left alone, except in a project never saved, where it is what asset_ref wrote for a
// file outside the working directory and the first Save As gives it a relative spelling.
pub fn rebase_ref(old_dir string, new_dir string, ref string) string {
	if ref == '' {
		return ref
	}
	if absolute_anywhere(ref) {
		// an unsaved project's NATIVE absolute reference gets a relative spelling; a foreign one
		// (a Windows path read on Unix, a UNC path) is this host's to leave alone
		return if old_dir == '' && os.is_abs_path(ref) && !is_unc(ref) {
			asset_ref(new_dir, ref)
		} else {
			ref
		}
	}
	from_dir := resolve_asset(old_dir, ref)
	if from_dir != ref {
		return asset_ref(new_dir, from_dir)
	}
	if from_cwd := cwd_target(ref) {
		return asset_ref(new_dir, from_cwd)
	}
	return asset_ref(new_dir, if old_dir == '' { ref } else { old_dir + os.path_separator + ref })
}

// AssetRefs is one channel's file references, as rebase_assets found them.
pub struct AssetRefs {
pub:
	databases     []string
	manifest      string
	replay_source string
	ldf           string // a LIN row's
	odx           []string // its `diagnostics:` entries' descriptions
	learned       string
}

// rebase_assets rewrites every file reference in the project for a move from `old_dir` to
// `new_dir` — what Save As must do once references are relative to the project's directory, or
// saving a project elsewhere would point every one of them at nothing — and returns what they
// were, so a Save As that does not write can put back exactly these and nothing else.
pub fn (mut p Project) rebase_assets(old_dir string, new_dir string) []AssetRefs {
	mut was := []AssetRefs{cap: p.channels.len}
	for mut ch in p.channels {
		was << AssetRefs{
			databases:     ch.databases.clone()
			manifest:      ch.manifest
			replay_source: if r := ch.replay { r.source } else { '' }
			ldf:           ch.ldf
			odx:           ch.diagnostics.map(it.odx)
			learned:       ch.learned
		}
		ch.databases = ch.databases.map(rebase_ref(old_dir, new_dir, it))
		ch.diagnostics = ch.diagnostics.map(DiagNodeCfg{
			...it
			odx: rebase_ref(old_dir, new_dir, it.odx)
		})
		ch.ldf = rebase_ref(old_dir, new_dir, ch.ldf)
		ch.manifest = rebase_ref(old_dir, new_dir, ch.manifest)
		ch.learned = rebase_ref(old_dir, new_dir, ch.learned)
		if r := ch.replay {
			ch.replay = Replay{
				...r
				source: rebase_ref(old_dir, new_dir, r.source)
			}
		}
	}
	return was
}

// restore_assets puts back what rebase_assets returned, by channel index — the reference fields
// only, so whatever else changed since (a generator synced in) stays.
pub fn (mut p Project) restore_assets(was []AssetRefs) {
	for i, w in was {
		if i >= p.channels.len {
			break
		}
		p.channels[i].databases = w.databases
		p.channels[i].manifest = w.manifest
		p.channels[i].learned = w.learned
		p.channels[i].ldf = w.ldf
		for k, o in w.odx {
			if k < p.channels[i].diagnostics.len {
				p.channels[i].diagnostics[k] = DiagNodeCfg{
					...p.channels[i].diagnostics[k]
					odx: o
				}
			}
		}
		if r := p.channels[i].replay {
			p.channels[i].replay = Replay{
				...r
				source: w.replay_source
			}
		}
	}
}

// cwd_target is the file the loader opens for a relative reference resolve_asset returned
// unchanged: the reference from the working directory, as written (a literal `\\` in a Unix name
// included), else with a database fragment split off; none where neither exists.
fn cwd_target(ref string) ?string {
	if os.exists(ref) {
		return ref
	}
	from_cwd := resolve_asset(os.getwd(), ref)
	return if from_cwd != ref { from_cwd } else { none }
}

// cwd_only_note says when `ref`, written in a project in `dir`, misses from `dir` and names a
// file only from the working directory — where the loader then opens it, so the same project
// loads an empty database when the program is started anywhere else (#494). None otherwise:
// for a reference that resolves from the project, an absolute one, one that resolves nowhere
// (the loader says that itself), and an unsaved project's (`dir` == ''), whose references are
// relative to the working directory by design. Advisory only: the reference still loads.
pub fn cwd_only_note(dir string, ref string) ?string {
	if dir == '' || ref == '' || absolute_anywhere(ref) || resolve_asset(dir, ref) != ref {
		return none
	}
	target := cwd_target(ref)?
	rel := asset_ref(dir, target)
	// a spelling the project-relative lookup cannot read back (a `\\` in a Unix name, which
	// os.join_path rewrites) is given absolute instead
	cwd := unprivate(os.getwd()) // getcwd answers the physical path; said as its user spells it
	fix := if resolve_asset(dir, rel) != rel || absolute_anywhere(rel) {
		rel
	} else {
		cwd + os.path_separator + target
	}
	how := if absolute_anywhere(fix) { 'write it as' } else { 'write it relative to the project file' }
	return '`${ref}` resolves only from the folder the program was started in (${cwd}); ${how} (`${fix}`)'
}

// references is every file reference in the project, in order: each channel's databases, its
// manifest, its LDF, its profile (`learned:`), its diagnostics' ODX sources and its replay source.
pub fn (p Project) references() []string {
	mut refs := []string{}
	for ch in p.channels {
		refs << ch.databases
		if ch.manifest != '' {
			refs << ch.manifest
		}
		if ch.ldf != '' {
			refs << ch.ldf
		}
		if ch.learned != '' {
			refs << ch.learned
		}
		for d in ch.diagnostics {
			refs << d.odx
		}
		if r := ch.replay {
			if r.source != '' {
				refs << r.source
			}
		}
	}
	return refs
}

// reference_notes is cwd_only_note over every file reference in the project but those in
// `known` (what the caller already said), once per reference however many channels name it,
// each prefixed with the first channel that does.
pub fn (p Project) reference_notes(dir string, known []string) []string {
	mut said := map[string]bool{}
	for k in known {
		said[k] = true
	}
	mut notes := []string{}
	for ch in p.channels {
		refs := Project{
			channels: [ch]
		}.references()
		for ref in refs {
			if ref in said {
				continue
			}
			said[ref] = true
			if n := cwd_only_note(dir, ref) {
				notes << '${ch.name}: ${n}'
			}
		}
	}
	return notes
}
