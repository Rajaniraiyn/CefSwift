// CefSwift helper startup library.
//
// Seals Chromium's macOS sandbox in a helper process before any code of the
// CEF framework runs. The helper executable links this library ahead of the
// framework, and dyld runs a library's initializers before those of the
// libraries listed after it, so this initializer runs first. It is
// CefSwift's counterpart of Chromium's libaperitif.dylib, built on CEF's
// libcef_sandbox.dylib (see docs/sandbox.md).
//
// This is the one part of the helper that is not Swift: it must run before
// the framework's static initializers, which run before any Swift code of
// the executable, and it must not pull in the Swift runtime. SwiftPM builds
// it as the dynamic library product `cefswift_helper_startup`; `swift
// package cef bundle` copies it into Contents/Frameworks.

#include <dlfcn.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "cefswift_helper_startup.h"

// libcef_sandbox.dylib, relative to a helper executable at
// <App>.app/Contents/Frameworks/<Helper>.app/Contents/MacOS/<Helper>.
static const char kSandboxLibrary[] =
    "@executable_path/../../../Chromium Embedded Framework.framework/Libraries/libcef_sandbox.dylib";

// Lives as long as the process: a sealed sandbox cannot be unsealed.
static void* g_sandbox_context;

int cefswift_helper_is_sandboxed(void) { return g_sandbox_context != NULL; }

// The system media decoders' frame port: a receive right of this renderer
// on which the browser process sends decoded video frames as IOSurface
// ports (CefKit's CefMediaFramePorts, CefRenderer's MediaFrames). A
// sealed renderer can look no service up, so the port is made here,
// before the seal, and handed to the browser process under the name its
// switch gives.
static mach_port_t g_media_frame_port = MACH_PORT_NULL;
// A random number the hello carries and this renderer's requests repeat,
// so that the browser process sends a request's frames to the port of
// the renderer that made it: a renderer cannot name another's port.
// 52 bits, which a JavaScript number holds exactly.
static uint64_t g_media_frame_token;

unsigned int cefswift_helper_media_frame_port(void) { return g_media_frame_port; }
double cefswift_helper_media_frame_token(void) { return (double)g_media_frame_token; }

static const char kMediaFramesSwitch[] = "--cefswift-media-frames=";

static void cefswift_connect_media_frames(int argc, char** argv) {
  const char* name = NULL;
  int renderer = 0;
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--type=renderer") == 0) renderer = 1;
    if (strncmp(argv[i], kMediaFramesSwitch, sizeof(kMediaFramesSwitch) - 1) == 0) {
      name = argv[i] + sizeof(kMediaFramesSwitch) - 1;
    }
  }
  if (!renderer || !name || !*name) return;
  mach_port_t server = MACH_PORT_NULL;
  if (bootstrap_look_up(bootstrap_port, name, &server) != KERN_SUCCESS) return;
  mach_port_t port = MACH_PORT_NULL;
  if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port) != KERN_SUCCESS) {
    mach_port_deallocate(mach_task_self(), server);
    return;
  }
  // A reply's frames arrive one message each, more than the default
  // queue of five, before the renderer reads them.
  mach_port_limits_t limits = {.mpl_qlimit = MACH_PORT_QLIMIT_LARGE};
  mach_port_set_attributes(mach_task_self(), port, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits,
                           MACH_PORT_LIMITS_INFO_COUNT);
  // The hello carries a send right to the new port. The browser process
  // keeps it only from a child of its own: the audit token says which
  // process sent it.
  struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
    uint32_t token_low;
    uint32_t token_high;
  } hello;
  uint64_t token = 0;
  while (token == 0) {
    arc4random_buf(&token, sizeof(token));
    token &= (1ULL << 52) - 1;
  }
  memset(&hello, 0, sizeof(hello));
  hello.header.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, 0, 0, MACH_MSGH_BITS_COMPLEX);
  hello.header.msgh_size = sizeof(hello);
  hello.header.msgh_remote_port = server;
  hello.header.msgh_id = 0x63666d68;  // 'cfmh'
  hello.body.msgh_descriptor_count = 1;
  hello.port.name = port;
  hello.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
  hello.port.type = MACH_MSG_PORT_DESCRIPTOR;
  hello.token_low = (uint32_t)token;
  hello.token_high = (uint32_t)(token >> 32);
  mach_msg_return_t sent = mach_msg(&hello.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof(hello), 0,
                                    MACH_PORT_NULL, 100, MACH_PORT_NULL);
  mach_port_deallocate(mach_task_self(), server);
  if (sent != MACH_MSG_SUCCESS) {
    mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
    return;
  }
  g_media_frame_port = port;
  g_media_frame_token = token;
}

__attribute__((constructor)) static void cefswift_seal_sandbox(int argc, char** argv) {
  cefswift_connect_media_frames(argc, argv);
  // Chromium passes --no-sandbox to helpers when the app runs unsandboxed.
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--no-sandbox") == 0) {
      return;
    }
  }
  // From include/cef_sandbox_mac.h.
  void* library = dlopen(kSandboxLibrary, RTLD_NOW | RTLD_LOCAL);
  void* (*initialize)(int, char**) =
      library ? (void* (*)(int, char**))dlsym(library, "cef_sandbox_initialize") : NULL;
  g_sandbox_context = initialize ? initialize(argc, argv) : NULL;
  if (!g_sandbox_context) {
    // Never run a helper unsandboxed that was asked to be sandboxed.
    fprintf(stderr, "CefSwift helper: sandbox initialization failed (%s)\n", library ? "seal" : dlerror());
    _exit(125);
  }
}
