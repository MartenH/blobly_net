// vimgui_host.cpp - thread-safe wake-up and the error callback for the GLFW host
// (host.c.v).
//
// GLFW allows glfwPostEmptyEvent from any thread while GLFW is initialised, but not
// concurrently with glfwTerminate (on X11 it would use the display that terminate is
// closing). Every post therefore holds a lock and checks `alive`; the host clears
// `alive` under the same lock before it calls glfwTerminate, so once
// vimgui_set_glfw_alive(0) returns no post is in flight and none can start.
//
// The lock is a statically initialised SRW lock on Windows (no winpthreads DLL needed)
// and a pthread mutex elsewhere.
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
static SRWLOCK vimgui_glfw_lock = SRWLOCK_INIT;
static void vimgui_lock(void) { AcquireSRWLockExclusive(&vimgui_glfw_lock); }
static void vimgui_unlock(void) { ReleaseSRWLockExclusive(&vimgui_glfw_lock); }
#else
#include <pthread.h>
static pthread_mutex_t vimgui_glfw_lock = PTHREAD_MUTEX_INITIALIZER;
static void vimgui_lock(void) { pthread_mutex_lock(&vimgui_glfw_lock); }
static void vimgui_unlock(void) { pthread_mutex_unlock(&vimgui_glfw_lock); }
#endif
#include <GLFW/glfw3.h>

static int vimgui_glfw_alive = 0;

extern "C" void vimgui_set_glfw_alive(int alive) {
	vimgui_lock();
	vimgui_glfw_alive = alive;
	vimgui_unlock();
}

extern "C" void vimgui_wake(void) {
	vimgui_lock();
	if (vimgui_glfw_alive)
		glfwPostEmptyEvent();
	vimgui_unlock();
}

// GLFW's error callback takes `const char*`; V callbacks cannot declare const, so
// the V callback is called from this trampoline instead of being cast to GLFWerrorfun.
static void (*vimgui_glfw_error_cb)(int, char*) = 0;

static void vimgui_glfw_error_trampoline(int code, const char* desc) {
	if (vimgui_glfw_error_cb)
		vimgui_glfw_error_cb(code, const_cast<char*>(desc));
}

extern "C" void vimgui_set_glfw_error_callback(void (*cb)(int code, char* desc)) {
	vimgui_glfw_error_cb = cb;
	glfwSetErrorCallback(cb ? vimgui_glfw_error_trampoline : nullptr);
}
