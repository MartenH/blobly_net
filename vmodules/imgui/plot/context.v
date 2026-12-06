module plot

// ImPlot contexts. ImPlot keeps its own context next to Dear ImGui's: create it after
// imgui.create_context() (or imgui.App.new()) and destroy it before imgui's.

// create_context creates an ImPlot context; it becomes the current one when there is
// none (set_current_context() switches).
pub fn create_context() &C.ImPlotContext {
	return C.ImPlot_CreateContext()
}

// DestroyContextCfg holds the options of destroy_context().
@[params]
pub struct DestroyContextCfg {
pub:
	ctx &C.ImPlotContext = unsafe { nil } // the context to destroy; nil: the current one
}

// destroy_context destroys cfg.ctx, by default the current ImPlot context.
pub fn destroy_context(cfg DestroyContextCfg) {
	C.ImPlot_DestroyContext(cfg.ctx)
}

// current_context returns the current ImPlot context (nil when there is none).
pub fn current_context() &C.ImPlotContext {
	return C.ImPlot_GetCurrentContext()
}

// set_current_context makes `ctx` the current ImPlot context.
pub fn set_current_context(ctx &C.ImPlotContext) {
	C.ImPlot_SetCurrentContext(ctx)
}

// set_imgui_context sets the Dear ImGui context ImPlot uses. Only needed when ImPlot is
// a separate shared library; module imgui.plot links it statically with Dear ImGui, so
// it shares imgui's current context already.
pub fn set_imgui_context(ctx &C.ImGuiContext) {
	C.ImPlot_SetImGuiContext(ctx)
}
