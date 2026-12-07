// macos_gl_probe.c - does this Mac have a hardware-accelerated OpenGL 3.2 core renderer?
// GLFW only accepts accelerated pixel formats (nsgl_context.m), so the host cannot open
// a window without one. GitHub's macOS runners are virtual machines without one; CI
// runs this to decide whether the host tests can run there (and says so when not).
//
//   cc -o probe scripts/macos_gl_probe.c -framework OpenGL && ./probe
//
// Exit status 0: there is one; 1: there is none (2: no OpenGL 3.2 core at all).
#define GL_SILENCE_DEPRECATION
#include <OpenGL/OpenGL.h>
#include <stdio.h>

static int probe(int accelerated) {
	CGLPixelFormatAttribute attrs[8];
	int n = 0;
	if (accelerated)
		attrs[n++] = kCGLPFAAccelerated;
	attrs[n++] = kCGLPFAOpenGLProfile;
	attrs[n++] = (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core;
	attrs[n++] = kCGLPFADoubleBuffer;
	attrs[n++] = kCGLPFAAllowOfflineRenderers;
	attrs[n] = (CGLPixelFormatAttribute)0;
	CGLPixelFormatObj pf = NULL;
	GLint count = 0;
	CGLError err = CGLChoosePixelFormat(attrs, &pf, &count);
	int ok = err == kCGLNoError && pf != NULL;
	printf("OpenGL 3.2 core, %s: %s (%d pixel formats)\n",
		accelerated ? "accelerated" : "any renderer", ok ? "yes" : "no", (int)count);
	if (pf != NULL)
		CGLReleasePixelFormat(pf);
	return ok;
}

int main(void) {
	int any = probe(0);
	int accelerated = probe(1);
	return accelerated ? 0 : any ? 1 : 2;
}
