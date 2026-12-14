// tracecolor: what the trace's colours mean, as rules over numbers — which bus has which colour,
// how long a changed byte stays highlighted, and how a row we sent is tinted. The panels draw
// them; nothing here draws.
module tracecolor

// rgba packs a colour as vgui.rgba does (ImGui's IM_COL32: alpha in the top byte, then blue,
// green, red).
pub fn rgba(r u8, g u8, b u8, a u8) u32 {
	return (u32(a) << 24) | (u32(b) << 16) | (u32(g) << 8) | u32(r)
}

// bus_hues are the bus colours, in the order buses take them: Okabe and Ito's palette, chosen
// to stay apart for colour-blind readers, less its black, which the dark theme hides. Past them
// they repeat; a row's own `color:` tells two buses of one colour apart.
pub const bus_hues = [rgba(0x56, 0xb4, 0xe9, 255), // sky blue
 rgba(0xe6, 0x9f, 0x00, 255), // orange
 rgba(0x00, 0x9e, 0x73, 255), // bluish green
 rgba(0xd5, 0x5e, 0x00, 255), // vermillion
 rgba(0xcc, 0x79, 0xa7, 255), // reddish purple
 rgba(0xf0, 0xe4, 0x42, 255), // yellow
 rgba(0x00, 0x72, 0xb2, 255)] // blue

// change is the colour of a byte that has just changed.
pub const change = rgba(0xe5, 0xc0, 0x7b, 255)

// fade_ms is how long a change stays highlighted, fading out.
pub const fade_ms = 1000.0

// width is how many bytes of a frame a change is noted for, and how many the trace shows: a frame
// whole (64 at most), and of a longer rejoined message its start.
pub const width = 64

// from_rgb is a colour given as 0xRRGGBB (a row's `color:`), opaque.
pub fn from_rgb(rgb u32) u32 {
	return rgba(u8(rgb >> 16), u8(rgb >> 8), u8(rgb), 255)
}

// to_rgb is colour `col` as 0xRRGGBB.
pub fn to_rgb(col u32) u32 {
	return ((col & 0xFF) << 16) | (col & 0xFF00) | ((col >> 16) & 0xFF)
}

// assign gives each bus of `order` its colour, into `out`: its row's own (`own`, 0 where it states
// none), else the palette's next that no bus's own colour is — all of them, where every one is —
// in the order the buses come. A name met before takes its first place's colour, and its own
// colour is not one.
pub fn assign(order []string, own []u32, mut out []u32) {
	out.clear()
	mut next := 0
	for i, name in order {
		if first := index_of(order[..i], name) {
			out << out[first]
			continue
		}
		if i < own.len && own[i] != 0 {
			out << own[i]
			continue
		}
		out << free_hue(next, order, own)
		next++
	}
}

// free_hue is the `k`th of the palette's colours no bus's own is, counted round and round.
fn free_hue(k int, order []string, own []u32) u32 {
	mut open := 0
	for h in bus_hues {
		if !chosen(h, order, own) {
			open++
		}
	}
	if open == 0 {
		return bus_hues[k % bus_hues.len]
	}
	mut want := k % open
	for h in bus_hues {
		if chosen(h, order, own) {
			continue
		}
		if want == 0 {
			return h
		}
		want--
	}
	return bus_hues[0]
}

// chosen is whether colour `h` is a bus's own: the first row of its name.
fn chosen(h u32, order []string, own []u32) bool {
	for i, name in order {
		if i < own.len && own[i] == h && index_of(order[..i], name) == none {
			return true
		}
	}
	return false
}

fn index_of(names []string, name string) ?int {
	for i, n in names {
		if n == name {
			return i
		}
	}
	return none
}

// fade is how much of the highlight a byte changed `age_ms` ago keeps: all of it at the change,
// none from fade_ms on. A change stamped after now (two clocks rounding apart) is a change now.
pub fn fade(age_ms f64) f32 {
	if age_ms <= 0 {
		return 1
	}
	if age_ms >= fade_ms {
		return 0
	}
	return f32(1.0 - age_ms / fade_ms)
}

// mix is the colour `w` of the way from `a` to `b`, each channel apart (alpha too).
pub fn mix(a u32, b u32, w f32) u32 {
	if w <= 0 {
		return a
	}
	if w >= 1 {
		return b
	}
	mut out := u32(0)
	for sh in [u32(0), 8, 16, 24] {
		ca := f32((a >> sh) & 0xff)
		cb := f32((b >> sh) & 0xff)
		out |= u32(ca + (cb - ca) * w + 0.5) << sh
	}
	return out
}

// now is the instant a highlight fades against: the clock while a live capture runs, else the
// newest row on the row's own clock — so a paused trace, or a recording, holds still.
pub fn now(live bool, imported bool, clock_ms f64, newest_live_ms f64, newest_imported_ms f64) f64 {
	if imported {
		return newest_imported_ms
	}
	return if live { clock_ms } else { newest_live_ms }
}

// Changes is when each of a group's first `width` bytes last changed.
pub struct Changes {
mut:
	at  [width]f64
	set u64 // bit i: at[i] holds a change
}

// note records frame `cur`, stamped `t_ms`, after `prev`: a byte that differs from the frame
// before, or that the frame before did not have, changed at t_ms. A frame with none before it in
// its measurement (`fresh`) has nothing to differ from, and what was noted before is forgotten.
pub fn (mut c Changes) note(prev []u8, cur []u8, t_ms f64, fresh bool) {
	if fresh {
		c.set = 0
		return
	}
	n := if cur.len < width { cur.len } else { width }
	for i in 0 .. n {
		if i >= prev.len || prev[i] != cur[i] {
			c.at[i] = t_ms
			c.set |= u64(1) << u64(i)
		}
	}
}

// weight is byte i's highlight at `now_ms`: none for a byte that has not changed.
pub fn (c &Changes) weight(i int, now_ms f64) f32 {
	if i < 0 || i >= width || c.set & (u64(1) << u64(i)) == 0 {
		return 0
	}
	return fade(now_ms - c.at[i])
}

// Sender is who put a row on the wire, as far as its tint goes.
pub enum Sender {
	bus    // somebody else (RX), or a recording's row
	tester // this process, as tester (TX)
	sim    // this process's simulation (TX-S)
}

// wash is a row's background: ours tinted — the tester's frames more than the simulation's,
// which are most of a rest-bus trace — and the bus's left alone.
pub fn wash(who Sender) ?u32 {
	return match who {
		.tester { rgba(0xc5, 0x86, 0xc0, 36) }
		.sim { rgba(0xc5, 0x86, 0xc0, 18) }
		.bus { none }
	}
}
