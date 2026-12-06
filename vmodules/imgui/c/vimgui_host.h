// vimgui_host.h - C helpers for the GLFW host (host.c.v), in build/libvimgui.a.
#ifndef VIMGUI_HOST_H
#define VIMGUI_HOST_H

// Marks GLFW as initialised (1) or about to be terminated (0). Call with 0 before
// glfwTerminate: it waits for a wake-up in progress on another thread.
void vimgui_set_glfw_alive(int alive);

// Posts an empty event to wake the frame loop; a no-op unless GLFW is alive. Safe from
// any thread, also during shutdown (see vimgui_host.cpp).
void vimgui_wake(void);

// Installs cb as GLFW's error callback (NULL removes it). GLFW passes the message as
// `const char*`, which a V callback cannot declare; a C trampoline forwards it.
void vimgui_set_glfw_error_callback(void (*cb)(int code, char* desc));

#endif // VIMGUI_HOST_H
