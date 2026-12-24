// test_view.m: the code of KU5View without a window on the screen, moved by lines on the standard input (for test_view.py): commands with ; between them, answered with one line, the answer to the last one.
// The events are made here and handed to the view: the user's keyboard, pointer and screen are left alone, and a window that wants to come up ends the program.
//   test_view <UDP port> <HTTP port> <name of the shared memory>
//   key <key code> <0|1> <modifier flags>   flags <key code> <flags>   mods <flags>   cmd <letter>   menu <title>   menus    move <x> <y>   by <dx> <dy>   down|up <button> <x> <y>   out <x> <y>   wheel <amount> <1: points> [phase]
//   active <0|1>   size <w> <h>   crop <0|1>   fresh   run <ms>   burst <n> <us>   cpu <ms> <movements a second>   title   held   area   quit   at <x> <y>   draw <file>   map <w> <h> <file>        (x, y: points from the upper left corner of the view)
#define main ku5view_main
#import "ku5view.m"
#undef main
#import <objc/runtime.h>
#include <sys/resource.h>
static App *app; static View *v; static NSWindow *win; static NSUInteger mods; static int held;
static void no(id s, SEL c) { printf("A WINDOW WAS TO BE SHOWN (%s)\n", sel_getName(c)); exit(3); }
static NSPoint spot(double x, double y) { return NSMakePoint(x, NSHeight(v.bounds) - y); }
static NSEvent *mouse(NSEventType t, double x, double y) { NSPoint p = spot(x, y); [v setValue:[NSValue valueWithPoint:p] forKey:@"_at"]; return [NSEvent mouseEventWithType:t location:[v convertPoint:p toView:nil] modifierFlags:mods timestamp:mono() windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1]; }
static NSEvent *key(NSEventType t, int code, NSString *s, NSUInteger f) { return [NSEvent keyEventWithType:t location:NSZeroPoint modifierFlags:f timestamp:mono() windowNumber:0 context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code]; }
static void move(double x, double y) { NSEvent *e = mouse(held & 1 ? NSEventTypeLeftMouseDragged : held & 2 ? NSEventTypeRightMouseDragged : held ? NSEventTypeOtherMouseDragged : NSEventTypeMouseMoved, x, y); if (held & 1) [v mouseDragged:e]; else if (held & 2) [v rightMouseDragged:e]; else if (held) [v otherMouseDragged:e]; else [v mouseMoved:e]; }
static void run(double s) { double e = mono() + s, d; while ((d = e - mono()) > 0) CFRunLoopRunInMode(kCFRunLoopDefaultMode, d, false); }
static double cpu(void) { struct rusage r; getrusage(RUSAGE_SELF, &r); return (r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1e3 + (r.ru_utime.tv_usec + r.ru_stime.tv_usec) * 1e-3; }
static void list(NSMenu *m, NSMutableString *o) { for (NSMenuItem *i in m.itemArray) { [app validateMenuItem:i]; [o appendFormat:@"[%@|%@|%d|%d]", i.title, i.keyEquivalent, (int)i.state, i.action != nil]; if (i.submenu) list(i.submenu, o); } }
static BOOL choose(NSMenu *m, NSString *t) { for (NSMenuItem *i in m.itemArray) { if ([i.title isEqual:t] && i.action) { [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidBeginTrackingNotification object:NSApp.mainMenu]; [NSApp sendAction:i.action to:i.target from:i]; return YES; } if (i.submenu && choose(i.submenu, t)) return YES; } return NO; }
static void draw(NSString *out) {                                       // what the window shows: its layer with the picture, drawn by the compositor of macOS into a texture
    CALayer *p = [v valueForKey:@"_pic"], *root = [CALayer layer], *l = [CALayer layer]; int W = NSWidth(v.bounds), H = NSHeight(v.bounds); root.frame = CGRectMake(0, 0, W, H); l.frame = p.frame; l.contents = p.contents; l.contentsRect = p.contentsRect; l.contentsGravity = p.contentsGravity; l.magnificationFilter = p.magnificationFilter; l.minificationFilter = p.minificationFilter; l.opaque = YES; [root addSublayer:l];
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice(); MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; td.storageMode = MTLStorageModeShared; id<MTLTexture> tx = [dev newTextureWithDescriptor:td]; id<MTLCommandQueue> cq = [dev newCommandQueue]; CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CARenderer *r = [CARenderer rendererWithMTLTexture:tx options:@{ kCARendererColorSpace: (__bridge id)cs, kCARendererMetalCommandQueue: cq }]; r.layer = root; r.bounds = root.frame; [CATransaction flush]; [r beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL]; [r addUpdateRect:r.bounds]; [r render]; [r endFrame]; id<MTLCommandBuffer> cb = [cq commandBuffer]; [cb commit]; [cb waitUntilCompleted];
    NSMutableData *d = [NSMutableData dataWithLength:W * H * 4]; for (int y = 0; y < H; y++) [tx getBytes:(char *)d.mutableBytes + (H - 1 - y) * W * 4 bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, y, W, 1) mipmapLevel:0]; [d writeToFile:out atomically:NO]; CGColorSpaceRelease(cs); }                  // (its first row is the lowest one; blue, green, red, nothing)
enum { N = 20000 };
static void command(const char *l, char *o) {                            // one command; its answer
    double a = 0, b = 0; char c[20] = ""; int n = 0; sscanf(l, "%19s %n", c, &n); const char *r = l + n; NSString *R = @(r); sscanf(r, "%lf %lf", &a, &b); strlcpy(o, "ok", N);
    if (!strcmp(c, "key")) { int k, d; long f; sscanf(r, "%d %d %li", &k, &d, &f); NSEvent *e = key(d ? NSEventTypeKeyDown : NSEventTypeKeyUp, k, @"", f); if (d) [v keyDown:e]; else [v keyUp:e]; }
    else if (!strcmp(c, "flags")) { int k; long f; sscanf(r, "%d %li", &k, &f); mods = TESTMODS = f; [v flagsChanged:key(NSEventTypeFlagsChanged, k, @"", f)]; }
    else if (!strcmp(c, "mods")) mods = TESTMODS = strtoul(r, NULL, 0);
    else if (!strcmp(c, "cmd")) { NSEvent *e = key(NSEventTypeKeyDown, 0, R, NSEventModifierFlagCommand); if (![NSApp.mainMenu performKeyEquivalent:e]) { [v keyDown:e]; strlcpy(o, "not in a menu", N); } }
    else if (!strcmp(c, "menu")) { if (!choose(NSApp.mainMenu, R)) strlcpy(o, "no such item", N); }
    else if (!strcmp(c, "menus")) { NSMutableString *q = [NSMutableString new]; list(NSApp.mainMenu, q); strlcpy(o, q.UTF8String, N); }
    else if (!strcmp(c, "move")) move(a, b);
    else if (!strcmp(c, "by")) { CGEventRef e = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, CGPointZero, 0); CGEventSetIntegerValueField(e, kCGMouseEventDeltaX, a); CGEventSetIntegerValueField(e, kCGMouseEventDeltaY, b); [v mouseMoved:[NSEvent eventWithCGEvent:e]]; CFRelease(e); }
    else if (!strcmp(c, "down") || !strcmp(c, "up")) { int k = 1; double x, y; BOOL d = *c == 'd'; sscanf(r, "%d %lf %lf", &k, &x, &y); held = d ? held | k : held & ~k; NSEvent *e = mouse(k == 1 ? (d ? NSEventTypeLeftMouseDown : NSEventTypeLeftMouseUp) : k == 2 ? (d ? NSEventTypeRightMouseDown : NSEventTypeRightMouseUp) : d ? NSEventTypeOtherMouseDown : NSEventTypeOtherMouseUp, x, y);
        if (k > 2) { CGEventRef g = CGEventCreateCopy(e.CGEvent); CGEventSetIntegerValueField(g, kCGMouseEventButtonNumber, k == 4 ? 2 : 3); NSPoint p = e.locationInWindow; CGEventSetLocation(g, CGPointMake(p.x, NSMaxY(NSScreen.screens[0].frame) - p.y)); e = [NSEvent eventWithCGEvent:g]; CFRelease(g); }
        if (k == 1) d ? [v mouseDown:e] : [v mouseUp:e]; else if (k == 2) d ? [v rightMouseDown:e] : [v rightMouseUp:e]; else d ? [v otherMouseDown:e] : [v otherMouseUp:e]; }
    else if (!strcmp(c, "out")) { NSPoint p = spot(a, b); [v setValue:[NSValue valueWithPoint:p] forKey:@"_at"]; [v mouseExited:[NSEvent enterExitEventWithType:NSEventTypeMouseExited location:[v convertPoint:p toView:nil] modifierFlags:0 timestamp:mono() windowNumber:0 context:nil eventNumber:0 trackingNumber:0 userData:NULL]]; }
    else if (!strcmp(c, "wheel")) { double d; int pt = 0, ph = 0; sscanf(r, "%lf %d %d", &d, &pt, &ph); CGEventRef e = CGEventCreateScrollWheelEvent(NULL, pt ? kCGScrollEventUnitPixel : kCGScrollEventUnitLine, 1, (int)(d < 0 ? floor(d) : ceil(d))); if (!pt) CGEventSetDoubleValueField(e, kCGScrollWheelEventFixedPtDeltaAxis1, d); if (ph) CGEventSetIntegerValueField(e, kCGScrollWheelEventScrollPhase, ph);
        NSEvent *w = [NSEvent eventWithCGEvent:e]; snprintf(o, N, "%.3f %d %d", w.scrollingDeltaY, w.hasPreciseScrollingDeltas, (int)w.phase); [v scrollWheel:w]; CFRelease(e); }
    else if (!strcmp(c, "active")) { NSNotification *q = [NSNotification notificationWithName:@"test" object:win]; if (a) [app windowDidBecomeKey:q]; else [app windowDidResignKey:q]; }
    else if (!strcmp(c, "size")) { [win setContentSize:NSMakeSize(a, b)]; [v layoutSubtreeIfNeeded]; snprintf(o, N, "%.0f %.0f %.0f", NSWidth(v.bounds), NSHeight(v.bounds), win.backingScaleFactor); }
    else if (!strcmp(c, "crop")) { v.crop = a != 0; [v layoutSubtreeIfNeeded]; }
    else if (!strcmp(c, "fresh")) [v setValue:@0 forKey:@"_mode"];                      // (the next picture decides alone how much is shown)
    else if (!strcmp(c, "run")) run(a / 1000);
    else if (!strcmp(c, "burst")) { double t = mono(); for (int i = 0; i < a; i++) { move(100 + i % 400, 100 + i % 300); while (mono() < t + (i + 1) * b * 1e-6) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0001, true); } snprintf(o, N, "%.2f", (mono() - t) * 1e3); }
    else if (!strcmp(c, "cpu")) { double t = mono(), u = cpu(); if (b) { __block int i = 0; NSTimer *q = [NSTimer scheduledTimerWithTimeInterval:1 / b repeats:YES block:^(NSTimer *x) { i++; move(100 + i % 400, 100 + i % 300); }]; run(a / 1000); [q invalidate]; } else run(a / 1000); snprintf(o, N, "%.3f", (cpu() - u) / (mono() - t) / 10); }
    else if (!strcmp(c, "held")) snprintf(o, N, "%d", v.held);
    else if (!strcmp(c, "quit")) [app applicationWillTerminate:[NSNotification notificationWithName:@"test" object:NSApp]];
    else if (!strcmp(c, "title")) strlcpy(o, win.title.UTF8String, N);
    else if (!strcmp(c, "area")) { NSRect q = [[v valueForKey:@"_blank"] rectValue]; snprintf(o, N, "%.2f %.2f %.2f %.2f", NSMinX(q), NSHeight(v.bounds) - NSMaxY(q), NSWidth(q), NSHeight(q)); if (NSIsEmptyRect(q)) strlcpy(o, "none", N); }
    else if (!strcmp(c, "at")) { int x = -1, y = -1, k; NSPoint p = spot(a, b); NSMethodSignature *g = [v methodSignatureForSelector:@selector(dot:x:y:)]; NSInvocation *i = [NSInvocation invocationWithMethodSignature:g]; i.selector = @selector(dot:x:y:); int *px = &x, *py = &y; [i setArgument:&p atIndex:2]; [i setArgument:&px atIndex:3]; [i setArgument:&py atIndex:4]; [i invokeWithTarget:v]; [i getReturnValue:&k]; snprintf(o, N, "%d %d %d", k, x, y); }
    else if (!strcmp(c, "draw")) draw(R);
    else if (!strcmp(c, "map")) { int w, h, k = 0; sscanf(r, "%d %d %n", &w, &h, &k); NSMutableData *d = [NSMutableData dataWithLength:1280 * 720 * 4]; int16_t *q = d.mutableBytes; for (int Y = 0; Y < 720; Y++) for (int X = 0; X < 1280; X++, q += 2) { int x, y; BOOL in = dotAt(w, h, X, Y, &x, &y); q[0] = in ? x : -1; q[1] = in ? y : -1; } [d writeToFile:@(r + k) atomically:NO]; }
    else snprintf(o, N, "unknown: %s", c);
}
int main(int argc, char **argv) { @autoreleasepool { if (argc < 4) return 2; TEST = YES; VPORT = atoi(argv[1]); PORT = atoi(argv[2]); SHM = argv[3]; setvbuf(stdout, NULL, _IOLBF, 0);
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited]; for (NSString *s in @[ @"makeKeyAndOrderFront:", @"orderFront:", @"orderFrontRegardless", @"orderWindow:relativeTo:" ]) class_replaceMethod(NSWindow.class, NSSelectorFromString(s), (IMP)no, "v@:@");
    app = [App new]; [app build]; v = [app valueForKey:@"_v"]; win = [app valueForKey:@"_win"]; [NSTimer scheduledTimerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *t) { [v step]; [v layoutSubtreeIfNeeded]; }];
    char l[N], o[N]; while (fgets(l, N, stdin)) @autoreleasepool { l[strcspn(l, "\n")] = 0; for (char *p = l, *q; p; p = q) { if ((q = strchr(p, ';'))) *q++ = 0; command(p, o); if (!strncmp(o, "unknown", 7)) break; } printf("%s\n", o); }
    [app applicationWillTerminate:[NSNotification notificationWithName:@"test" object:NSApp]]; } return 0; }
