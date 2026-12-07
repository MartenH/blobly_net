module imgui

// Docking (enable it with ConfigFlags.docking_enable, or AppConfig.docking in the host):
// dock spaces, dock ids and window classes. Windows dock into each other by dragging
// their title bar; dock_space() makes an area of a window, and dock_space_over_viewport()
// the whole viewport, a place to dock into.

// WindowClass is ImGuiWindowClass, a plain value: it decides which windows may dock
// together and gives the platform backend hints about the windows' viewports. Its
// defaults are those of the C++ constructor.
pub struct WindowClass {
pub mut:
	class_id                      u32 // windows dock only with windows of the same class (0: unclassed)
	parent_viewport_id            u32 = u32(-1) // platform parent of the window's viewport (-1: default, 0: none)
	focus_route_parent_window_id  u32           // id of the window that has the focus route of this window
	viewport_flags_override_set   ViewportFlags // flags set on the window's own viewport
	viewport_flags_override_clear ViewportFlags // flags cleared on the window's own viewport
	tab_item_flags_override_set   TabItemFlags  // flags of the window's tab in a dock node
	dock_node_flags_override_set  DockNodeFlags // flags of the dock node that hosts the window
	docking_always_tab_bar        bool          // a floating window gets its own dock node with a tab bar
	docking_allow_unclassed       bool = true // windows of this class may dock with unclassed windows
	platform_icon_data            voidptr // opaque data for the platform backend
}

// c converts to cimgui's ImGuiWindowClass.
pub fn (w WindowClass) c() C.ImGuiWindowClass {
	return C.ImGuiWindowClass{
		ClassId:                    w.class_id
		ParentViewportId:           w.parent_viewport_id
		FocusRouteParentWindowId:   w.focus_route_parent_window_id
		ViewportFlagsOverrideSet:   w.viewport_flags_override_set
		ViewportFlagsOverrideClear: w.viewport_flags_override_clear
		TabItemFlagsOverrideSet:    w.tab_item_flags_override_set
		DockNodeFlagsOverrideSet:   w.dock_node_flags_override_set
		DockingAlwaysTabBar:        w.docking_always_tab_bar
		DockingAllowUnclassed:      w.docking_allow_unclassed
		PlatformIconData:           w.platform_icon_data
	}
}

// from_c converts an ImGuiWindowClass.
pub fn WindowClass.from_c(w C.ImGuiWindowClass) WindowClass {
	return WindowClass{
		class_id:                      w.ClassId
		parent_viewport_id:            w.ParentViewportId
		focus_route_parent_window_id:  w.FocusRouteParentWindowId
		viewport_flags_override_set:   w.ViewportFlagsOverrideSet
		viewport_flags_override_clear: w.ViewportFlagsOverrideClear
		tab_item_flags_override_set:   w.TabItemFlagsOverrideSet
		dock_node_flags_override_set:  w.DockNodeFlagsOverrideSet
		docking_always_tab_bar:        w.DockingAlwaysTabBar
		docking_allow_unclassed:       w.DockingAllowUnclassed
		platform_icon_data:            w.PlatformIconData
	}
}

// c_window_class converts an optional window class for a call (nil for none). Dear ImGui
// copies the class during the call.
fn c_window_class(window_class ?WindowClass) &C.ImGuiWindowClass {
	if wc := window_class {
		return &C.ImGuiWindowClass{
			...wc.c()
		}
	}
	return unsafe { nil }
}

// DockSpaceCfg holds the options of dock_space().
@[params]
pub struct DockSpaceCfg {
pub:
	size         Vec2 // 0: fill the remaining space on that axis
	flags        DockNodeFlags
	window_class ?WindowClass // only windows of this class dock here (none: any)
}

// dock_space places a dock space with id `dockspace_id` (e.g. get_id('dockspace')) in
// the current window, and returns that id. Windows dock into it by dragging, or with
// set_next_window_dock_id(). Submit it every frame, before the windows docked into it.
pub fn dock_space(dockspace_id u32, cfg DockSpaceCfg) u32 {
	c := c_window_class(cfg.window_class)
	return C.igDockSpace(dockspace_id, cfg.size.c(), cfg.flags, c)
}

// DockSpaceOverViewportCfg holds the options of dock_space_over_viewport().
@[params]
pub struct DockSpaceOverViewportCfg {
pub:
	dockspace_id u32 // 0: an id derived from the viewport
	viewport     &C.ImGuiViewport = unsafe { nil } // nil: the main viewport
	flags        DockNodeFlags // e.g. .passthru_central_node to see the background
	window_class ?WindowClass  // only windows of this class dock here (none: any)
}

// dock_space_over_viewport covers a viewport's work area with a window holding a dock
// space, and returns the dock space's id. Call it at the start of every frame, before
// the windows docked into it.
pub fn dock_space_over_viewport(cfg DockSpaceOverViewportCfg) u32 {
	c := c_window_class(cfg.window_class)
	return C.igDockSpaceOverViewport(cfg.dockspace_id, cfg.viewport, cfg.flags, c)
}

// SetNextWindowDockIdCfg holds the options of set_next_window_dock_id().
@[params]
pub struct SetNextWindowDockIdCfg {
pub:
	cond Cond // none: always
}

// set_next_window_dock_id docks the next window into dock node `dock_id` (a dock space
// id or a node id from window_dock_id()).
pub fn set_next_window_dock_id(dock_id u32, cfg SetNextWindowDockIdCfg) {
	C.igSetNextWindowDockID(dock_id, cfg.cond)
}

// set_next_window_class sets the class of the next window (Dear ImGui copies it): which
// windows it docks with, and viewport hints for the platform backend.
pub fn set_next_window_class(window_class WindowClass) {
	c := window_class.c()
	C.igSetNextWindowClass(&c)
}

// window_dock_id returns the id of the dock node of the current window, 0 when it is not
// in one (GetWindowDockID).
pub fn window_dock_id() u32 {
	return C.igGetWindowDockID()
}

// is_window_docked reports whether the current window is docked into another window or
// a dock space.
pub fn is_window_docked() bool {
	return C.igIsWindowDocked()
}
