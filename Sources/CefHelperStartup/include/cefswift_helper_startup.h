#ifndef CEFSWIFT_HELPER_STARTUP_H_
#define CEFSWIFT_HELPER_STARTUP_H_

// Whether this helper process sealed Chromium's sandbox at launch.
int cefswift_helper_is_sandboxed(void);

// A renderer's receive right for the system media decoders' video frames,
// made before the sandbox was sealed; 0 (MACH_PORT_NULL) when there is none.
unsigned int cefswift_helper_media_frame_port(void);
// The number this renderer's video decode requests carry to name that
// port (below 2^52); 0 when there is no port.
double cefswift_helper_media_frame_token(void);

#endif  // CEFSWIFT_HELPER_STARTUP_H_
