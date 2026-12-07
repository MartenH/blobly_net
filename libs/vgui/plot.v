module vgui

import imgui
import imgui.plot

// --- ImPlot line plot (live signal graphs) ---
// Sparklines, line plots, snapping and swimlanes over v-imgui's raw cimplot layer.

// PlotState holds what the plot calls keep between frames.
struct PlotState {
mut:
	ticks []f64 // vgui_swimlane's `static ImVector<double> ticks`
}

const plot_st = &PlotState{}

// plot_spec is `ImPlotSpec()`, the default a plot call takes when it is given no spec: its
// member initialisers (implot.h), built on the stack.
fn plot_spec() C.ImPlotSpec_c {
	return C.ImPlotSpec_c{
		LineColor:        plot.auto_col.c()
		LineColors:       unsafe { nil }
		LineWeight:       1.0
		FillColor:        plot.auto_col.c()
		FillColors:       unsafe { nil }
		FillAlpha:        1.0
		Marker:           .none
		MarkerSize:       4
		MarkerSizes:      unsafe { nil }
		MarkerLineColor:  plot.auto_col.c()
		MarkerLineColors: unsafe { nil }
		MarkerFillColor:  plot.auto_col.c()
		MarkerFillColors: unsafe { nil }
		Size:             4
		Offset:           0
		Stride:           -1 // IMPLOT_AUTO
		Flags:            unsafe { plot.ItemFlags(0) }
	}
}

// vgui_sparkline: a tiny frameless plot of `n` samples in [0, y_max] — no axes, no legend,
// no mouse, no title — sized `w` x `h` pixels. For a bus-load strip on a Buses row.
fn vgui_sparkline(id &char, ys &f32, n int, y_max f32, w f32, h f32) {
	pf := plot.Flags.no_title | .no_legend | .no_menus | .no_mouse_text | .no_inputs | .no_frame
	af := plot.AxisFlags.no_label | .no_grid_lines | .no_tick_marks | .no_tick_labels // ImPlotAxisFlags_NoDecorations
	C.ImPlot_PushStyleVar_Vec2(.plot_padding, imgui.vec2(0, 0).c())
	if C.ImPlot_BeginPlot(id, imgui.vec2(w, h).c(), pf) {
		C.ImPlot_SetupAxes(unsafe { nil }, unsafe { nil }, af, af)
		C.ImPlot_SetupAxesLimits(0, if n > 1 { f64(n - 1) } else { 1 }, 0, f64(y_max),
			.always)
		C.ImPlot_PlotShaded_FloatPtrInt(c'##fill', ys, i32(n), 0.0, 1, 0, plot_spec())
		C.ImPlot_PlotLine_FloatPtrInt(c'##line', ys, i32(n), 1, 0, plot_spec())
		C.ImPlot_EndPlot()
	}
	C.ImPlot_PopStyleVar(1)
}

// vgui_cells: `n` equal cells across `w` x `h` pixels, cell k filled with cols[k] (a packed
// IM_COL32; 0 leaves the strip's faint background). A state timeline, nothing to click.
fn vgui_cells(cols &u32, n i32, w f32, h f32) {
	dl := C.igGetWindowDrawList()
	p := C.igGetCursorScreenPos()
	C.ImDrawList_AddRectFilled(dl, p, imgui.vec2(p.x + w, p.y + h).c(), C.igGetColorU32_Col(.frame_bg,
		1.0), 0, unsafe { imgui.DrawFlags(0) })
	if n > 0 {
		cw := w / f32(n)
		mut k := i32(0)
		for k < n {
			mut j := k
			for j + 1 < n && unsafe { cols[j + 1] == cols[k] } { // one rectangle per run
				j++
			}
			if unsafe { cols[k] } != 0 {
				C.ImDrawList_AddRectFilled(dl, imgui.vec2(p.x + f32(k) * cw, p.y).c(), imgui.vec2(p.x +
					f32(j + 1) * cw, p.y + h).c(), unsafe { cols[k] }, 0, unsafe { imgui.DrawFlags(0) })
			}
			k = j + 1
		}
	}
	C.igDummy(imgui.vec2(w, h).c())
}

fn vgui_plot_begin(title &char, height f32) int {
	if C.ImPlot_BeginPlot(title, imgui.vec2(-1, height).c(), unsafe { plot.Flags(0) }) {
		C.ImPlot_SetupAxes(c't (s)', unsafe { nil }, plot.AxisFlags.auto_fit, plot.AxisFlags.auto_fit)
		return 1
	}
	return 0
}

// plot with a FIXED x (time) window [x_min,x_max] — a scrolling strip chart you watch, rather
// than the whole-history autofit. y still autofits. x_max<=x_min falls back to x-autofit (full).
fn vgui_plot_begin_x(title &char, height f32, x_min f64, x_max f64) int {
	if C.ImPlot_BeginPlot(title, imgui.vec2(-1, height).c(), unsafe { plot.Flags(0) }) {
		xflags := if x_max > x_min { unsafe { plot.AxisFlags(0) } } else { plot.AxisFlags.auto_fit }
		C.ImPlot_SetupAxes(c't (s)', unsafe { nil }, xflags, plot.AxisFlags.auto_fit)
		if x_max > x_min {
			C.ImPlot_SetupAxisLimits(.x1, x_min, x_max, .always)
		}
		return 1
	}
	return 0
}

fn vgui_plot_line(name &char, xs &f32, ys &f32, n int) {
	C.ImPlot_PlotLine_FloatPtrFloatPtr(name, xs, ys, i32(n), plot_spec())
}

// plot with a fixed x-window AND up to 3 real y-axes (each auto-fitting to its own series, so
// signals of different scale keep real values in ONE view). Crosshairs are on. Bind a series
// to an axis with vgui_plot_line_axis; query the cursor with vgui_plot_is_hovered/_mouse_x.
fn vgui_plot_begin2(title &char, height f32, x_min f64, x_max f64, n_yaxes int) int {
	if C.ImPlot_BeginPlot(title, imgui.vec2(-1, height).c(), plot.Flags.crosshairs) {
		xf := if x_max > x_min { unsafe { plot.AxisFlags(0) } } else { plot.AxisFlags.auto_fit }
		C.ImPlot_SetupAxis(.x1, c't (s)', xf)
		// Y flags are AutoFit and NEVER change from frame to frame — on purpose: SetupAxis only
		// overrides an axis's flags when the passed flags CHANGE (implot tracks PreviousFlags),
		// so the user's right-click menu state (untick Auto-Fit, Min/Max, end locks) persists
		// and the menu is the one owner of manual-axis state. Do not make these flags dynamic.
		// Colour each y-axis's tick labels to match the signal plotted on it. Series auto-take
		// colormap colours in plot order (item i -> colormap[i]) and signal i is bound to axis i,
		// so axis i uses colormap[i]. Push ImPlotCol_AxisText AROUND SetupAxis to style per-axis.
		C.ImPlot_PushStyleColor_Vec4(.axis_text, C.ImPlot_GetColormapColor(0, plot.colormap_auto))
		C.ImPlot_SetupAxis(.y1, unsafe { nil }, plot.AxisFlags.auto_fit)
		C.ImPlot_PopStyleColor(1)
		if n_yaxes >= 2 {
			C.ImPlot_PushStyleColor_Vec4(.axis_text, C.ImPlot_GetColormapColor(1, plot.colormap_auto))
			C.ImPlot_SetupAxis(.y2, unsafe { nil }, plot.AxisFlags.auto_fit | .opposite)
			C.ImPlot_PopStyleColor(1)
		}
		if n_yaxes >= 3 {
			C.ImPlot_PushStyleColor_Vec4(.axis_text, C.ImPlot_GetColormapColor(2, plot.colormap_auto))
			C.ImPlot_SetupAxis(.y3, unsafe { nil }, plot.AxisFlags.auto_fit | .opposite)
			C.ImPlot_PopStyleColor(1)
		}
		if x_max > x_min {
			C.ImPlot_SetupAxisLimits(.x1, x_min, x_max, .always)
		}
		return 1
	}
	return 0
}

fn vgui_plot_line_axis(name &char, xs &f32, ys &f32, n int, axis int) {
	a := if axis < 0 {
		0
	} else {
		if axis > 2 { 2 } else { axis }
	}
	C.ImPlot_SetAxis(unsafe { plot.Axis(i32(plot.Axis.y1) + i32(a)) })
	C.ImPlot_PlotLine_FloatPtrFloatPtr(name, xs, ys, i32(n), plot_spec())
}

fn vgui_plot_is_hovered() int {
	return if C.ImPlot_IsPlotHovered() { 1 } else { 0 }
}

fn vgui_plot_mouse_x() f64 {
	return C.ImPlot_GetPlotMousePos(plot.axis_auto, plot.axis_auto).x
}

// plot with a fixed x-window and FIXED y ranges [0, y_max] per axis (1 or 2), for a caller that
// knows its data's range: no auto-fit, so nothing lags or sticks to an old extent. Axis tick
// labels take the colour of the series plotted first on them, as in vgui_plot_begin2.
fn vgui_plot_begin_lim(title &char, height f32, x_min f64, x_max f64, n_yaxes int, y1_max f64, y2_max f64) int {
	if !C.ImPlot_BeginPlot(title, imgui.vec2(-1, height).c(), unsafe { plot.Flags(0) }) {
		return 0
	}
	C.ImPlot_SetupAxis(.x1, c't (s)', unsafe { plot.AxisFlags(0) })
	C.ImPlot_SetupAxisLimits(.x1, x_min, x_max, .always)
	C.ImPlot_PushStyleColor_Vec4(.axis_text, C.ImPlot_GetColormapColor(0, plot.colormap_auto))
	C.ImPlot_SetupAxis(.y1, unsafe { nil }, unsafe { plot.AxisFlags(0) })
	C.ImPlot_PopStyleColor(1)
	C.ImPlot_SetupAxisLimits(.y1, 0, y1_max, .always)
	if n_yaxes >= 2 {
		C.ImPlot_PushStyleColor_Vec4(.axis_text, C.ImPlot_GetColormapColor(1, plot.colormap_auto))
		C.ImPlot_SetupAxis(.y2, unsafe { nil }, plot.AxisFlags.opposite)
		C.ImPlot_PopStyleColor(1)
		C.ImPlot_SetupAxisLimits(.y2, 0, y2_max, .always)
	}
	return 1
}

// vertical lines across the whole plot at each x: events on a time axis
fn vgui_plot_vlines(name &char, xs &f32, n int) {
	C.ImPlot_PlotInfLines_FloatPtr(name, xs, i32(n), plot_spec())
}

fn vgui_plot_end() {
	C.ImPlot_EndPlot()
}

// snap_to_edge magnetically pulls a marker time `t` to the nearest bar edge (start or end) when
// it's within `px` screen pixels — so measurements land on exact interval boundaries. Returns `t`
// unchanged when nothing is close (free positioning away from edges). Must run inside a plot.
fn plot_snap_to_edge(t f64, bars &Bar, n_bars int, px f64) f64 {
	mut best := t
	mut best_px := px
	tx := C.ImPlot_PlotToPixels_double(t, 0.0, plot.axis_auto, plot.axis_auto).x
	for k := 0; k < n_bars; k++ {
		bar := unsafe { &bars[k] }
		edges := [f64(bar.t0), f64(bar.t0 + bar.dur)]!
		for e := 0; e < 2; e++ {
			dpx := plot_fabs(C.ImPlot_PlotToPixels_double(edges[e], 0.0, plot.axis_auto,
				plot.axis_auto).x - tx)
			if dpx < best_px {
				best_px = dpx
				best = edges[e]
			}
		}
	}
	return best
}

// plot_fabs is C's fabs over a float difference, promoted to double as C promotes it.
fn plot_fabs(x f32) f64 {
	v := f64(x)
	return if v < 0 { -v } else { v }
}

// vgui_swimlane draws a handler/task gantt as an ImPlot plot: X = time (µs), Y = lanes.
// ImPlot gives native pan (drag), zoom (scroll/box), and a time axis for free — replacing
// the hand-rolled zoom buttons + scrollbar. Bars are drawn into the plot's draw list in
// pixel space via PlotToPixels, so they track pan/zoom exactly. `refit` puts the time axis back
// over the whole span (a new dump); otherwise it keeps what the operator panned and zoomed to.
// Returns 1 when the plot was drawn (and a refit applied), 0 when ImGui clipped it away.
fn vgui_swimlane(plot_id &char, n_lanes int, lane_labels &&char, bars_p voidptr, n_bars int, links_p voidptr, n_links int, full_span_us f32, cursor_a &f64, cursor_b &f64, refit i32) i32 {
	mut s := unsafe { plot_st }
	bars := unsafe { &Bar(bars_p) }
	links := unsafe { &Link(links_p) }
	mut ca := unsafe { cursor_a }
	mut cb := unsafe { cursor_b }
	// Crosshairs: ImPlot draws the follow-the-mouse crosshair; we add a time tag + hover tooltip
	// and two draggable A/B measurement lines below (all in data space, so pan/zoom-correct).
	pf := plot.Flags.no_legend | .no_mouse_text | .crosshairs
	// Every lane one height whatever the count: the plot's padding and the time axis' tick labels
	// and title come on top, measured from the style and font (a fixed allowance was less than they
	// take, and squeezed a plot of few lanes).
	ps := C.ImPlot_GetStyle()
	lane_h := C.igGetTextLineHeight() * f32(1.6) // a label and a margin; the bars take 76% of it
	deco := f32(2.0) * (ps.PlotPadding.y + C.igGetTextLineHeight() + ps.LabelPadding.y) + f32(2.0)
	if C.ImPlot_BeginPlot(plot_id, imgui.vec2(-1, f32(n_lanes) * lane_h + deco).c(), pf) {
		// X axis in milliseconds (values are µs, scaled by 1e-3 for tick labels via format)
		C.ImPlot_SetupAxes(c'time (us)', unsafe { nil }, unsafe { plot.AxisFlags(0) },
			// lane 0 at top; Lock so pan/zoom act on TIME (x) only, never the lanes (y)
			plot.AxisFlags.no_grid_lines | .invert | .lock_min | .lock_max)
		// the lanes every frame and the time axis at each refit: set Once, both would stay the
		// first dump's, and a dump with fewer lanes is squeezed into the top of its plot
		C.ImPlot_SetupAxisLimits(.x1, 0, f64(full_span_us), if refit != 0 {
			plot.Cond.always
		} else {
			plot.Cond.once
		})
		C.ImPlot_SetupAxisLimits(.y1, f64(n_lanes), 0, .always) // locked: always the lanes drawn
		C.ImPlot_SetupAxisFormat_Str(.x1, c'%.0f')
		// lane tick labels
		// ImPlot copies ticks and labels as they are set up
		for s.ticks.len < n_lanes {
			s.ticks << 0
		}
		s.ticks.trim(n_lanes)
		for i := 0; i < n_lanes; i++ {
			s.ticks[i] = f64(i) + 0.5
		}
		C.ImPlot_SetupAxisTicks_doublePtr(.y1, &f64(s.ticks.data), i32(n_lanes), voidptr(lane_labels),
			false)

		dl := C.ImPlot_GetPlotDrawList()
		// faint lane bands
		for i := 0; i < n_lanes; i++ {
			if i % 2 != 0 {
				a := C.ImPlot_PlotToPixels_double(0.0, f64(i), plot.axis_auto, plot.axis_auto)
				b := C.ImPlot_PlotToPixels_double(f64(full_span_us), f64(i + 1), plot.axis_auto,
					plot.axis_auto)
				C.ImDrawList_AddRectFilled(dl, a, b, rgba(255, 255, 255, 10), 0, unsafe { imgui.DrawFlags(0) })
			}
		}
		C.ImPlot_PushPlotClipRect(0)
		for k := 0; k < n_bars; k++ {
			bar := unsafe { &bars[k] }
			// style 1 = READY (preempted, waiting for the CPU): thin + dim, so the wait is
			// visible without reading as execution. style 0 = running.
			ytop := if bar.style == 1 { f32(0.40) } else { f32(0.12) }
			ybot := if bar.style == 1 { f32(0.60) } else { f32(0.88) }
			p0 := C.ImPlot_PlotToPixels_double(f64(bar.t0), f64(bar.lane) + f64(ytop), plot.axis_auto,
				plot.axis_auto)
			mut p1 := C.ImPlot_PlotToPixels_double(f64(bar.t0 + bar.dur), f64(bar.lane) + f64(ybot),
				plot.axis_auto, plot.axis_auto)
			if p1.x < p0.x + 1 {
				p1.x = p0.x + 1
			} // 1px floor
			col := if bar.style == 1 { (bar.color & 0x00FFFFFF) | 0x50000000 } else { bar.color }
			C.ImDrawList_AddRectFilled(dl, p0, p1, col, 1.5, unsafe { imgui.DrawFlags(0) })
			if bar.warn != 0 {
				C.ImDrawList_AddRect(dl, p0, p1, rgba(233, 60, 60, 255), 1.5, 1.5, unsafe { imgui.DrawFlags(0) }) // rounding, thickness
			}
			if bar.preempted != 0 && (p1.x - p0.x) >= 3 {
				// Preemption is an EVENT at the slice's END, not a state of the slice: the thread
				// ran solidly and was then cut. Hatching the whole body read as "spent the slice
				// being preempted" (while its FB drew solid above). Mark the CUT instead: a short
				// torn-edge hatch on the trailing sliver + a bright edge line where it happened.
				mut tail := p1.x - p0.x
				if tail > 10.0 {
					tail = 10.0
				}
				for hx := p1.x - tail + 3; hx < p1.x; hx += 4 {
					C.ImDrawList_AddLine(dl, imgui.vec2(hx, p0.y).c(), imgui.vec2(hx - (p1.y - p0.y) * f32(0.6),
						p1.y).c(), rgba(255, 255, 255, 170), 1.0)
				}
				C.ImDrawList_AddLine(dl, imgui.vec2(p1.x, p0.y).c(), imgui.vec2(p1.x, p1.y).c(),
					rgba(255, 255, 255, 220), 1.5)
			}
		}
		// preemption cut-links: a thin vertical connector at the cut instant, from the victim's
		// lane to the preemptor's — preemption is a RELATION (who took the CPU from whom), and a
		// mark on the victim alone reads as if the victim did something. Dot = the preemptor.
		for k := 0; k < n_links; k++ {
			ln := unsafe { &links[k] }
			a := C.ImPlot_PlotToPixels_double(f64(ln.x), f64(ln.lane_from) + 0.5, plot.axis_auto,
				plot.axis_auto)
			b := C.ImPlot_PlotToPixels_double(f64(ln.x), f64(ln.lane_to) + 0.5, plot.axis_auto,
				plot.axis_auto)
			C.ImDrawList_AddLine(dl, a, b, rgba(255, 200, 90, 140), 1.0)
			C.ImDrawList_AddCircleFilled(dl, b, 2.5, rgba(255, 200, 90, 220), 0)
		}
		C.ImPlot_PopPlotClipRect()

		// --- measurement layer: crosshair time tag, hover tooltip, A/B markers + delta ---
		hovered := C.ImPlot_IsPlotHovered()
		mp := C.ImPlot_GetPlotMousePos(plot.axis_auto, plot.axis_auto)
		lim := C.ImPlot_GetPlotLimits(plot.axis_auto, plot.axis_auto)

		// a/b keys drop the respective marker at the crosshair; both are draggable afterwards.
		if hovered {
			if C.igIsKeyPressed_Bool(.a, false) {
				unsafe {
					*ca = mp.x
				}
			}
			if C.igIsKeyPressed_Bool(.b, false) {
				unsafe {
					*cb = mp.x
				}
			}
		}
		col_a := imgui.vec4(0.35, 0.85, 0.45, 1.0).c() // green
		col_b := imgui.vec4(0.35, 0.72, 0.98, 1.0).c() // cyan
		C.ImPlot_DragLineX(1001, ca, col_a, 1.5, unsafe { plot.DragToolFlags(0) }, unsafe { nil },
			unsafe { nil }, unsafe { nil })
		C.ImPlot_DragLineX(1002, cb, col_b, 1.5, unsafe { plot.DragToolFlags(0) }, unsafe { nil },
			unsafe { nil }, unsafe { nil })

		// magnetic snap to bar edges (exact interval/period boundaries); hold Alt to place freely.
		if !C.igGetIO_Nil().KeyAlt {
			unsafe {
				*ca = plot_snap_to_edge(*ca, bars, n_bars, 8.0)
				*cb = plot_snap_to_edge(*cb, bars, n_bars, 8.0)
			}
		}

		// shade the measured span and tag A, B, and the delta
		lo := if *ca < *cb { *ca } else { *cb }
		hi := if *ca < *cb { *cb } else { *ca }
		s0 := C.ImPlot_PlotToPixels_double(lo, lim.Y.Min, plot.axis_auto, plot.axis_auto)
		s1 := C.ImPlot_PlotToPixels_double(hi, lim.Y.Max, plot.axis_auto, plot.axis_auto)
		C.ImDrawList_AddRectFilled(dl, s0, s1, rgba(120, 160, 220, 26), 0, unsafe { imgui.DrawFlags(0) })
		C.ImPlot_TagX_Str(*ca, col_a, c'A')
		C.ImPlot_TagX_Str(*cb, col_b, c'B')
		d := hi - lo
		C.ImPlot_Annotation_Str((lo + hi) * 0.5, lim.Y.Min, imgui.vec4(1, 1, 1, 1).c(), imgui.vec2(0,
			2).c(), true, c'%.0f us (%.3f ms)', d, d / 1000.0)

		// crosshair time tag + hover-a-bar tooltip
		if hovered {
			C.ImPlot_TagX_Str(mp.x, imgui.vec4(0.80, 0.80, 0.80, 1.0).c(), c'%.0f', mp.x)
			for k := 0; k < n_bars; k++ {
				bar := unsafe { &bars[k] }
				if mp.x >= f64(bar.t0) && mp.x <= f64(bar.t0 + bar.dur) && mp.y >= f64(bar.lane) + 0.12
					&& mp.y <= f64(bar.lane) + 0.88 {
					// period = start-to-start of the previous bar on this same lane, if any.
					mut prev_t0 := -1.0
					for j := 0; j < n_bars; j++ {
						bj := unsafe { &bars[j] }
						if bj.lane == bar.lane && bj.t0 < bar.t0 && f64(bj.t0) > prev_t0 {
							prev_t0 = f64(bj.t0)
						}
					}
					C.igBeginTooltip()
					C.igTextUnformatted(if bar.lane < n_lanes {
						unsafe { lane_labels[bar.lane] }
					} else {
						c'?'
					}, unsafe { nil })
					C.igText(c'start %.0f us   dur %.0f us', f64(bar.t0), f64(bar.dur))
					if prev_t0 >= 0.0 {
						C.igText(c'period (since prev on lane): %.0f us', f64(bar.t0) - prev_t0)
					}
					if bar.warn != 0 {
						C.igTextColored(imgui.vec4(0.95, 0.35, 0.35, 1.0).c(), c'OVERRAN (trigger)')
					}
					C.igTextDisabled(c'm = measure this bar (A=start, B=end)')
					C.igEndTooltip()
					// m measures this bar's exact span into the A/B markers.
					if C.igIsKeyPressed_Bool(.m, false) {
						unsafe {
							*ca = f64(bar.t0)
							*cb = f64(bar.t0 + bar.dur)
						}
					}
					break
				}
			}
		}
		C.ImPlot_EndPlot()
		return 1
	}
	return 0
}
