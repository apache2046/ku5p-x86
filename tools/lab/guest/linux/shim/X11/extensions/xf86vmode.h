/* stand-in for the XF86VidMode extension: the X server on a frame buffer has one mode, the size of the screen; "switching" to it always works */
#ifndef KU5_XF86VMODE_H
#define KU5_XF86VMODE_H
#include <stdlib.h>
#include <X11/Xlib.h>
typedef struct { unsigned int dotclock; unsigned short hdisplay, hsyncstart, hsyncend, htotal, hskew, vdisplay, vsyncstart, vsyncend, vtotal; unsigned int flags; int privsize; void *private; } XF86VidModeModeInfo;
typedef struct { unsigned short hdisplay, hsyncstart, hsyncend, htotal, hskew, vdisplay, vsyncstart, vsyncend, vtotal; unsigned int flags; int privsize; void *private; } XF86VidModeModeLine;
static inline Bool XF86VidModeQueryVersion(Display *d, int *a, int *b) { *a = *b = 0; return False; }
static inline Bool XF86VidModeGetAllModeLines(Display *d, int s, int *n, XF86VidModeModeInfo ***m) {
    XF86VidModeModeInfo **p = calloc(1, 16 + sizeof(XF86VidModeModeInfo)), *q = (XF86VidModeModeInfo *)((char *)p + 16);
    q->hdisplay = DisplayWidth(d, s); q->vdisplay = DisplayHeight(d, s); q->htotal = q->hdisplay * 5 / 4; q->vtotal = q->vdisplay * 21 / 20; q->dotclock = 60u * q->htotal * q->vtotal / 1000; p[0] = q; *m = p; *n = 1; return True; }
static inline Bool XF86VidModeGetModeLine(Display *d, int s, int *c, XF86VidModeModeLine *l) { int i; for (i = 0; i < (int)sizeof *l; i++) ((char *)l)[i] = 0; l->hdisplay = DisplayWidth(d, s); l->vdisplay = DisplayHeight(d, s); *c = 0; return True; }
static inline Bool XF86VidModeSwitchToMode(Display *d, int s, XF86VidModeModeInfo *m) { return m->hdisplay == DisplayWidth(d, s) && m->vdisplay == DisplayHeight(d, s); }
static inline Bool XF86VidModeSetViewPort(Display *d, int s, int x, int y) { return True; }
#endif
