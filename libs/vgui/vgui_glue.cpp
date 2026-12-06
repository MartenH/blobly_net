// vgui_glue — the C-ABI glue for the V `vgui` module. Lifecycle (GLFW + multi-viewport,
// event-driven) and the higher-level composites (the ImPlot swimlane) live here in C++
// where the ImGui/ImPlot C++ API is ergonomic; V binds cimgui directly for plain widgets.
#ifdef __APPLE__
// macOS's GL driver deprecated the fixed-function/compatibility API in 10.14 but still ships
// it; silence the warning noise from vgui_glue's plain gl* calls rather than rewrite them onto
// a second, VAO-based path this module has no other reason to carry.
#define GL_SILENCE_DEPRECATION
#endif
#include "imgui.h"
#include "imgui_internal.h" // DockBuilder* (initial docked layout)
#include "implot.h"
#include "backends/imgui_impl_glfw.h"
#include "backends/imgui_impl_opengl3.h"
#ifdef IMGUI_ENABLE_FREETYPE
#include "misc/freetype/imgui_freetype.h"
#endif
#include <GLFW/glfw3.h>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <cmath>
#include <string>

extern "C" {

typedef struct { float t0, dur; int lane; unsigned int color; int warn; int preempted; int style; } VBar;
typedef struct { float x; int lane_from, lane_to; } VLink;

static GLFWwindow* g_win = nullptr;
static bool g_event_driven = true;
static const char* g_dump = nullptr;

// apply our style tweaks on top of imgui's palette (StyleColors* resets these, so this
// is re-run after every theme switch).
static void apply_style_tweaks() {
    ImGuiStyle& s = ImGui::GetStyle();
    // imgui defaults are very tight — loosen the whole UI for a desktop-app feel.
    s.WindowPadding   = ImVec2(10.0f, 8.0f);
    s.FramePadding    = ImVec2(10.0f, 7.0f);   // taller menu bar / buttons / inputs
    s.ItemSpacing     = ImVec2(10.0f, 8.0f);   // gap between widgets (rows breathe)
    s.ItemInnerSpacing= ImVec2(8.0f, 6.0f);
    s.CellPadding     = ImVec2(8.0f, 4.0f);    // table cell padding
    s.IndentSpacing   = 20.0f;
    s.ScrollbarSize   = 14.0f;
    s.GrabMinSize     = 12.0f;
    s.WindowRounding  = 5.0f; s.FrameRounding = 4.0f; s.PopupRounding = 4.0f;
    s.TabRounding     = 4.0f; s.GrabRounding  = 3.0f; s.ScrollbarRounding = 4.0f;
    s.WindowBorderSize= 1.0f; s.FrameBorderSize = 0.0f;
    s.DockingSeparatorSize = 6.0f;            // the bar between docked panels, as wide as a pane's
}
// hx() unpacks 0xRRGGBB (+ alpha) into an imgui ImVec4.
static ImVec4 hx(unsigned int c, float a = 1.0f) {
    return ImVec4(((c >> 16) & 0xFF) / 255.0f, ((c >> 8) & 0xFF) / 255.0f, (c & 0xFF) / 255.0f, a);
}
// VS Code "Dark+" flavoured palette — neutral #1E1E1E greys with a #007ACC blue accent
// (selection/headers/checks). Seeds every slot from StyleColorsDark first so slots not set
// below (text links, nav highlights) stay sane, then overlays the visible chrome.
static void style_vscode_dark() {
    ImGui::StyleColorsDark();
    const unsigned int bg0=0x1E1E1E, bg1=0x252526, bg2=0x2D2D2D, bg3=0x333333;
    const unsigned int input=0x3C3C3C, inputHov=0x464647, border=0x3C3C3C, borderLt=0x303031;
    const unsigned int text=0xD4D4D4, textDim=0x858585;
    const unsigned int accent=0x007ACC, accentHov=0x1177BB, sel=0x094771, selText=0x264F78;
    ImVec4* c = ImGui::GetStyle().Colors;
    c[ImGuiCol_Text]                 = hx(text);
    c[ImGuiCol_TextDisabled]         = hx(textDim);
    c[ImGuiCol_WindowBg]             = hx(bg0);
    c[ImGuiCol_ChildBg]              = hx(0, 0.0f);
    c[ImGuiCol_PopupBg]              = hx(bg1);
    // WINDOW EDGES, and child-panel edges with them: ImGui has one Border slot and
    // vgui_child_begin asks for borders, so this colour outlines both. That is what bounds how
    // far it can go -- 1.51:1 was too little to separate two stacked windows, and the ~2.9:1 it
    // would take to clear the 3:1 guideline turns every child panel in the app into a wireframe.
    // 2.00:1 is the compromise, and it is deliberately the SMALLER half of net#154: the focus
    // cue above is what answers "which window am I about to click", and an outline cannot.
    c[ImGuiCol_Border]               = hx(0x4E4E4E);
    c[ImGuiCol_BorderShadow]         = hx(0, 0.0f);
    c[ImGuiCol_FrameBg]              = hx(input);
    c[ImGuiCol_FrameBgHovered]       = hx(inputHov);
    c[ImGuiCol_FrameBgActive]        = hx(sel);
    c[ImGuiCol_TitleBg]              = hx(bg1);
    // THE FOCUS CUE, and the theme had none. All three title slots were bg1, so a focused window
    // was drawn exactly like an unfocused one -- and at 1.09:1 against the body the bar itself is
    // barely a bar. Overlapping floating windows had a 1px 1.51:1 outline between them and
    // nothing else, which is what "you have to look twice to click the right one" is (net#154).
    //
    // `sel`, NOT `accent`, and the difference is one a screenshot settled. ImGui paints a DOCKED
    // node's tab-bar background from these same slots, so this colour is not the narrow strip on
    // a floating window it looks like in the palette -- it is a full-width bar across the top of
    // whichever docked panel has focus. In accent (3.40:1) that is a slab of bright blue and the
    // loudest thing on screen. `sel` is the palette's dark selection blue: a clear hue shift off
    // the neutral bar next to it, at a weight a full-width strip can carry.
    c[ImGuiCol_TitleBgActive]        = hx(sel);
    c[ImGuiCol_TitleBgCollapsed]     = hx(bg1);
    c[ImGuiCol_MenuBarBg]            = hx(bg1);
    c[ImGuiCol_ScrollbarBg]          = hx(bg0);
    c[ImGuiCol_ScrollbarGrab]        = hx(0x4E4E4E);
    c[ImGuiCol_ScrollbarGrabHovered] = hx(0x5A5A5A);
    c[ImGuiCol_ScrollbarGrabActive]  = hx(0x646464);
    c[ImGuiCol_CheckMark]            = hx(accent);
    c[ImGuiCol_SliderGrab]           = hx(accent);
    c[ImGuiCol_SliderGrabActive]     = hx(accentHov);
    c[ImGuiCol_Button]               = hx(bg3);
    c[ImGuiCol_ButtonHovered]        = hx(0x454545);
    c[ImGuiCol_ButtonActive]         = hx(sel);
    c[ImGuiCol_Header]               = hx(sel);      // selected rows / tree / menu items
    c[ImGuiCol_HeaderHovered]        = hx(0x37373D);
    c[ImGuiCol_HeaderActive]         = hx(sel);
    c[ImGuiCol_Separator]            = hx(border);
    c[ImGuiCol_SeparatorHovered]     = hx(accent);
    c[ImGuiCol_SeparatorActive]      = hx(accent);
    c[ImGuiCol_ResizeGrip]           = hx(bg3);
    c[ImGuiCol_ResizeGripHovered]    = hx(accent);
    c[ImGuiCol_ResizeGripActive]     = hx(accentHov);
    c[ImGuiCol_PlotLines]            = hx(accent);
    c[ImGuiCol_PlotLinesHovered]     = hx(accentHov);
    c[ImGuiCol_PlotHistogram]        = hx(accent);
    c[ImGuiCol_PlotHistogramHovered] = hx(accentHov);
    c[ImGuiCol_TextSelectedBg]       = hx(selText);
    c[ImGuiCol_Tab]                  = hx(bg2);
    // HOVER YOU CAN SEE (net#155). At 1.32:1 over the resting tab the old hover was invisible,
    // which is a shame because hover is exactly when a cue is useful: the pointer is already on
    // the thing, and nothing else in this GUI says a tab can be dragged. Accent-family, so it
    // reads as the same "this is interactive" language as the overline below and the docking
    // preview the drag itself produces.
    c[ImGuiCol_TabHovered]           = hx(0x0E639C);
    c[ImGuiCol_TabSelected]          = hx(bg0);
    c[ImGuiCol_TabDimmed]            = hx(bg1);
    c[ImGuiCol_TabDimmedSelected]    = hx(bg0);
    // THE DOCKED HALF OF THE FOCUS CUE. TabSelected and TabDimmedSelected are both bg0 on
    // purpose -- the VS Code look, where the active tab merges into the pane under it -- so a
    // dock node looked the same whether it had focus or not, and changing the fills to fix that
    // would trade one deliberate thing for another. The overline is a separate slot: it marks the
    // focused node's active tab without touching a single fill.
    c[ImGuiCol_TabSelectedOverline]  = hx(accent);
    // TRANSPARENT, as every built-in ImGui style sets it -- and here it is the point rather than
    // a convention followed. The overline IS the focus cue, so an unfocused node carrying a
    // faint one of its own weakens exactly the distinction it exists to draw. Present or absent
    // reads faster than bright or dim.
    c[ImGuiCol_TabDimmedSelectedOverline] = hx(0, 0.0f);
    c[ImGuiCol_DockingPreview]       = hx(accent, 0.4f);
    c[ImGuiCol_DockingEmptyBg]       = hx(bg0);
    c[ImGuiCol_TableHeaderBg]        = hx(bg1);
    c[ImGuiCol_TableBorderStrong]    = hx(border);
    c[ImGuiCol_TableBorderLight]     = hx(borderLt);
}
extern "C" void vgui_set_theme(int dark) {
    if (dark) style_vscode_dark(); else ImGui::StyleColorsLight();
    apply_style_tweaks();
}
// scale ALL UI text (1.0 = the loaded font's native size). imgui 1.92 moved this from
// io.FontGlobalScale to style.FontScaleMain.
extern "C" void vgui_set_font_scale(float s) { ImGui::GetStyle().FontScaleMain = s; }

// jump to an absolute column. TableNextColumn-only navigation forces callers that skip columns
// to count them — a count that silently lands text in the wrong column when a column is added.
extern "C" void vgui_table_set_col(int n) { ImGui::TableSetColumnIndex(n); }

int vgui_init(const char* title, int w, int h, int event_driven) {
    g_event_driven = event_driven != 0;
    if (!glfwInit()) return 1;
    glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
#ifdef __APPLE__
    // macOS's Cocoa GLFW backend offers only the legacy context (<3.2, no hints) or a 3.2+
    // CORE, FORWARD-COMPATIBLE one — it refuses a bare "3.0" request outright (glfwCreateWindow
    // returns NULL), unlike Linux/Windows where 3.0 quietly hands back whatever the driver's
    // compatibility profile supports. imgui's GL3 backend runs equally well on the core profile.
    glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 2);
    glfwWindowHint(GLFW_OPENGL_PROFILE, GLFW_OPENGL_CORE_PROFILE);
    glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT, GLFW_TRUE);
#else
    glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 0);
#endif
    // A FIXED size, exactly as asked — no maximize, no clamping. Both were tried and both
    // created failures worse than the one they solved: the maximized first frame scrambled
    // dock layouts persisted at the old size (panels in a corner, the rest black), and a
    // "helpful" work-area clamp made the headless screenshot geometry depend on the monitor
    // it rendered on, planted windows under docked taskbars by discarding the work-area
    // origin, and went negative on tiny displays. The caller states a size; it gets it.
    if (w <= 0) w = 1500;
    if (h <= 0) h = 850;
    g_win = glfwCreateWindow(w, h, title, nullptr, nullptr);
    if (!g_win) return 2;
    glfwSetWindowPos(g_win, 60, 80);
    glfwMakeContextCurrent(g_win);
    glfwSwapInterval(1);
    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImPlot::CreateContext();
    ImGuiIO& io = ImGui::GetIO();
    io.ConfigFlags |= ImGuiConfigFlags_DockingEnable | ImGuiConfigFlags_ViewportsEnable;
#ifdef IMGUI_ENABLE_FREETYPE
    io.Fonts->SetFontLoader(ImGuiFreeType::GetFontLoader()); // crisp text (hinting + AA)
#endif
    vgui_set_theme(1);
    ImGui_ImplGlfw_InitForOpenGL(g_win, true);
#ifdef __APPLE__
    // Matches the 3.2 core context requested above — GLSL 1.30 (used elsewhere) is a GL 3.0
    // compatibility-profile shading language version and macOS's core-profile driver refuses it.
    ImGui_ImplOpenGL3_Init("#version 150");
#else
    ImGui_ImplOpenGL3_Init("#version 130");
#endif
    return 0;
}

// vgui_set_window_icon sets the OS window / taskbar icon from a w×h RGBA8 buffer (the caller
// owns the pixels; GLFW copies them). Call after vgui_init. On macOS GLFW ignores this (uses
// the .app bundle icon), which is fine.
void vgui_set_window_icon(int w, int h, const unsigned char* rgba) {
    if (!g_win || !rgba || w <= 0 || h <= 0) return;
    GLFWimage img;
    img.width = w; img.height = h;
    img.pixels = (unsigned char*)rgba;
    glfwSetWindowIcon(g_win, 1, &img);
}

// vgui_set_window_icons is set_window_icon with several candidate sizes in one call, so the
// OS picks the native one per context (Windows: taskbar 32, title bar 16) instead of scaling
// a single bitmap. One call replaces the whole set — GLFW does not accumulate across calls.
void vgui_set_window_icons(int count, const int* w, const int* h,
                           const unsigned char* const* rgba) {
    if (!g_win || !w || !h || !rgba || count <= 0) return;
    if (count > 8) count = 8; // keep the best 8 rather than dropping the whole set
    GLFWimage imgs[8];
    int n = 0;
    for (int i = 0; i < count; i++) {
        if (!rgba[i] || w[i] <= 0 || h[i] <= 0) continue;
        imgs[n].width = w[i]; imgs[n].height = h[i];
        imgs[n].pixels = (unsigned char*)rgba[i];
        n++;
    }
    if (n) glfwSetWindowIcon(g_win, n, imgs);
}

// vgui_create_texture uploads a w×h RGBA8 buffer as a GL texture and returns its id (0 on
// failure). GL 1.1 calls only — no loader needed on Windows, where GLFW's header gives us
// nothing newer. Needs the GL context, so call after vgui_init; the caller keeps the id for
// the process lifetime (nothing here ever frees one).
unsigned int vgui_create_texture(int w, int h, const unsigned char* rgba) {
    if (!g_win || !rgba || w <= 0 || h <= 0) return 0;
    GLuint tex = 0;
    glGenTextures(1, &tex);
    if (!tex) return 0;
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
#ifndef GL_CLAMP_TO_EDGE
#define GL_CLAMP_TO_EDGE 0x812F /* GL 1.2 token; Windows' GL 1.1 header may lack it */
#endif
    // Clamp, or GL_REPEAT bleeds the opposite edge into border texels under linear
    // filtering — the wordmark's ink touches all four borders.
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    return (unsigned int)tex;
}

// vgui_menu_image draws a texture as a menu-bar item: current font size tall, width from the
// texture's aspect ratio, multiplied by the theme's text color — a white-on-transparent mark
// is the theme's ink by construction, and follows a theme switch with no caller involvement.
void vgui_menu_image(unsigned int tex, float aspect) {
    if (!tex || aspect <= 0.0f) return;
    // Painted straight into the draw list, centered in the menu-bar rect; the layout only
    // sees a zero-HEIGHT spacer for the width. An ImGui::Image item here would instead set
    // the bar's line height from the image's own y, and every menu after it drops lower —
    // the item path and the text path disagree about where a line starts.
    ImDrawList* dl = ImGui::GetWindowDrawList();
    // BeginMenuBar's clip rect IS the bar; center in that rather than trusting window
    // fields, whose height the pushed menu FramePadding does not reach.
    ImVec2 cmin = dl->GetClipRectMin();
    ImVec2 cmax = dl->GetClipRectMax();
    float h = ImGui::GetFontSize();
    float w = h * aspect;
    ImVec2 p = ImGui::GetCursorScreenPos();
    float y = cmin.y + (cmax.y - cmin.y - h) * 0.5f;
    dl->AddImage((ImTextureID)(intptr_t)tex, ImVec2(p.x, y), ImVec2(p.x + w, y + h),
                 ImVec2(0, 0), ImVec2(1, 1), ImGui::GetColorU32(ImGuiCol_Text));
    ImGui::Dummy(ImVec2(w, 0.0f));
}

// Frames to keep rendering at full rate after the last UI activity, so imgui animations
// (window close, dock reflow, tab/hover fades) play smoothly instead of at the idle wait
// rate. Set in vgui_frame_end when activity is detected; counted down here.
static int g_busy_frames = 0;

int vgui_running() {
    if (glfwWindowShouldClose(g_win)) return 0;
    if (g_event_driven) {
        // Busy (recent input / active item / animation) → ~60fps; truly idle → 0.5s wait.
        if (g_busy_frames > 0) glfwWaitEventsTimeout(1.0/60.0);
        else glfwWaitEventsTimeout(0.5);
    } else {
        glfwPollEvents();
    }
    return 1;
}

static ImGuiID g_dockspace_id = 0;

// frame_begin opens a full-work-area HOST window with a menu bar; the app then draws the
// menu bar, an activity bar (a fixed-width child), and vgui_dockspace() which fills the
// rest. frame_end closes the host window. This is the VS Code shell layout.
// Menu-bar vertical padding — the host window's menu-bar height is baked at Begin() from
// FramePadding.y, so we push a bigger value just around Begin() (and again around the menu
// items in vgui_menu_bar_begin) to get a tall, easy-to-hit menu bar without inflating every
// other framed widget.
static float g_menu_pad_y = 16.0f;

void vgui_frame_begin() {
    ImGui_ImplOpenGL3_NewFrame();
    ImGui_ImplGlfw_NewFrame();
    ImGui::NewFrame();
    const ImGuiViewport* vp = ImGui::GetMainViewport();
    ImGui::SetNextWindowPos(vp->WorkPos);
    ImGui::SetNextWindowSize(vp->WorkSize);
    ImGui::SetNextWindowViewport(vp->ID);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 0.0f);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0.0f);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0.0f, 0.0f));
    // taller menu bar: MenuBarHeight = FontSize + 2*FramePadding.y, computed in Begin()
    ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(ImGui::GetStyle().FramePadding.x, g_menu_pad_y));
    ImGuiWindowFlags f = ImGuiWindowFlags_MenuBar | ImGuiWindowFlags_NoDocking
        | ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoResize
        | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoBringToFrontOnFocus | ImGuiWindowFlags_NoNavFocus;
    ImGui::Begin("##host", nullptr, f);
    ImGui::PopStyleVar(4);
}

static void dock_grips(ImDrawList* dl, ImGuiDockNode* n);

// dockspace creates the dockspace filling the remaining content region of the host window
// (call it AFTER the activity-bar child + SameLine).
void vgui_dockspace() {
    g_dockspace_id = ImGui::GetID("##dockspace");
    ImGui::DockSpace(g_dockspace_id, ImVec2(0.0f, 0.0f), ImGuiDockNodeFlags_None);
    // into the window the dockspace draws its bars in, which the panels cover
    ImGuiDockNode* root = ImGui::DockBuilderGetNode(g_dockspace_id);
    if (root != nullptr && root->HostWindow != nullptr) {
        ImDrawList* dl = root->HostWindow->DrawList;
        dl->PushClipRect(root->Pos, ImVec2(root->Pos.x + root->Size.x, root->Pos.y + root->Size.y), false);
        dock_grips(dl, root);
        dl->PopClipRect();
    }
}

// vgui_dock_2col builds a one-time 2-column docked layout in the main dockspace: window
// `left` gets `ratio` of the width, `right` the rest. Both start DOCKED inside the main
// window (no stray OS windows); the user can still drag a tab out later. Idempotent — only
// builds when the node has no existing split (first run / fresh imgui.ini).
void vgui_dock_2col(const char* left, const char* right, float ratio) {
    if (g_dockspace_id == 0) return;
    ImGuiDockNode* node = ImGui::DockBuilderGetNode(g_dockspace_id);
    if (node && node->IsSplitNode()) return; // layout already set (persisted in imgui.ini)
    ImGui::DockBuilderRemoveNode(g_dockspace_id);
    ImGui::DockBuilderAddNode(g_dockspace_id, ImGuiDockNodeFlags_DockSpace);
    ImGui::DockBuilderSetNodeSize(g_dockspace_id, ImGui::GetMainViewport()->WorkSize);
    ImGuiID rightId;
    ImGuiID leftId = ImGui::DockBuilderSplitNode(g_dockspace_id, ImGuiDir_Left, ratio, NULL, &rightId);
    ImGui::DockBuilderDockWindow(left, leftId);
    ImGui::DockBuilderDockWindow(right, rightId);
    ImGui::DockBuilderFinish(g_dockspace_id);
}

// frame_end is frame_render then frame_present: the split lets a caller measure the frame's work
// without the swap, which blocks for vsync.
void vgui_frame_render();
void vgui_frame_present();
void vgui_frame_end() { vgui_frame_render(); vgui_frame_present(); }

// frame_render closes the frame and draws it into the back buffer.
void vgui_frame_render() {
    ImGui::End(); // host window (opened in frame_begin)
    ImGui::Render();
    int w,h; glfwGetFramebufferSize(g_win,&w,&h);
    glViewport(0,0,w,h); glClearColor(0.11f,0.12f,0.14f,1); glClear(GL_COLOR_BUFFER_BIT);
    ImGui_ImplOpenGL3_RenderDrawData(ImGui::GetDrawData());
    if (g_dump) { // GL_BACK pre-swap (WSLg-proof capture)
        unsigned char* px=(unsigned char*)malloc(w*h*3);
        glReadBuffer(GL_BACK); glPixelStorei(GL_PACK_ALIGNMENT,1);
        glReadPixels(0,0,w,h,GL_RGB,GL_UNSIGNED_BYTE,px);
        FILE* f=fopen(g_dump,"wb");
        if(f){ fprintf(f,"P6\n%d %d\n255\n",w,h); for(int y=h-1;y>=0;y--) fwrite(px+y*w*3,1,w*3,f); fclose(f); }
        free(px); g_dump=nullptr;
    }
    // ImGui::RenderPlatformWindowsDefault in its two halves: the torn-off windows are drawn here,
    // with the frame's work, and swapped in frame_present with the main window's
    ImGuiIO& io = ImGui::GetIO();
    if (io.ConfigFlags & ImGuiConfigFlags_ViewportsEnable) {
        GLFWwindow* b = glfwGetCurrentContext();
        ImGui::UpdatePlatformWindows();
        ImGuiPlatformIO& pio = ImGui::GetPlatformIO();
        for (int i = 1; i < pio.Viewports.Size; i++) {
            ImGuiViewport* v = pio.Viewports[i];
            if (v->Flags & ImGuiViewportFlags_IsMinimized) continue;
            if (pio.Platform_RenderWindow) pio.Platform_RenderWindow(v, nullptr);
            if (pio.Renderer_RenderWindow) pio.Renderer_RenderWindow(v, nullptr);
        }
        glfwMakeContextCurrent(b);
    }
}

// frame_present shows it: every window's swap, which blocks for vsync.
void vgui_frame_present() {
    ImGuiIO& io = ImGui::GetIO();
    if (io.ConfigFlags & ImGuiConfigFlags_ViewportsEnable) {
        GLFWwindow* b = glfwGetCurrentContext();
        ImGuiPlatformIO& pio = ImGui::GetPlatformIO();
        for (int i = 1; i < pio.Viewports.Size; i++) {
            ImGuiViewport* v = pio.Viewports[i];
            if (v->Flags & ImGuiViewportFlags_IsMinimized) continue;
            if (pio.Platform_SwapBuffers) pio.Platform_SwapBuffers(v, nullptr);
            if (pio.Renderer_SwapBuffers) pio.Renderer_SwapBuffers(v, nullptr);
        }
        glfwMakeContextCurrent(b);
    }
    glfwSwapBuffers(g_win);
    // Keep rendering at full rate for a short burst after any UI activity so imgui's
    // close/reflow/hover animations settle smoothly (otherwise they play at the 0.5s idle
    // rate → a window takes ~1-2s to visibly close). True idle falls back to the cheap wait.
    bool active = io.MouseDown[0] || io.MouseDown[1] || io.MouseDown[2]
        || io.MouseWheel != 0.0f || io.MouseWheelH != 0.0f
        || io.MouseDelta.x != 0.0f || io.MouseDelta.y != 0.0f
        || io.WantTextInput || ImGui::IsAnyItemActive();
    if (active) g_busy_frames = 45;          // ~0.75s of smooth frames after the last input
    else if (g_busy_frames > 0) g_busy_frames--;
}

// vgui_keep_busy: render the next frames at full rate even with no input — for a view that
// changes every frame on its own (a live plot). Call it each frame the view is shown.
void vgui_keep_busy() { if (g_busy_frames < 2) g_busy_frames = 2; }

void vgui_shutdown() {
    ImGui_ImplOpenGL3_Shutdown(); ImGui_ImplGlfw_Shutdown();
    ImPlot::DestroyContext(); ImGui::DestroyContext();
    if (g_win) glfwDestroyWindow(g_win);
    glfwTerminate();
}
double vgui_time() { return glfwGetTime(); }

// vgui_add_font loads a TTF as the default UI font (call after vgui_init, before the loop).
// Returns 1 on success. Caller should verify the file exists first (imgui asserts on a bad
// path). Rebuilds the atlas so the GL backend re-uploads it.
int vgui_add_font(const char* path, float size_px) {
    ImGuiIO& io = ImGui::GetIO();
    ImFont* f = io.Fonts->AddFontFromFileTTF(path, size_px);
    if (!f) return 0;
    io.FontDefault = f;
    ImGui_ImplOpenGL3_DestroyDeviceObjects(); // force the font texture to rebuild next frame
    return 1;
}
// vgui_add_font_merge merges a second face INTO the current default font: glyphs the main face
// lacks are taken from this one. The class fix for a symbol drawn as `?` (#306: Consolas has no
// ↻ or ⚠) — one fallback face with the symbols, rather than a label rule enforced by nothing.
// NO GLYPH RANGES, on purpose: this is ImGui 1.92, where ImFontConfig::GlyphRanges is marked
// *LEGACY* (imgui.h) and glyphs are loaded on demand from every source of a font — the main
// face already draws U+2014 with no ranges, and the merged face is another source of the same
// font. Three review rounds asked for ranges; the header is the answer.
int vgui_add_font_merge(const char* path, float size_px) {
    ImGuiIO& io = ImGui::GetIO();
    ImFontConfig cfg;
    cfg.MergeMode = true;
    ImFont* f = io.Fonts->AddFontFromFileTTF(path, size_px, &cfg);
    if (!f) return 0;
    ImGui_ImplOpenGL3_DestroyDeviceObjects();
    return 1;
}
// vgui_set_ini_path: where ImGui keeps window rects and the dock tree. Default is imgui.ini in
// the working directory, i.e. per checkout or bundle; the app points it at the same per-user
// directory its settings live in, so the layout and the preferences have ONE home (#306).
//
// The APP owns the write (#308). IniFilename stays null -- ImGui's own writer is fopen, write,
// fclose over the live path, so an overlapping write from a second instance of one user could
// leave a half-written file, and ImGui answers an unreadable layout by silently falling back to
// the default one. Read here (before the first frame, which is when NewFrame would have done
// it), and written by the app through the temp-and-rename every other per-user file here goes
// through. What is NOT bought back is coordination: two instances still race, and the last
// writer still wins, exactly as for settings.toml (#309).
static std::string g_ini_path;
// An empty path disables the file both ways: nothing is read, nothing is written -- a headless
// render must not depend on a layout an earlier run left in the working directory.
void vgui_set_ini_path(const char* path) {
    g_ini_path = path;
    ImGui::GetIO().IniFilename = nullptr;
    if (!g_ini_path.empty()) ImGui::LoadIniSettingsFromDisk(g_ini_path.c_str());
}
// vgui_ini_dirty: ImGui raises this when the layout has changed and has settled -- at most once
// every io.IniSavingRate (5 s), so asking every frame is not a write every frame.
int vgui_ini_dirty(void) { return ImGui::GetIO().WantSaveIniSettings ? 1 : 0; }
// vgui_ini_data: the layout as ImGui would have written it. The pointer is ImGui's own buffer,
// valid until the next call -- copy it before the next frame.
const char* vgui_ini_data(void) { return ImGui::SaveIniSettingsToMemory(NULL); }
// vgui_ini_saved: the app has dealt with it. Cleared by the app whatever the write did, so a
// failing disk raises one warning rather than one per settling period.
void vgui_ini_saved(void) { ImGui::GetIO().WantSaveIniSettings = false; }
// vgui_wake posts an empty event to unblock glfwWaitEvents from ANOTHER thread — the
// event-driven equivalent of gui's queue_command. glfwPostEmptyEvent is one of the few
// thread-safe GLFW calls, so an RX/sim thread can call this to request a repaint.
void vgui_wake() { glfwPostEmptyEvent(); }
void vgui_dump_ppm(const char* path) { g_dump = path; }

// --- curated widget glue (scalar C ABI over imgui) ---
void vgui_set_next_window(float x, float y, float w, float h) {
    // x/y are MAIN-WINDOW-relative: with multi-viewport enabled, ImGui window coords are
    // absolute DESKTOP coords, so a bare (x,y) lands on the primary monitor even when the
    // app runs on another one. Offset by the main viewport pos. (#55 applied this to
    // eval/vgui/vgui_glue.cpp; the libs copy this app actually links never got it — so
    // every floating window regressed to the wrong monitor.)
    // FirstUseEver, NOT Once: Once re-applies on the first Begin of EVERY SESSION and
    // overrides the rect imgui.ini saved, so a persistent window (the floating DBC editor)
    // snapped back to its hardcoded default on every launch. FirstUseEver yields to the ini —
    // the caller's values are only the seed for a window the user has never placed.
    const ImGuiViewport* vp = ImGui::GetMainViewport();
    ImGui::SetNextWindowPos(ImVec2(vp->Pos.x + x, vp->Pos.y + y), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(w,h), ImGuiCond_FirstUseEver);
}
// vgui_set_window_focus brings a docked window's tab to the front by name.
void vgui_set_window_focus(const char* name) { ImGui::SetWindowFocus(name); }
// --- menu bar (sits above the dockspace) ---
// match the item height to the taller bar (pushed in frame_begin) so File/View/Settings
// fill it and are hit-able across the full height.
int  vgui_menu_bar_begin() {
    ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(ImGui::GetStyle().FramePadding.x, g_menu_pad_y));
    if (ImGui::BeginMenuBar()) return 1;
    ImGui::PopStyleVar();
    return 0;
}
void vgui_menu_bar_end() { ImGui::EndMenuBar(); ImGui::PopStyleVar(); }
int  vgui_menu_begin(const char* label) { return ImGui::BeginMenu(label) ? 1 : 0; }
void vgui_menu_end() { ImGui::EndMenu(); }
// right-click context menu on the LAST-submitted item: returns 1 if open (render menu_items
// then call vgui_end_popup). `id` keeps each row's menu distinct.
int  vgui_begin_popup_context_item(const char* id) { return ImGui::BeginPopupContextItem(id) ? 1 : 0; }
// right-click context menu for the CURRENT WINDOW/child (no prior item needed) — the
// scrollback consoles use it for copy actions. Pair with vgui_end_popup.
int  vgui_begin_popup_context_window() { return ImGui::BeginPopupContextWindow() ? 1 : 0; }
// put text on the OS clipboard (GLFW backend bridges it; WSLg bridges to Windows).
void vgui_clipboard_set(const char* s) { ImGui::SetClipboardText(s); }
void vgui_end_popup() { ImGui::EndPopup(); }
int  vgui_menu_item(const char* label) { return ImGui::MenuItem(label) ? 1 : 0; }
int  vgui_menu_item_shortcut(const char* label, const char* shortcut) { return ImGui::MenuItem(label, shortcut) ? 1 : 0; }
int  vgui_menu_item_check(const char* label, int checked) {
    bool b = checked != 0;
    ImGui::MenuItem(label, nullptr, &b);
    return b ? 1 : 0;
}

// --- more widgets ---
// checkbox square side = FontSize + 2*FramePadding.y; our theme padding (7) makes chunky boxes,
// so shrink just the checkbox's vertical padding for a smaller tick box (keeps the label height).
int  vgui_checkbox(const char* label, int cur) {
    bool b = cur != 0;
    float px = ImGui::GetStyle().FramePadding.x;
    float py = ImGui::GetStyle().FramePadding.y;
    ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(px, py * 0.4f));
    ImGui::Checkbox(label, &b);
    ImGui::PopStyleVar();
    return b ? 1 : 0;
}
void vgui_text_colored(int r, int g, int b, const char* s) {
    ImGui::TextColored(ImVec4(r/255.f, g/255.f, b/255.f, 1.f), "%s", s);
}
// NB: a normal-height Button, NOT ImGui::SmallButton — SmallButton zeroes vertical
// padding, so it sits shorter than the inputs/combos beside it. Uniform frame height
// (buttons == inputs == selects) matches vlang/gui and reads far cleaner in toolbars.
int  vgui_small_button(const char* label) { return ImGui::Button(label) ? 1 : 0; }
void vgui_spacing() { ImGui::Spacing(); }
void vgui_separator() { ImGui::Separator(); }
void vgui_quit() { if (g_win) glfwSetWindowShouldClose(g_win, 1); }

// vgui_dock_3 builds a one-time 3-column docked layout: `a` (left, aw fraction) | `b`
// (middle, rest) | `c` (right, cw fraction). All start docked inside the one main window.
void vgui_dock_3(const char* a, const char* b, const char* c, float aw, float cw) {
    if (g_dockspace_id == 0) return;
    ImGuiDockNode* node = ImGui::DockBuilderGetNode(g_dockspace_id);
    if (node && node->IsSplitNode()) return;
    ImGui::DockBuilderRemoveNode(g_dockspace_id);
    ImGui::DockBuilderAddNode(g_dockspace_id, ImGuiDockNodeFlags_DockSpace);
    ImGui::DockBuilderSetNodeSize(g_dockspace_id, ImGui::GetMainViewport()->WorkSize);
    ImGuiID rest, mid;
    ImGuiID left = ImGui::DockBuilderSplitNode(g_dockspace_id, ImGuiDir_Left, aw, NULL, &rest);
    ImGuiID right = ImGui::DockBuilderSplitNode(rest, ImGuiDir_Right, cw / (1.0f - aw), NULL, &mid);
    ImGui::DockBuilderDockWindow(a, left);
    ImGui::DockBuilderDockWindow(b, mid);
    ImGui::DockBuilderDockWindow(c, right);
    ImGui::DockBuilderFinish(g_dockspace_id);
}

// --- ImPlot line plot (live signal graphs) ---
// vgui_sparkline: a tiny frameless plot of `n` samples in [0, y_max] — no axes, no legend,
// no mouse, no title — sized `w` x `h` pixels. For a bus-load strip on a Buses row.
void vgui_sparkline(const char* id, const float* ys, int n, float y_max, float w, float h) {
    ImPlotFlags pf = ImPlotFlags_NoTitle | ImPlotFlags_NoLegend | ImPlotFlags_NoMenus
                   | ImPlotFlags_NoMouseText | ImPlotFlags_NoInputs | ImPlotFlags_NoFrame;
    ImPlotAxisFlags af = ImPlotAxisFlags_NoDecorations;
    ImPlot::PushStyleVar(ImPlotStyleVar_PlotPadding, ImVec2(0, 0));
    if (ImPlot::BeginPlot(id, ImVec2(w, h), pf)) {
        ImPlot::SetupAxes(nullptr, nullptr, af, af);
        ImPlot::SetupAxesLimits(0, n > 1 ? n - 1 : 1, 0, y_max, ImPlotCond_Always);
        ImPlot::PlotShaded("##fill", ys, n, 0.0);
        ImPlot::PlotLine("##line", ys, n);
        ImPlot::EndPlot();
    }
    ImPlot::PopStyleVar();
}

// vgui_cells: `n` equal cells across `w` x `h` pixels, cell k filled with cols[k] (a packed
// IM_COL32; 0 leaves the strip's faint background). A state timeline, nothing to click.
void vgui_cells(const unsigned int* cols, int n, float w, float h) {
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    dl->AddRectFilled(p, ImVec2(p.x + w, p.y + h), ImGui::GetColorU32(ImGuiCol_FrameBg));
    if (n > 0) {
        float cw = w / (float)n;
        int k = 0;
        while (k < n) {
            int j = k;
            while (j + 1 < n && cols[j + 1] == cols[k]) j++; // one rectangle per run
            if (cols[k] != 0)
                dl->AddRectFilled(ImVec2(p.x + k * cw, p.y), ImVec2(p.x + (j + 1) * cw, p.y + h), cols[k]);
            k = j + 1;
        }
    }
    ImGui::Dummy(ImVec2(w, h));
}

int vgui_plot_begin(const char* title, float height) {
    if (ImPlot::BeginPlot(title, ImVec2(-1, height))) {
        ImPlot::SetupAxes("t (s)", NULL, ImPlotAxisFlags_AutoFit, ImPlotAxisFlags_AutoFit);
        return 1;
    }
    return 0;
}
// plot with a FIXED x (time) window [x_min,x_max] — a scrolling strip chart you watch, rather
// than the whole-history autofit. y still autofits. x_max<=x_min falls back to x-autofit (full).
int vgui_plot_begin_x(const char* title, float height, double x_min, double x_max) {
    if (ImPlot::BeginPlot(title, ImVec2(-1, height))) {
        int xflags = (x_max > x_min) ? ImPlotAxisFlags_None : ImPlotAxisFlags_AutoFit;
        ImPlot::SetupAxes("t (s)", NULL, xflags, ImPlotAxisFlags_AutoFit);
        if (x_max > x_min) ImPlot::SetupAxisLimits(ImAxis_X1, x_min, x_max, ImPlotCond_Always);
        return 1;
    }
    return 0;
}
void vgui_plot_line(const char* name, const float* xs, const float* ys, int n) {
    ImPlot::PlotLine(name, xs, ys, n);
}
// plot with a fixed x-window AND up to 3 real y-axes (each auto-fitting to its own series, so
// signals of different scale keep real values in ONE view). Crosshairs are on. Bind a series
// to an axis with vgui_plot_line_axis; query the cursor with vgui_plot_is_hovered/_mouse_x.
int vgui_plot_begin2(const char* title, float height, double x_min, double x_max, int n_yaxes) {
    if (ImPlot::BeginPlot(title, ImVec2(-1, height), ImPlotFlags_Crosshairs)) {
        int xf = (x_max > x_min) ? ImPlotAxisFlags_None : ImPlotAxisFlags_AutoFit;
        ImPlot::SetupAxis(ImAxis_X1, "t (s)", xf);
        // Y flags are AutoFit and NEVER change from frame to frame — on purpose: SetupAxis only
        // overrides an axis's flags when the passed flags CHANGE (implot tracks PreviousFlags),
        // so the user's right-click menu state (untick Auto-Fit, Min/Max, end locks) persists
        // and the menu is the one owner of manual-axis state. Do not make these flags dynamic.
        // Colour each y-axis's tick labels to match the signal plotted on it. Series auto-take
        // colormap colours in plot order (item i -> colormap[i]) and signal i is bound to axis i,
        // so axis i uses colormap[i]. Push ImPlotCol_AxisText AROUND SetupAxis to style per-axis.
        ImPlot::PushStyleColor(ImPlotCol_AxisText, ImPlot::GetColormapColor(0));
        ImPlot::SetupAxis(ImAxis_Y1, NULL, ImPlotAxisFlags_AutoFit);
        ImPlot::PopStyleColor();
        if (n_yaxes >= 2) {
            ImPlot::PushStyleColor(ImPlotCol_AxisText, ImPlot::GetColormapColor(1));
            ImPlot::SetupAxis(ImAxis_Y2, NULL, ImPlotAxisFlags_AutoFit | ImPlotAxisFlags_Opposite);
            ImPlot::PopStyleColor();
        }
        if (n_yaxes >= 3) {
            ImPlot::PushStyleColor(ImPlotCol_AxisText, ImPlot::GetColormapColor(2));
            ImPlot::SetupAxis(ImAxis_Y3, NULL, ImPlotAxisFlags_AutoFit | ImPlotAxisFlags_Opposite);
            ImPlot::PopStyleColor();
        }
        if (x_max > x_min) ImPlot::SetupAxisLimits(ImAxis_X1, x_min, x_max, ImPlotCond_Always);
        return 1;
    }
    return 0;
}
void vgui_plot_line_axis(const char* name, const float* xs, const float* ys, int n, int axis) {
    int a = axis < 0 ? 0 : (axis > 2 ? 2 : axis);
    ImPlot::SetAxis((ImAxis)(ImAxis_Y1 + a));
    ImPlot::PlotLine(name, xs, ys, n);
}
int vgui_plot_is_hovered() { return ImPlot::IsPlotHovered() ? 1 : 0; }
double vgui_plot_mouse_x() { return ImPlot::GetPlotMousePos().x; }
// plot with a fixed x-window and FIXED y ranges [0, y_max] per axis (1 or 2), for a caller that
// knows its data's range: no auto-fit, so nothing lags or sticks to an old extent. Axis tick
// labels take the colour of the series plotted first on them, as in vgui_plot_begin2.
int vgui_plot_begin_lim(const char* title, float height, double x_min, double x_max, int n_yaxes, double y1_max, double y2_max) {
    if (!ImPlot::BeginPlot(title, ImVec2(-1, height))) return 0;
    ImPlot::SetupAxis(ImAxis_X1, "t (s)");
    ImPlot::SetupAxisLimits(ImAxis_X1, x_min, x_max, ImPlotCond_Always);
    ImPlot::PushStyleColor(ImPlotCol_AxisText, ImPlot::GetColormapColor(0));
    ImPlot::SetupAxis(ImAxis_Y1, NULL);
    ImPlot::PopStyleColor();
    ImPlot::SetupAxisLimits(ImAxis_Y1, 0, y1_max, ImPlotCond_Always);
    if (n_yaxes >= 2) {
        ImPlot::PushStyleColor(ImPlotCol_AxisText, ImPlot::GetColormapColor(1));
        ImPlot::SetupAxis(ImAxis_Y2, NULL, ImPlotAxisFlags_Opposite);
        ImPlot::PopStyleColor();
        ImPlot::SetupAxisLimits(ImAxis_Y2, 0, y2_max, ImPlotCond_Always);
    }
    return 1;
}
// vertical lines across the whole plot at each x: events on a time axis
void vgui_plot_vlines(const char* name, const float* xs, int n) {
    ImPlot::PlotInfLines(name, xs, n);
}
void vgui_plot_end() { ImPlot::EndPlot(); }

// selectable row/label; returns 1 the frame it is clicked.
int vgui_selectable(const char* label, int selected) {
    return ImGui::Selectable(label, selected != 0) ? 1 : 0;
}
// a selectable in a table's first column that highlights and takes clicks across the whole row
int vgui_selectable_row(const char* label, int selected) {
    return ImGui::Selectable(label, selected != 0, ImGuiSelectableFlags_SpanAllColumns) ? 1 : 0;
}

// tabs: pair vgui_tab_bar_begin with vgui_tab_bar_end only when it returned 1, and
// vgui_tab_item_begin with vgui_tab_item_end only when it returned 1 (ImGui's own rule).
// `select` makes that tab the selected one this frame.
int  vgui_tab_bar_begin(const char* id) { return ImGui::BeginTabBar(id) ? 1 : 0; }
void vgui_tab_bar_end() { ImGui::EndTabBar(); }
int  vgui_tab_item_begin(const char* label, int select) {
    return ImGui::BeginTabItem(label, nullptr, select ? ImGuiTabItemFlags_SetSelected : 0) ? 1 : 0;
}
void vgui_tab_item_end() { ImGui::EndTabItem(); }

// a modal confirmation: vgui_open_popup(id) once, then each frame vgui_begin_popup_modal(id) and,
// when it returned 1, vgui_end_popup. Centred on the main viewport, sized to its content.
void vgui_open_popup(const char* id) { ImGui::OpenPopup(id); }
int  vgui_begin_popup_modal(const char* title) {
    ImGui::SetNextWindowViewport(ImGui::GetMainViewport()->ID); // never an OS window of its own
    ImGui::SetNextWindowPos(ImGui::GetMainViewport()->GetCenter(), ImGuiCond_Appearing, ImVec2(0.5f, 0.5f));
    return ImGui::BeginPopupModal(title, nullptr, ImGuiWindowFlags_AlwaysAutoResize) ? 1 : 0;
}
void vgui_close_current_popup() { ImGui::CloseCurrentPopup(); }

// scrollable bordered child region of fixed pixel height (0 = fill). ALWAYS pair with
// vgui_child_end (imgui requires EndChild even when begin returns false/clipped).
// toggle_button: a button tinted with the active colour when `active` (activity bar).
// w<0 stretches to the content width.
int vgui_toggle_button(const char* label, int active, float w) {
    if (active) ImGui::PushStyleColor(ImGuiCol_Button, ImGui::GetStyleColorVec4(ImGuiCol_ButtonActive));
    bool c = ImGui::Button(label, ImVec2(w, 0.0f));
    if (active) ImGui::PopStyleColor();
    return c ? 1 : 0;
}
// fixed-size bordered child (for the activity bar). w/h <= 0 = fill that axis.
void vgui_child_wh(const char* id, float w, float h) {
    ImGui::BeginChild(id, ImVec2(w, h), ImGuiChildFlags_Borders);
}
void vgui_child_begin(const char* id, float height) {
    ImGui::BeginChild(id, ImVec2(0, height), ImGuiChildFlags_Borders);
}
// borderless child filling the remaining content region (the right pane next to the
// full-height activity bar: toolbar on top, dockspace below).
void vgui_child_fill(const char* id) { ImGui::BeginChild(id, ImVec2(0, 0), ImGuiChildFlags_None); }
void vgui_child_end() { ImGui::EndChild(); }

// single-line text input editing buf in place (caller owns a persistent NUL-terminated
// buffer of bufsize). Returns 1 the frame the text changed.
int vgui_input_text(const char* label, char* buf, int bufsize) {
    return ImGui::InputText(label, buf, (size_t)bufsize) ? 1 : 0;
}
// console-style input (the Shell panel): Enter submits (returns 1) and refocuses the field so
// the user keeps typing; Up/Down recall submitted lines (the imgui demo-console pattern --
// history must be edited INSIDE the InputText callback, so it lives here, not in V). One
// fixed-size history: the app has a single console.
#define CONSOLE_HIST 32
static char s_con_hist[CONSOLE_HIST][128];
static int  s_con_n = 0;    // lines stored (grows to CONSOLE_HIST, then the oldest is dropped)
static int  s_con_pos = -1; // -1 = editing a fresh line, else index into s_con_hist
static int console_cb(ImGuiInputTextCallbackData* d) {
    if (d->EventFlag != ImGuiInputTextFlags_CallbackHistory || s_con_n == 0) return 0;
    int prev = s_con_pos;
    if (d->EventKey == ImGuiKey_UpArrow) {
        if (s_con_pos == -1) s_con_pos = s_con_n - 1;
        else if (s_con_pos > 0) s_con_pos--;
    } else if (d->EventKey == ImGuiKey_DownArrow) {
        if (s_con_pos != -1 && ++s_con_pos >= s_con_n) s_con_pos = -1;
    }
    if (prev != s_con_pos) {
        d->DeleteChars(0, d->BufTextLen);
        d->InsertChars(0, s_con_pos == -1 ? "" : s_con_hist[s_con_pos]);
    }
    return 0;
}
int vgui_console_input(const char* label, char* buf, int bufsize) {
    bool enter = ImGui::InputText(label, buf, (size_t)bufsize,
        ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_CallbackHistory,
        console_cb, NULL);
    if (enter) {
        if (buf[0] && (s_con_n == 0 || strcmp(s_con_hist[s_con_n - 1], buf) != 0)) {
            if (s_con_n == CONSOLE_HIST) { // full: drop the oldest line
                memmove(s_con_hist[0], s_con_hist[1], sizeof(s_con_hist[0]) * (CONSOLE_HIST - 1));
                s_con_n--;
            }
            snprintf(s_con_hist[s_con_n++], sizeof(s_con_hist[0]), "%s", buf);
        }
        s_con_pos = -1;
        ImGui::SetKeyboardFocusHere(-1); // re-grab the field the user just submitted
    }
    return enter ? 1 : 0;
}
// read-only, SELECTABLE console text: an InputTextMultiline sized to its content, so the
// caller's own child does the scrolling (vgui_scroll_bottom keeps working) and the inner
// widget never grows a scrollbar. Native mouse selection + Ctrl+A / Ctrl+C for free.
// Transparent frame so it reads as plain console text, not a text box.
void vgui_console_text(const char* id, const char* text, int len, int nlines) {
    ImGui::PushStyleColor(ImGuiCol_FrameBg, ImVec4(0, 0, 0, 0));
    float h = ImGui::GetTextLineHeight() * (float)(nlines + 1)
            + ImGui::GetStyle().FramePadding.y * 2.0f;
    ImGui::InputTextMultiline(id, (char*)text, (size_t)len + 1, ImVec2(-FLT_MIN, h),
                              ImGuiInputTextFlags_ReadOnly);
    ImGui::PopStyleColor();
}
// EDITABLE multiline text — the project-file editor. Fixed capacity, because ImGui writes
// into the caller's buffer: the caller sizes it with headroom and is told when it is nearly
// full, rather than silently truncating what someone typed.
int vgui_text_edit(const char* id, char* buf, int cap, float h) {
    // NO AllowTabInput: the only caller edits YAML, and a literal tab is rejected outright by
    // the parser ("tabs are not supported for indentation") — so the shortcut guaranteed the
    // very error the editor reports. Tab keeps its normal focus behaviour.
    return ImGui::InputTextMultiline(id, buf, (size_t)cap, ImVec2(-FLT_MIN, h)) ? 1 : 0;
}
// vgui_text_edit_code: vgui_text_edit for a language where a tab is indentation (Lua, the
// Script panel's editor): Tab inserts one rather than moving focus.
int vgui_text_edit_code(const char* id, char* buf, int cap, float h) {
    return ImGui::InputTextMultiline(id, buf, (size_t)cap, ImVec2(-FLT_MIN, h), ImGuiInputTextFlags_AllowTabInput) ? 1 : 0;
}
// pin the current child's scroll to the bottom (call after emitting console output lines).
void vgui_scroll_bottom(void) { ImGui::SetScrollHereY(1.0f); }
// vgui_scroll_at_bottom: whether the current child is scrolled to (within a line of) its end —
// asked BEFORE new content is laid out, so it reports where the user left it last frame.
int vgui_scroll_at_bottom(void) {
    return (ImGui::GetScrollY() >= ImGui::GetScrollMaxY() - ImGui::GetTextLineHeight()) ? 1 : 0;
}

// numeric input editing *v in place (for signal values). Returns 1 when changed.
int vgui_input_double(const char* label, double* v) {
    return ImGui::InputDouble(label, v, 0.0, 0.0, "%.3f") ? 1 : 0;
}
int vgui_input_int(const char* label, int* v) {
    // step=0, step_fast=0 -> no +/- stepper buttons: they clutter every numeric field
    // (id / dlc / cycle / bit positions) and add nothing over typing the value.
    return ImGui::InputInt(label, v, 0, 0) ? 1 : 0;
}
// remaining content-region extent in the current window/child — pane-budget arithmetic for
// splitter clamps and fill-minus-N layouts.
float vgui_content_avail_w(void) { return ImGui::GetContentRegionAvail().x; }
float vgui_content_avail_h(void) { return ImGui::GetContentRegionAvail().y; }

int vgui_is_item_deactivated_after_edit(void) {
    return ImGui::IsItemDeactivatedAfterEdit() ? 1 : 0;
}

// draw_grip is how a drag bar is seen before it is hovered — a pane's splitter and the bar between
// panels docked in the main window alike: a hairline along the bar (a..b) and a grip at its middle,
// in the text colour half seen, so it reads on a panel and on the grey between panels in either
// theme. Both stay inside the bar: on a bar shorter than the grip, the grip is left out. Hovered or
// dragged, the bar's own highlight shows it instead.
static void draw_grip(ImDrawList* dl, ImVec2 a, ImVec2 b, bool horizontal) {
    const ImU32 line = ImGui::GetColorU32(ImGuiCol_Separator, 0.6f);
    const ImU32 knob = ImGui::GetColorU32(ImGuiCol_Text, 0.45f);
    const float len = horizontal ? b.x - a.x : b.y - a.y;
    const float t = ImMax(2.0f, ImFloor((horizontal ? b.y - a.y : b.x - a.x) / 2)); // the grip's thickness
    const float half = ImMin(ImGui::GetFontSize() * 1.25f, len * 0.5f - t);          // and half its length
    if (horizontal) {
        const float y = ImFloor((a.y + b.y) * 0.5f) + 0.5f, cx = (a.x + b.x) * 0.5f;
        dl->AddLine(ImVec2(a.x, y), ImVec2(b.x, y), line, 1.0f);
        if (half >= t)
            dl->AddRectFilled(ImVec2(cx - half, y - t / 2), ImVec2(cx + half, y + t / 2), knob, t / 2);
    } else {
        const float x = ImFloor((a.x + b.x) * 0.5f) + 0.5f, cy = (a.y + b.y) * 0.5f;
        dl->AddLine(ImVec2(x, a.y), ImVec2(x, b.y), line, 1.0f);
        if (half >= t)
            dl->AddRectFilled(ImVec2(x - t / 2, cy - half), ImVec2(x + t / 2, cy + half), knob, t / 2);
    }
}

// whether ImGui is showing n's bar itself: hovered (within its hover padding) or dragged. The id is
// the one DockNodeTreeUpdateSplitter gives it: "##Splitter" under the node's id, in its host window.
static bool dock_bar_hot(ImGuiDockNode* n) {
    ImGuiContext& g = *GImGui;
    const ImGuiID id = ImHashStr("##Splitter", 0, n->HostWindow->GetID((int)n->ID));
    return g.HoveredId == id || g.ActiveId == id;
}

// dock_grips draws a grip on every bar between two visible docked panels under `n`, into the
// window the dockspace draws its bars in. A floating window holding docked panels gets none: its
// host is drawn later in the frame, after this.
static void dock_grips(ImDrawList* dl, ImGuiDockNode* n) {
    if (n == nullptr || !n->IsSplitNode()) return;
    ImGuiDockNode* c0 = n->ChildNodes[0];
    ImGuiDockNode* c1 = n->ChildNodes[1];
    if (c0->IsVisible && c1->IsVisible) {
        const bool horizontal = n->SplitAxis == ImGuiAxis_Y; // stacked: a bar across
        const ImVec2 a = horizontal ? ImVec2(n->Pos.x, c0->Pos.y + c0->Size.y) : ImVec2(c0->Pos.x + c0->Size.x, n->Pos.y);
        const ImVec2 b = horizontal ? ImVec2(n->Pos.x + n->Size.x, c1->Pos.y) : ImVec2(c1->Pos.x, n->Pos.y + n->Size.y);
        const ImRect bar(a, b);
        if (bar.GetWidth() > 0.0f && bar.GetHeight() > 0.0f && !dock_bar_hot(n))
            draw_grip(dl, a, b, horizontal);
    }
    dock_grips(dl, c0);
    dock_grips(dl, c1);
}

// ONE splitter body for both axes. The guarantee "neither pane can be squeezed out" is a
// property of the WIDGET, not a discipline for call sites: max is floored at min here, because
// the first horizontal call site re-derived the sibling's clamp and dropped exactly that floor
// — a short pane then inverted the clamp, drove the stored size negative, and the caller's
// "<= 0 means default" seed reset the user's dragged height every frame.
static float splitter_axis(const char* id, float pos, float min_v, float max_v, bool horizontal) {
    if (max_v < min_v) max_v = min_v;
    ImGui::PushStyleColor(ImGuiCol_Button,        ImVec4(0,0,0,0));
    ImGui::PushStyleColor(ImGuiCol_ButtonHovered, ImGui::GetStyleColorVec4(ImGuiCol_SeparatorHovered));
    ImGui::PushStyleColor(ImGuiCol_ButtonActive,  ImGui::GetStyleColorVec4(ImGuiCol_SeparatorActive));
    const float grip = 6.0f;
    float span = horizontal ? ImGui::GetContentRegionAvail().x : ImGui::GetContentRegionAvail().y;
    if (span < 1.0f) span = 1.0f;
    ImGui::Button(id, horizontal ? ImVec2(span, grip) : ImVec2(grip, span));
    ImGui::PopStyleColor(3);
    const bool hot = ImGui::IsItemHovered() || ImGui::IsItemActive();
    if (hot)
        ImGui::SetMouseCursor(horizontal ? ImGuiMouseCursor_ResizeNS : ImGuiMouseCursor_ResizeEW);
    else
        draw_grip(ImGui::GetWindowDrawList(), ImGui::GetItemRectMin(), ImGui::GetItemRectMax(), horizontal);
    if (ImGui::IsItemActive())
        pos += horizontal ? ImGui::GetIO().MouseDelta.y : ImGui::GetIO().MouseDelta.x;
    if (pos < min_v) pos = min_v;
    if (pos > max_v) pos = max_v;
    return pos;
}

// A thin draggable divider between two side-by-side panes. Place it (with same_line) after the
// left child_end and before the right child. Drag it to grow/shrink the left pane; returns the
// new width, clamped to [min_w, max_w]. Its grip shows until it is hovered, then its highlight.
float vgui_splitter_v(const char* id, float w, float min_w, float max_w) {
    return splitter_axis(id, w, min_w, max_w, false);
}

// horizontal counterpart: a draggable divider between two stacked panes; returns the new
// height of the pane ABOVE it.
float vgui_splitter_h(const char* id, float h, float min_h, float max_h) {
    return splitter_axis(id, h, min_h, max_h, true);
}

// progress bar with an overlay label; frac is 0..1.
void vgui_progress(float frac, const char* overlay) {
    ImGui::ProgressBar(frac, ImVec2(-1.0f, 0.0f), overlay);
}
// float slider. Writes through v; returns 1 while the value is being changed. Pair with
// vgui_is_item_deactivated_after_edit to act once, on release, rather than per pixel of drag.
int vgui_slider_f(const char* label, float* v, float min_v, float max_v, const char* fmt) {
    return ImGui::SliderFloat(label, v, min_v, max_v, fmt) ? 1 : 0;
}
void vgui_set_next_item_width(float w) { ImGui::SetNextItemWidth(w); }
// advance the cursor horizontally on the current line (a left inset / spacer).
void vgui_indent_x(float w) { ImGui::SetCursorPosX(ImGui::GetCursorPosX() + w); }
// nudge the cursor down (small top gap).
void vgui_indent_y(float h) { ImGui::SetCursorPosY(ImGui::GetCursorPosY() + h); }
// scoped style overrides (e.g. tighter padding for the activity-bar buttons).
void vgui_push_frame_padding(float x, float y) { ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(x, y)); }
void vgui_push_window_padding(float x, float y) { ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(x, y)); }
void vgui_pop_style_var(int n) { ImGui::PopStyleVar(n); }
// dim what follows (alpha multiplied by `a`) without disabling it: still clickable, so a caller
// can answer a click with why it did nothing. Pop with vgui_pop_style_var(1).
void vgui_push_alpha(float a) { ImGui::PushStyleVar(ImGuiStyleVar_Alpha, ImGui::GetStyle().Alpha * a); }
// Fixed dark colours for the activity bar so it looks identical in light AND dark themes
// (VS Code keeps its activity bar dark regardless of the editor theme). Push before the
// child, pop after. Inactive buttons blend into the strip; the active one gets the accent.
void vgui_activity_style_push() {
    ImGui::PushStyleColor(ImGuiCol_ChildBg,       ImVec4(0x2b/255.f, 0x2b/255.f, 0x2b/255.f, 1.f));
    ImGui::PushStyleColor(ImGuiCol_Button,        ImVec4(0x2b/255.f, 0x2b/255.f, 0x2b/255.f, 0.f));
    ImGui::PushStyleColor(ImGuiCol_ButtonHovered, ImVec4(0x3a/255.f, 0x3a/255.f, 0x3a/255.f, 1.f));
    ImGui::PushStyleColor(ImGuiCol_ButtonActive,  ImVec4(0x09/255.f, 0x47/255.f, 0x71/255.f, 1.f));
    ImGui::PushStyleColor(ImGuiCol_Text,          ImVec4(0xcf/255.f, 0xcf/255.f, 0xcf/255.f, 1.f));
}
void vgui_activity_style_pop() { ImGui::PopStyleColor(5); }

// collapsible tree node (grouped trace rows). If open, render children then call tree_pop.
int  vgui_tree_node(const char* label) { return ImGui::TreeNode(label) ? 1 : 0; }
int  vgui_tree_node_open(const char* label) { return ImGui::TreeNodeEx(label, ImGuiTreeNodeFlags_DefaultOpen) ? 1 : 0; }
void vgui_tree_pop() { ImGui::TreePop(); }

// --- general DockBuilder (build an N-pane layout from V) ---
// vgui_dock_root resets the main dockspace and returns its node id (0 if a layout is
// already persisted, so the caller skips rebuilding). dir: 0=left 1=right 2=up 3=down.
unsigned int vgui_dock_root() {
    if (g_dockspace_id == 0) return 0;
    ImGuiDockNode* node = ImGui::DockBuilderGetNode(g_dockspace_id);
    if (node && node->IsSplitNode()) return 0;
    ImGui::DockBuilderRemoveNode(g_dockspace_id);
    ImGui::DockBuilderAddNode(g_dockspace_id, ImGuiDockNodeFlags_DockSpace);
    ImGui::DockBuilderSetNodeSize(g_dockspace_id, ImGui::GetMainViewport()->WorkSize);
    return g_dockspace_id;
}
unsigned int vgui_dock_split(unsigned int node, int dir, float ratio, unsigned int* remainder) {
    ImGuiID rem;
    ImGuiID a = ImGui::DockBuilderSplitNode(node, (ImGuiDir)dir, ratio, NULL, &rem);
    if (remainder) *remainder = rem;
    return a;
}
void vgui_dock_window(const char* name, unsigned int node) { ImGui::DockBuilderDockWindow(name, node); }
void vgui_dock_finish(unsigned int root) { ImGui::DockBuilderFinish(root); }

// vgui_dock_reset throws the persisted dock layout away; the caller's next dock_root()
// rebuilds the default. Just the RemoveNode: the first version also Add'd and sized a fresh
// node, which dock_root deletes and redoes unread — a fourth copy of that triple, kept in
// sync with the other three by nothing. Windows the layout builder does not name pop out
// floating (their dock ref is cleared); that is what "reset to the DEFAULT layout" means.
void vgui_dock_reset() {
    if (g_dockspace_id == 0) return;
    ImGui::DockBuilderRemoveNode(g_dockspace_id);
}

// Returns 1 if the window is visible (active tab / not collapsed). Callers must skip the
// content when it returns 0 but ALWAYS call vgui_end (imgui pairs Begin/End unconditionally).
int vgui_begin(const char* title) { return ImGui::Begin(title) ? 1 : 0; }
// begin with a close [X] in the title bar. *p_open (1/0) is updated when the user clicks it.
int vgui_begin_closable(const char* title, int* p_open) {
    bool open = *p_open != 0;
    bool vis = ImGui::Begin(title, &open);
    *p_open = open ? 1 : 0;
    return vis ? 1 : 0;
}
// vgui_begin_dialog: vgui_begin_closable for a DIALOG -- a picker, a discovery, an editor of
// something other than the measurement -- which must not be docked: dropped into the dock as
// a tab it outlives the moment it was opened for, and a picker docked beside the trace is a
// mistake nobody made on purpose (#306).
int vgui_begin_dialog(const char* title, int* p_open) {
    bool open = *p_open != 0;
    bool vis = ImGui::Begin(title, &open, ImGuiWindowFlags_NoDocking);
    *p_open = open ? 1 : 0;
    return vis ? 1 : 0;
}
// vgui_pin_next_window_within: the NEXT window CANNOT LEAVE THE MAIN WINDOW, as VS Code's
// dialogs cannot (ours since the single-click revisit of #270; every vgui_begin_dialog since
// the same review). Called before the dialog's Begin. Two things keep it there. It is PINNED
// to the main viewport, so ImGui never gives it an OS window of its own when it is dragged
// past the edge -- multi-viewport is on, and every other floating window becomes one out
// there -- and its position is CLAMPED to the viewport's work area, since ImGui's own clamp
// keeps only a corner visible (DisplayWindowPadding), whereas a drag past the edge should park
// it at the edge. The clamp is asked BEFORE Begin, from the size the window had last frame:
// clamped after Begin, the title bar would draw where the mouse put it and the body where the
// clamp did, for every frame of a drag past the edge. The FIRST frame of a session has no
// window to read, so it is not clamped: a position imgui.ini remembers from a session where
// the picker floated on another monitor draws it off-screen -- clipped, invisible -- for that
// one frame, and the second frame parks it. Its size is bounded by the work area first, or a
// window wider than the main window could satisfy neither edge; the same bound is what a
// main-window resize shrinks it by.
void vgui_pin_next_window_within(const char* title) {
    ImGuiViewport* vp = ImGui::GetMainViewport();
    ImGui::SetNextWindowViewport(vp->ID);
    ImGui::SetNextWindowSizeConstraints(ImVec2(0.0f, 0.0f), vp->WorkSize);
    if (ImGuiWindow* w = ImGui::FindWindowByName(title)) {
        float hx = vp->WorkPos.x + vp->WorkSize.x - w->Size.x;
        float hy = vp->WorkPos.y + vp->WorkSize.y - w->Size.y;
        if (hx < vp->WorkPos.x) hx = vp->WorkPos.x; // larger than the area: pin the near edge
        if (hy < vp->WorkPos.y) hy = vp->WorkPos.y;
        ImVec2 want(w->Pos.x < vp->WorkPos.x ? vp->WorkPos.x : (w->Pos.x > hx ? hx : w->Pos.x),
                    w->Pos.y < vp->WorkPos.y ? vp->WorkPos.y : (w->Pos.y > hy ? hy : w->Pos.y));
        if (want.x != w->Pos.x || want.y != w->Pos.y) ImGui::SetNextWindowPos(want, ImGuiCond_Always);
    }
}
void vgui_end() { ImGui::End(); }
// set_item_tooltip attaches a hover tooltip to the PREVIOUS item (call right after it).
void vgui_set_item_tooltip(const char* text) {
    if (ImGui::IsItemHovered(ImGuiHoveredFlags_ForTooltip)) ImGui::SetTooltip("%s", text);
}
// help_marker draws a dim "(?)" that shows `text` (wrapped) on hover — inline field help.
void vgui_help_marker(const char* text) {
    ImGui::TextDisabled("(?)");
    if (ImGui::IsItemHovered(ImGuiHoveredFlags_ForTooltip)) {
        ImGui::BeginTooltip();
        ImGui::PushTextWrapPos(ImGui::GetFontSize() * 30.0f);
        ImGui::TextUnformatted(text);
        ImGui::PopTextWrapPos();
        ImGui::EndTooltip();
    }
}
void vgui_text(const char* s) { ImGui::TextUnformatted(s); }
void vgui_text_dim(const char* s) { ImGui::TextDisabled("%s", s); }
// coloured text wrapped at the window's right edge.
void vgui_text_colored_wrapped(int r, int g, int b, const char* s) {
    ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(r/255.f, g/255.f, b/255.f, 1.f));
    ImGui::TextWrapped("%s", s);
    ImGui::PopStyleColor();
}
// the width `s` takes in the current font, in px.
float vgui_text_w(const char* s) { return ImGui::CalcTextSize(s).x; }
// the width a button labelled `s` takes: its text and the frame padding either side.
float vgui_button_w(const char* s) { return ImGui::CalcTextSize(s, NULL, true).x + 2.0f * ImGui::GetStyle().FramePadding.x; }
// the padding a table cell adds either side of its content.
float vgui_cell_pad_w(void) { return 2.0f * ImGui::GetStyle().CellPadding.x; }
// dim text wrapped at the window's right edge, for a sentence longer than the dialog is wide.
void vgui_text_dim_wrapped(const char* s) {
    ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyle().Colors[ImGuiCol_TextDisabled]);
    ImGui::TextWrapped("%s", s);
    ImGui::PopStyleColor();
}
// vgui_text_wrapped: text wrapped at the region's edge, every line from where the first began.
void vgui_text_wrapped(const char* s) { ImGui::TextWrapped("%s", s); }
// --- a canvas: an area of the window drawn on in screen coordinates, taking the mouse ---
// vgui_canvas reserves w x h at the cursor; out: its top-left on screen (0, 1), the mouse (2, 3),
// hovered (4), pressed — the left button went down over it this frame, where the mouse is (5),
// active — held since a press on it (6), the wheel this frame (7), Ctrl held (8), and how far the
// mouse moved since the last frame (9, 10).
void vgui_canvas(const char* id, float w, float h, float* out) {
    ImVec2 p = ImGui::GetCursorScreenPos();
    ImGui::InvisibleButton(id, ImVec2(w > 1.0f ? w : 1.0f, h > 1.0f ? h : 1.0f));
    const ImGuiIO& io = ImGui::GetIO();
    out[0] = p.x; out[1] = p.y; out[2] = io.MousePos.x; out[3] = io.MousePos.y;
    out[4] = ImGui::IsItemHovered() ? 1.0f : 0.0f;
    out[5] = ImGui::IsItemClicked(ImGuiMouseButton_Left) ? 1.0f : 0.0f;
    out[6] = ImGui::IsItemActive() ? 1.0f : 0.0f;
    out[7] = io.MouseWheel;
    out[8] = io.KeyCtrl ? 1.0f : 0.0f;
    out[9] = io.MouseDelta.x; out[10] = io.MouseDelta.y;
}
// vgui_dl_text_sized: text at `size` px in the current font, crisp at any size (1.92 bakes each).
void vgui_dl_text_sized(float x, float y, float size, unsigned int col, const char* s) {
    ImGui::GetWindowDrawList()->AddText(ImGui::GetFont(), size, ImVec2(x, y), col, s);
}
// vgui_text_w_at: the width of `s` at `size` px in the current font.
float vgui_text_w_at(const char* s, float size) {
    return ImGui::GetFont()->CalcTextSizeA(size, FLT_MAX, 0.0f, s).x;
}
// vgui_view_insets: what a scrolling child takes from its size before its content: its padding
// (x, y) and the width of a scrollbar (2).
void vgui_view_insets(float* out) {
    const ImGuiStyle& st = ImGui::GetStyle();
    out[0] = st.WindowPadding.x; out[1] = st.WindowPadding.y; out[2] = st.ScrollbarSize;
}
// vgui_set_cursor: the mouse cursor this frame — 0 the arrow, 1 a hand, 2 the four-way move.
void vgui_set_cursor(int which) {
    ImGui::SetMouseCursor(which == 1 ? ImGuiMouseCursor_Hand
                          : which == 2 ? ImGuiMouseCursor_ResizeAll : ImGuiMouseCursor_Arrow);
}
void vgui_dl_line(float x0, float y0, float x1, float y1, unsigned int col, float thick) {
    ImGui::GetWindowDrawList()->AddLine(ImVec2(x0, y0), ImVec2(x1, y1), col, thick);
}
void vgui_dl_rect(float x0, float y0, float x1, float y1, unsigned int col, float rounding, float thick) {
    ImGui::GetWindowDrawList()->AddRect(ImVec2(x0, y0), ImVec2(x1, y1), col, rounding, thick);
}
void vgui_dl_rect_filled(float x0, float y0, float x1, float y1, unsigned int col, float rounding) {
    ImGui::GetWindowDrawList()->AddRectFilled(ImVec2(x0, y0), ImVec2(x1, y1), col, rounding);
}
void vgui_dl_circle_filled(float x, float y, float r, unsigned int col) {
    ImGui::GetWindowDrawList()->AddCircleFilled(ImVec2(x, y), r, col);
}
void vgui_dl_text(float x, float y, unsigned int col, const char* s) {
    ImGui::GetWindowDrawList()->AddText(ImVec2(x, y), col, s);
}
// vgui_tooltip: a tooltip by the mouse this frame, `s` as it is (lines split at \n).
void vgui_tooltip(const char* s) { ImGui::SetTooltip("%s", s); }
// vgui_text_h: the height of a line of text in the current font, no spacing.
float vgui_text_h(void) { return ImGui::GetTextLineHeight(); }
// vgui_style_color: a colour of the current theme, by vgui's own numbering (vgui.v's Tone).
unsigned int vgui_style_color(int which) {
    ImGuiCol c;
    switch (which) {
    case 0: c = ImGuiCol_Text; break;
    case 1: c = ImGuiCol_TextDisabled; break;
    case 2: c = ImGuiCol_FrameBg; break;
    case 3: c = ImGuiCol_FrameBgHovered; break;
    case 4: c = ImGuiCol_Header; break;
    case 5: c = ImGuiCol_Border; break;
    case 6: c = ImGuiCol_CheckMark; break;
    default: c = ImGuiCol_Text; break;
    }
    return ImGui::GetColorU32(c);
}
// vgui_child_view: a bordered child as wide as the region and `h` tall, scrolling both ways over
// content of `cw` x `ch` (stated, so a change of size clamps the scroll this frame rather than
// the next), scrolled to (sx, sy) first where sx >= 0. out: its scroll (0, 1) and the size of
// what it shows of the content, inside its padding and scrollbars (2, 3).
void vgui_child_view(const char* id, float h, float cw, float ch, float sx, float sy, float* out) {
    ImGui::SetNextWindowContentSize(ImVec2(cw, ch));
    if (sx >= 0.0f) ImGui::SetNextWindowScroll(ImVec2(sx, sy));
    ImGui::BeginChild(id, ImVec2(0, h), ImGuiChildFlags_Borders, ImGuiWindowFlags_HorizontalScrollbar);
    ImGuiWindow* w = ImGui::GetCurrentWindow();
    const ImGuiStyle& st = ImGui::GetStyle();
    out[0] = ImGui::GetScrollX(); out[1] = ImGui::GetScrollY();
    out[2] = w->InnerRect.GetWidth() - 2.0f * st.WindowPadding.x;
    out[3] = w->InnerRect.GetHeight() - 2.0f * st.WindowPadding.y;
}
int  vgui_button(const char* label) { return ImGui::Button(label) ? 1 : 0; }
// a prominent coloured button at an explicit size (for the Start/Stop primary action).
// r,g,b are 0-255; w/h are pixels (0 = auto for that axis).
int vgui_button_big(const char* label, int r, int g, int b, float w, float h) {
    ImVec4 base(r / 255.f, g / 255.f, b / 255.f, 1.f);
    ImVec4 hov(base.x * 1.18f, base.y * 1.18f, base.z * 1.18f, 1.f);
    ImVec4 act(base.x * 0.85f, base.y * 0.85f, base.z * 0.85f, 1.f);
    ImGui::PushStyleColor(ImGuiCol_Button, base);
    ImGui::PushStyleColor(ImGuiCol_ButtonHovered, hov);
    ImGui::PushStyleColor(ImGuiCol_ButtonActive, act);
    ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(1.f, 1.f, 1.f, 1.f));
    bool c = ImGui::Button(label, ImVec2(w, h));
    ImGui::PopStyleColor(4);
    return c ? 1 : 0;
}
// vgui_theme_icon is the theme switch: a square of `side` px drawn as the theme a click
// switches TO — a sun while dark, a crescent moon while light — in the text colour, with a
// button background only while hovered. Drawn, not a glyph, so no font has to carry one.
int vgui_theme_icon(int dark, float side) {
    bool clicked = ImGui::InvisibleButton("##theme_icon", ImVec2(side, side));
    ImVec2 a = ImGui::GetItemRectMin(), b = ImGui::GetItemRectMax();
    ImDrawList* dl = ImGui::GetWindowDrawList();
    if (ImGui::IsItemHovered())
        dl->AddRectFilled(a, b, ImGui::GetColorU32(ImGui::IsItemActive() ? ImGuiCol_ButtonActive
            : ImGuiCol_ButtonHovered), ImGui::GetStyle().FrameRounding);
    const ImU32 col = ImGui::GetColorU32(ImGuiCol_Text);
    const ImVec2 c((a.x + b.x) * 0.5f, (a.y + b.y) * 0.5f);
    const float r = side * 0.32f;
    const float pi = 3.14159265f;
    if (dark) {
        // sun: a disc and eight rays
        dl->AddCircleFilled(c, r * 0.48f, col);
        const float th = side * 0.06f > 1.5f ? side * 0.06f : 1.5f;
        for (int i = 0; i < 8; i++) {
            const float t = i * pi / 4.0f;
            dl->AddLine(ImVec2(c.x + cosf(t) * r * 0.72f, c.y + sinf(t) * r * 0.72f),
                ImVec2(c.x + cosf(t) * r, c.y + sinf(t) * r), col, th);
        }
    } else {
        // crescent: the disc less an equal disc offset towards the upper right — the outer
        // arc the long way round between the two intersections, then the inner arc back
        const float R = r * 0.9f, d = R * 0.6f, u = -pi / 4.0f;
        const float al = acosf(d / (2.0f * R));
        const ImVec2 ic(c.x + cosf(u) * d, c.y + sinf(u) * d);
        // built point by point: the arcs meet at the intersections, and a point given twice
        // there is a zero-length edge the concave fill does not survive
        ImVec2 pts[48];
        int n = 0;
        for (int i = 0; i <= 31; i++) {
            const float t = u + al + (2.0f * pi - 2.0f * al) * i / 31.0f;
            pts[n++] = ImVec2(c.x + cosf(t) * R, c.y + sinf(t) * R);
        }
        for (int i = 1; i < 16; i++) {
            const float t = u + pi + al - 2.0f * al * i / 16.0f;
            pts[n++] = ImVec2(ic.x + cosf(t) * R, ic.y + sinf(t) * R);
        }
        dl->AddConcavePolyFilled(pts, n, col);
    }
    return clicked ? 1 : 0;
}
void vgui_same_line() { ImGui::SameLine(); }
// the next item on this line, starting at `x` from the window's left edge (a column).
void vgui_same_line_at(float x) { ImGui::SameLine(x); }
// lower the next text to a framed widget's baseline, so a label lines up with its input.
void vgui_align_text_to_frame_padding() { ImGui::AlignTextToFramePadding(); }
void vgui_separator_text(const char* s) { ImGui::SeparatorText(s); }
int  vgui_table_begin(const char* id, int cols) {
    // no RowBg (no zebra striping) — borders + scroll + resizable columns only.
    return ImGui::BeginTable(id, cols,
        ImGuiTableFlags_Borders|ImGuiTableFlags_ScrollY|ImGuiTableFlags_Resizable) ? 1 : 0;
}
// vgui_table_begin_wide: vgui_table_begin that scrolls sideways once the region is narrower than
// `min_w` — its stretch columns fill the region when it is wider, and keep `min_w` between them
// when it is not, rather than being squeezed to nothing beside the fixed ones.
int  vgui_table_begin_wide(const char* id, int cols, float min_w) {
    float avail = ImGui::GetContentRegionAvail().x;
    return ImGui::BeginTable(id, cols,
        ImGuiTableFlags_Borders|ImGuiTableFlags_ScrollY|ImGuiTableFlags_ScrollX|ImGuiTableFlags_Resizable,
        ImVec2(0, 0), avail > min_w ? avail : min_w) ? 1 : 0;
}
// vgui_table_begin_flat: a table sized to its rows, with NO scrolling of its own -- the window
// or child around it scrolls. The plain vgui_table_begin cannot do that: its ScrollY flag with
// no outer height makes ImGui size the table to everything LEFT in the window (CalcItemSize
// with a zero height takes the remaining region), so a table followed by anything pushed that
// sibling below the visible area -- the System panel's id allocation under its matrix (#270).
int  vgui_table_begin_flat(const char* id, int cols) {
    return ImGui::BeginTable(id, cols, ImGuiTableFlags_Borders|ImGuiTableFlags_Resizable) ? 1 : 0;
}
// vgui_table_cell_dim: the next cell, dim text -- vgui_table_cell's twin for a row that is
// listed but not offered.
void vgui_table_cell_dim(const char* s) {
    ImGui::TableNextColumn();
    ImGui::TextDisabled("%s", s);
}
// tree node inside a table cell (spans all columns for the click/arrow). Returns open.
int vgui_tree_node_table(const char* label) {
    return ImGui::TreeNodeEx(label, ImGuiTreeNodeFlags_SpanAllColumns) ? 1 : 0;
}
// true the frame the last-submitted item was clicked (for row selection).
int vgui_is_item_clicked() { return ImGui::IsItemClicked() ? 1 : 0; }
int vgui_is_item_clicked_right() { return ImGui::IsItemClicked(ImGuiMouseButton_Right) ? 1 : 0; }
void vgui_table_col(const char* c) { ImGui::TableSetupColumn(c); }
void vgui_table_headers() { ImGui::TableHeadersRow(); }
void vgui_table_row() { ImGui::TableNextRow(); }
void vgui_table_cell(const char* s) { ImGui::TableNextColumn(); ImGui::TextUnformatted(s); }
void vgui_table_next_col() { ImGui::TableNextColumn(); } // advance without text (arbitrary widget)
// setup a column with a fixed pixel width (width > 0) or stretch (width <= 0).
void vgui_table_setup_col(const char* name, float width) {
    ImGui::TableSetupColumn(name, width > 0.0f ? ImGuiTableColumnFlags_WidthFixed
                                               : ImGuiTableColumnFlags_WidthStretch, width);
}
void vgui_table_freeze_top() { ImGui::TableSetupScrollFreeze(0, 1); } // header stays on scroll
void vgui_table_end() { ImGui::EndTable(); }
float vgui_fps() { return ImGui::GetIO().Framerate; }

// vgui_combo draws a dropdown of `n` items and returns the selected index (== current if the
// user didn't pick a different one this frame). preview shows the current selection when closed.
int vgui_combo(const char* label, const char** items, int n, int current) {
    int sel = current;
    const char* preview = (current >= 0 && current < n) ? items[current] : "";
    if (ImGui::BeginCombo(label, preview)) {
        for (int i = 0; i < n; i++) {
            bool is_sel = (i == current);
            if (ImGui::Selectable(items[i], is_sel)) sel = i;
            if (is_sel) ImGui::SetItemDefaultFocus();
        }
        ImGui::EndCombo();
    }
    return sel;
}

// vgui_combo_grouped is vgui_combo with a heading over each run of items sharing `groups[i]`
// (contiguous: the caller orders them) and `preview` shown closed. Each item is its own ID, since
// one name may appear under two headings.
int vgui_combo_grouped(const char* label, const char* preview, const char** items,
                       const char** groups, int n, int current) {
    int sel = current;
    if (ImGui::BeginCombo(label, preview)) {
        const char* last = nullptr;
        for (int i = 0; i < n; i++) {
            if (last == nullptr || strcmp(groups[i], last) != 0) {
                ImGui::SeparatorText(groups[i]);
                last = groups[i];
            }
            bool is_sel = (i == current);
            ImGui::PushID(i);
            if (ImGui::Selectable(items[i], is_sel)) sel = i;
            ImGui::PopID();
            if (is_sel) ImGui::SetItemDefaultFocus();
        }
        ImGui::EndCombo();
    }
    return sel;
}

// true while a text field is focused / imgui wants the keyboard — callers use this to suppress
// their own single-key shortcuts so typing in an input box doesn't trigger them.
int vgui_want_text_input() { return ImGui::GetIO().WantTextInput ? 1 : 0; }
// Is any widget holding the keyboard right now? WantTextInput is set only for EDITABLE inputs
// (imgui_widgets.cpp gates it on !is_readonly), so a read-only console the user has clicked
// into -- which owns ActiveId, and Ctrl+A / Ctrl+C -- does not raise it. Callers that must not
// steal keys from a focused widget need this one as well.
int vgui_any_item_active() { return ImGui::IsAnyItemActive() ? 1 : 0; }
// vgui_key_ctrl reports whether a Ctrl key (either side; Cmd on macOS is NOT folded in — ImGui
// keeps that as KeySuper) is held this frame — the modifier half of a Ctrl+<letter> chord, the
// letter half being vgui_key_pressed.
int vgui_key_ctrl() { return ImGui::GetIO().KeyCtrl ? 1 : 0; }
// vgui_key_ctrl_only: Ctrl held and NO other modifier — what a Ctrl+<letter> chord means. On
// Windows layouts AltGr arrives as Ctrl+Alt, so "Ctrl is down" alone would make AltGr+S, a
// character on those layouts, into Save.
int vgui_key_ctrl_only() {
    const ImGuiIO& io = ImGui::GetIO();
    return (io.KeyCtrl && !io.KeyAlt && !io.KeyShift && !io.KeySuper) ? 1 : 0;
}

// vgui_key_pressed reports whether the printable key `ch` (A-Z / a-z / 0-9) went down THIS frame
// (no auto-repeat). Used for generator hotkeys. Returns 0 for anything it can't map.
int vgui_key_pressed(int ch) {
    ImGuiKey k = ImGuiKey_None;
    if (ch >= 'a' && ch <= 'z')      k = (ImGuiKey)(ImGuiKey_A + (ch - 'a'));
    else if (ch >= 'A' && ch <= 'Z') k = (ImGuiKey)(ImGuiKey_A + (ch - 'A'));
    else if (ch >= '0' && ch <= '9') k = (ImGuiKey)(ImGuiKey_0 + (ch - '0'));
    else return 0;
    return ImGui::IsKeyPressed(k, false) ? 1 : 0;
}

// vgui_is_item_double_clicked: the last-submitted item was double-clicked (left button) this
// frame. ImGui has no per-item double-click query -- IsItemClicked answers the first click of a
// pair too -- so this pairs the hover test with the mouse's double-click state, the way ImGui's
// own examples do. A list that ENTERS on a single click sends a hand that double-clicks (every
// native picker) into the next folder's listing, where the second click lands on whatever row
// is under the mouse (#270).
int vgui_is_item_double_clicked() {
    return (ImGui::IsItemHovered() && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left)) ? 1 : 0;
}
// vgui_mouse_press_count: how many presses the left button's CURRENT burst has made, on the
// frame it went down -- 1 for a lone click, 2 for a double -- and 0 on every other frame. A
// burst is what ImGui says it is: presses within MouseDoubleClickTime and MouseDoubleClickMaxDist
// of the last. A selectable fires on the RELEASE, where IsMouseDoubleClicked (the press frame
// only) is already false, so a list that must tell the second click of a double from a click
// of its own keeps the last count it was told (pickrule.Burst) rather than asking per frame.
int vgui_mouse_press_count() {
    return ImGui::GetMouseClickedCount(ImGuiMouseButton_Left);
}
// vgui_key_enter_pressed: Enter or keypad Enter went down THIS frame (no auto-repeat). The
// caller decides whether a focused text field owns it (vgui_any_item_active).
int vgui_key_enter_pressed() {
    return (ImGui::IsKeyPressed(ImGuiKey_Enter, false) || ImGui::IsKeyPressed(ImGuiKey_KeypadEnter, false)) ? 1 : 0;
}

// vgui_line_height / vgui_frame_height: one text line, one widget row, each WITH the spacing
// below it. What a caller needs to reserve room for N lines or N button rows beneath a child
// it is about to size -- a hand-typed 18*scale drifts from the font the moment the style does.
float vgui_line_height()  { return ImGui::GetTextLineHeightWithSpacing(); }
float vgui_frame_height() { return ImGui::GetFrameHeightWithSpacing(); }

// vgui_input_text_enter: a single-line field that reports 1 on the frame ENTER submits it (and
// only then), leaving the text as typed. What a path field wants -- vgui_input_text reports
// every keystroke, and "deactivated after edit" fires on any loss of focus (Tab, a click on a
// row), which would navigate under a click aimed at the list (#270). The head of
// vgui_console_input, without the history and the refocus.
int vgui_input_text_enter(const char* label, char* buf, int bufsize) {
    return ImGui::InputText(label, buf, (size_t)bufsize, ImGuiInputTextFlags_EnterReturnsTrue) ? 1 : 0;
}
// vgui_window_focused: the current window, or one of its children, has keyboard focus. A key
// read with IsKeyPressed is global; a window that acts on Enter asks this first, or Enter
// pressed anywhere in the app lands in it.
int vgui_window_focused() {
    return ImGui::IsWindowFocused(ImGuiFocusedFlags_RootAndChildWindows) ? 1 : 0;
}

// snap_to_edge magnetically pulls a marker time `t` to the nearest bar edge (start or end) when
// it's within `px` screen pixels — so measurements land on exact interval boundaries. Returns `t`
// unchanged when nothing is close (free positioning away from edges). Must run inside a plot.
static double snap_to_edge(double t, const VBar* bars, int n_bars, double px) {
    double best = t, best_px = px;
    float tx = ImPlot::PlotToPixels(t, 0.0).x;
    for (int k = 0; k < n_bars; k++) {
        double edges[2] = { (double)bars[k].t0, (double)(bars[k].t0 + bars[k].dur) };
        for (int e = 0; e < 2; e++) {
            double dpx = fabs(ImPlot::PlotToPixels(edges[e], 0.0).x - tx);
            if (dpx < best_px) { best_px = dpx; best = edges[e]; }
        }
    }
    return best;
}

// vgui_swimlane draws a handler/task gantt as an ImPlot plot: X = time (µs), Y = lanes.
// ImPlot gives native pan (drag), zoom (scroll/box), and a time axis for free — replacing
// the hand-rolled zoom buttons + scrollbar. Bars are drawn into the plot's draw list in
// pixel space via PlotToPixels, so they track pan/zoom exactly. `refit` puts the time axis back
// over the whole span (a new dump); otherwise it keeps what the operator panned and zoomed to.
// Returns 1 when the plot was drawn (and a refit applied), 0 when ImGui clipped it away.
int vgui_swimlane(const char* plot_id, int n_lanes, const char** lane_labels,
                   const VBar* bars, int n_bars,
                   const VLink* links, int n_links, float full_span_us,
                   double* cursor_a, double* cursor_b, int refit) {
    // Crosshairs: ImPlot draws the follow-the-mouse crosshair; we add a time tag + hover tooltip
    // and two draggable A/B measurement lines below (all in data space, so pan/zoom-correct).
    ImPlotFlags pf = ImPlotFlags_NoLegend | ImPlotFlags_NoMouseText | ImPlotFlags_Crosshairs;
    // Every lane one height whatever the count: the plot's padding and the time axis' tick labels
    // and title come on top, measured from the style and font (a fixed allowance was less than they
    // take, and squeezed a plot of few lanes).
    const ImPlotStyle& ps = ImPlot::GetStyle();
    float lane_h = ImGui::GetTextLineHeight() * 1.6f; // a label and a margin; the bars take 76% of it
    float deco = 2.0f * (ps.PlotPadding.y + ImGui::GetTextLineHeight() + ps.LabelPadding.y) + 2.0f;
    if (ImPlot::BeginPlot(plot_id, ImVec2(-1, n_lanes * lane_h + deco), pf)) {
        // X axis in milliseconds (values are µs, scaled by 1e-3 for tick labels via format)
        ImPlot::SetupAxes("time (us)", nullptr,
            ImPlotAxisFlags_None,
            // lane 0 at top; Lock so pan/zoom act on TIME (x) only, never the lanes (y)
            ImPlotAxisFlags_NoGridLines | ImPlotAxisFlags_Invert | ImPlotAxisFlags_Lock);
        // the lanes every frame and the time axis at each refit: set Once, both would stay the
        // first dump's, and a dump with fewer lanes is squeezed into the top of its plot
        ImPlot::SetupAxisLimits(ImAxis_X1, 0, full_span_us, refit ? ImPlotCond_Always : ImPlotCond_Once);
        ImPlot::SetupAxisLimits(ImAxis_Y1, n_lanes, 0, ImPlotCond_Always); // locked: always the lanes drawn
        ImPlot::SetupAxisFormat(ImAxis_X1, "%.0f");
        // lane tick labels
        static ImVector<double> ticks; // ImPlot copies ticks and labels as they are set up
        ticks.resize(n_lanes);
        for (int i=0;i<n_lanes;i++) ticks[i]=i+0.5;
        ImPlot::SetupAxisTicks(ImAxis_Y1, ticks.Data, n_lanes, lane_labels);

        ImDrawList* dl = ImPlot::GetPlotDrawList();
        // faint lane bands
        for (int i=0;i<n_lanes;i++){
            if (i%2) {
                ImVec2 a = ImPlot::PlotToPixels(0.0, (double)i);
                ImVec2 b = ImPlot::PlotToPixels((double)full_span_us, (double)(i+1));
                dl->AddRectFilled(a, b, IM_COL32(255,255,255,10));
            }
        }
        ImPlot::PushPlotClipRect();
        for (int k=0;k<n_bars;k++){
            const VBar& bar = bars[k];
            /* style 1 = READY (preempted, waiting for the CPU): thin + dim, so the wait is
             * visible without reading as execution. style 0 = running. */
            float ytop = bar.style == 1 ? 0.40f : 0.12f;
            float ybot = bar.style == 1 ? 0.60f : 0.88f;
            ImVec2 p0 = ImPlot::PlotToPixels((double)bar.t0, (double)bar.lane + ytop);
            ImVec2 p1 = ImPlot::PlotToPixels((double)(bar.t0+bar.dur), (double)bar.lane + ybot);
            if (p1.x < p0.x + 1) p1.x = p0.x + 1; // 1px floor
            unsigned int col = bar.style == 1 ? (bar.color & 0x00FFFFFFu) | 0x50000000u : bar.color;
            dl->AddRectFilled(p0, p1, col, 1.5f);
            if (bar.warn) dl->AddRect(p0, p1, IM_COL32(233,60,60,255), 1.5f, 1.5f); // rounding, thickness
            if (bar.preempted && (p1.x - p0.x) >= 3) {
                /* Preemption is an EVENT at the slice's END, not a state of the slice: the thread
                 * ran solidly and was then cut. Hatching the whole body read as "spent the slice
                 * being preempted" (while its FB drew solid above). Mark the CUT instead: a short
                 * torn-edge hatch on the trailing sliver + a bright edge line where it happened. */
                float tail = p1.x - p0.x;
                if (tail > 10.0f) tail = 10.0f;
                for (float hx = p1.x - tail + 3; hx < p1.x; hx += 4)
                    dl->AddLine(ImVec2(hx, p0.y), ImVec2(hx - (p1.y - p0.y) * 0.6f, p1.y), IM_COL32(255,255,255,170), 1.0f);
                dl->AddLine(ImVec2(p1.x, p0.y), ImVec2(p1.x, p1.y), IM_COL32(255,255,255,220), 1.5f);
            }
        }
        /* preemption cut-links: a thin vertical connector at the cut instant, from the victim's
         * lane to the preemptor's — preemption is a RELATION (who took the CPU from whom), and a
         * mark on the victim alone reads as if the victim did something. Dot = the preemptor. */
        for (int k = 0; k < n_links; k++) {
            const VLink& ln = links[k];
            ImVec2 a = ImPlot::PlotToPixels((double)ln.x, (double)ln.lane_from + 0.5);
            ImVec2 b = ImPlot::PlotToPixels((double)ln.x, (double)ln.lane_to + 0.5);
            dl->AddLine(a, b, IM_COL32(255, 200, 90, 140), 1.0f);
            dl->AddCircleFilled(b, 2.5f, IM_COL32(255, 200, 90, 220));
        }
        ImPlot::PopPlotClipRect();

        // --- measurement layer: crosshair time tag, hover tooltip, A/B markers + delta ---
        bool hovered = ImPlot::IsPlotHovered();
        ImPlotPoint mp = ImPlot::GetPlotMousePos();
        ImPlotRect lim = ImPlot::GetPlotLimits();

        // a/b keys drop the respective marker at the crosshair; both are draggable afterwards.
        if (hovered) {
            if (ImGui::IsKeyPressed(ImGuiKey_A, false)) *cursor_a = mp.x;
            if (ImGui::IsKeyPressed(ImGuiKey_B, false)) *cursor_b = mp.x;
        }
        ImVec4 colA = ImVec4(0.35f, 0.85f, 0.45f, 1.0f); // green
        ImVec4 colB = ImVec4(0.35f, 0.72f, 0.98f, 1.0f); // cyan
        ImPlot::DragLineX(1001, cursor_a, colA, 1.5f);
        ImPlot::DragLineX(1002, cursor_b, colB, 1.5f);

        // magnetic snap to bar edges (exact interval/period boundaries); hold Alt to place freely.
        if (!ImGui::GetIO().KeyAlt) {
            *cursor_a = snap_to_edge(*cursor_a, bars, n_bars, 8.0);
            *cursor_b = snap_to_edge(*cursor_b, bars, n_bars, 8.0);
        }

        // shade the measured span and tag A, B, and the delta
        double lo = *cursor_a < *cursor_b ? *cursor_a : *cursor_b;
        double hi = *cursor_a < *cursor_b ? *cursor_b : *cursor_a;
        ImVec2 s0 = ImPlot::PlotToPixels(lo, lim.Y.Min);
        ImVec2 s1 = ImPlot::PlotToPixels(hi, lim.Y.Max);
        dl->AddRectFilled(s0, s1, IM_COL32(120, 160, 220, 26));
        ImPlot::TagX(*cursor_a, colA, "A");
        ImPlot::TagX(*cursor_b, colB, "B");
        double d = hi - lo;
        ImPlot::Annotation((lo + hi) * 0.5, lim.Y.Min, ImVec4(1, 1, 1, 1), ImVec2(0, 2), true,
                           "%.0f us (%.3f ms)", d, d / 1000.0);

        // crosshair time tag + hover-a-bar tooltip
        if (hovered) {
            ImPlot::TagX(mp.x, ImVec4(0.80f, 0.80f, 0.80f, 1.0f), "%.0f", mp.x);
            for (int k = 0; k < n_bars; k++) {
                const VBar& bar = bars[k];
                if (mp.x >= bar.t0 && mp.x <= bar.t0 + bar.dur &&
                    mp.y >= bar.lane + 0.12 && mp.y <= bar.lane + 0.88) {
                    // period = start-to-start of the previous bar on this same lane, if any.
                    double prev_t0 = -1.0;
                    for (int j = 0; j < n_bars; j++)
                        if (bars[j].lane == bar.lane && bars[j].t0 < bar.t0 && bars[j].t0 > prev_t0)
                            prev_t0 = bars[j].t0;
                    ImGui::BeginTooltip();
                    ImGui::TextUnformatted(bar.lane < n_lanes ? lane_labels[bar.lane] : "?");
                    ImGui::Text("start %.0f us   dur %.0f us", (double)bar.t0, (double)bar.dur);
                    if (prev_t0 >= 0.0)
                        ImGui::Text("period (since prev on lane): %.0f us", (double)bar.t0 - prev_t0);
                    if (bar.warn) ImGui::TextColored(ImVec4(0.95f, 0.35f, 0.35f, 1.0f), "OVERRAN (trigger)");
                    ImGui::TextDisabled("m = measure this bar (A=start, B=end)");
                    ImGui::EndTooltip();
                    // m measures this bar's exact span into the A/B markers.
                    if (ImGui::IsKeyPressed(ImGuiKey_M, false)) {
                        *cursor_a = bar.t0;
                        *cursor_b = bar.t0 + bar.dur;
                    }
                    break;
                }
            }
        }
        ImPlot::EndPlot();
        return 1;
    }
    return 0;
}

} // extern "C"
