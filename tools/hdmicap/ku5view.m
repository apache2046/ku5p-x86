// ku5view.m: a window with the live HDMI picture of the board (from the shared memory of "uvcrgb serve"; no root, no camera permission, read only), and - when switched on - the Mac's keyboard and mouse for the board.
//   python3 -B mkview.py            builds .build/KU5View.app          open .build/KU5View.app
//   Cmd-K: keyboard and mouse go to the board (through tools/ku5_udp_server.py, port 8652); Control+Option gives them back. Off at the start.
//   ku5view --test <out.png> [raw picture 1280x720]   draws one picture (of the shared memory, or a file with the same order of bytes: blue, green, red) through the same path into a file and checks that every dot is right
//   ku5view --testinput <port>                        sends a fixed series of key and mouse events through the view (for test_view.py)
#import <Accelerate/Accelerate.h>
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <Metal/Metal.h>
#import <QuartzCore/CARenderer.h>
#import <QuartzCore/QuartzCore.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include "hdmishm.h"
static double mono(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static const size_t MAPSZ = 16384 + 32 * (size_t)(1920 * 1080 * 3);
static int PORT = 8652;

// ---------------------------------------------------------------- keyboard and mouse: one event after the other over HTTP to the disk and HID server of the board
@interface Sender : NSObject
@property(atomic) BOOL reachable;
- (void)key:(NSString *)code down:(BOOL)d;
- (void)mouse:(int)dx dy:(int)dy buttons:(int)b;
- (void)hotkey:(NSArray<NSString *> *)k;
- (void)drain;
@end
@implementation Sender { NSMutableArray *_q; dispatch_queue_t _w; BOOL _busy; }
- (instancetype)init { self = [super init]; _q = [NSMutableArray new]; _w = dispatch_queue_create("ku5.input", DISPATCH_QUEUE_SERIAL); _reachable = YES; return self; }
- (BOOL)post:(NSString *)path body:(NSString *)b {
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1; struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(PORT), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) }; struct timeval tv = { 2, 0 };
    if (s < 0) return NO; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one); setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); BOOL ok = NO;
    if (!connect(s, (struct sockaddr *)&a, sizeof a)) { NSString *m = [NSString stringWithFormat:@"POST %@ HTTP/1.0\r\nContent-Type: application/json\r\nContent-Length: %lu\r\n\r\n%@", path, (unsigned long)[b lengthOfBytesUsingEncoding:NSUTF8StringEncoding], b]; const char *c = m.UTF8String; char r[512];
        ok = send(s, c, strlen(c), 0) == (ssize_t)strlen(c) && recv(s, r, sizeof r, 0) > 12 && r[9] == '2'; }
    close(s); return ok; }
- (void)put:(NSMutableDictionary *)e { @synchronized (_q) { NSMutableDictionary *l = _q.lastObject;      // (movements that have not been sent yet are added up)
        if ([e[@"t"] isEqual:@"m"] && [l[@"t"] isEqual:@"m"] && [l[@"b"] isEqual:e[@"b"]]) { l[@"dx"] = @([l[@"dx"] intValue] + [e[@"dx"] intValue]); l[@"dy"] = @([l[@"dy"] intValue] + [e[@"dy"] intValue]); } else [_q addObject:e];
        if (!_busy) { _busy = YES; dispatch_async(_w, ^{ [self work]; }); } } }
- (void)work { for (;;) { NSMutableDictionary *e; @synchronized (_q) { if (!_q.count) { _busy = NO; return; } e = _q[0];
            if ([e[@"t"] isEqual:@"m"] && (abs([e[@"dx"] intValue]) > 127 || abs([e[@"dy"] intValue]) > 127)) {  // (a mouse packet holds 127 at most)
                int x = [e[@"dx"] intValue], y = [e[@"dy"] intValue], n = (MAX(abs(x), abs(y)) + 126) / 127, px = x / n, py = y / n; e[@"dx"] = @(x - px); e[@"dy"] = @(y - py); e = [@{ @"t": @"m", @"dx": @(px), @"dy": @(py), @"b": e[@"b"] } mutableCopy]; } else [_q removeObjectAtIndex:0]; }
        NSString *path = e[@"keys"] ? @"/hotkey" : @"/hid"; NSData *d = [NSJSONSerialization dataWithJSONObject:e options:0 error:nil]; BOOL ok = [self post:path body:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]]; self.reachable = ok;
        if (!ok) @synchronized (_q) { [_q removeAllObjects]; } } }
- (void)key:(NSString *)c down:(BOOL)d { [self put:[@{ @"t": @"k", @"c": c, @"d": @(d ? 1 : 0) } mutableCopy]]; }
- (void)mouse:(int)dx dy:(int)dy buttons:(int)b { [self put:[@{ @"t": @"m", @"dx": @(dx), @"dy": @(dy), @"b": @(b) } mutableCopy]]; }
- (void)hotkey:(NSArray *)k { [self put:[@{ @"keys": k, @"hold": @0.08 } mutableCopy]]; }
- (void)drain { for (int i = 0; i < 500; i++) { @synchronized (_q) { if (!_busy) return; } usleep(10000); } }
@end
static NSDictionary<NSNumber *, NSString *> *keyTable(void) { static NSDictionary *t; if (!t) t = @{   // key code of the Mac -> name of the key in the browser standard
    @0: @"KeyA", @1: @"KeyS", @2: @"KeyD", @3: @"KeyF", @4: @"KeyH", @5: @"KeyG", @6: @"KeyZ", @7: @"KeyX", @8: @"KeyC", @9: @"KeyV", @11: @"KeyB", @12: @"KeyQ", @13: @"KeyW", @14: @"KeyE", @15: @"KeyR", @16: @"KeyY", @17: @"KeyT", @31: @"KeyO", @32: @"KeyU", @34: @"KeyI", @35: @"KeyP",
    @37: @"KeyL", @38: @"KeyJ", @40: @"KeyK", @45: @"KeyN", @46: @"KeyM", @18: @"Digit1", @19: @"Digit2", @20: @"Digit3", @21: @"Digit4", @23: @"Digit5", @22: @"Digit6", @26: @"Digit7", @28: @"Digit8", @25: @"Digit9", @29: @"Digit0", @24: @"Equal", @27: @"Minus", @30: @"BracketRight", @33: @"BracketLeft",
    @39: @"Quote", @41: @"Semicolon", @42: @"Backslash", @43: @"Comma", @44: @"Slash", @47: @"Period", @50: @"Backquote", @10: @"Backquote", @36: @"Enter", @48: @"Tab", @49: @"Space", @51: @"Backspace", @53: @"Escape", @117: @"Delete", @114: @"Insert", @115: @"Home", @119: @"End", @116: @"PageUp", @121: @"PageDown",
    @123: @"ArrowLeft", @124: @"ArrowRight", @125: @"ArrowDown", @126: @"ArrowUp", @122: @"F1", @120: @"F2", @99: @"F3", @118: @"F4", @96: @"F5", @97: @"F6", @98: @"F7", @100: @"F8", @101: @"F9", @109: @"F10", @103: @"F11", @111: @"F12",
    @82: @"Numpad0", @83: @"Numpad1", @84: @"Numpad2", @85: @"Numpad3", @86: @"Numpad4", @87: @"Numpad5", @88: @"Numpad6", @89: @"Numpad7", @91: @"Numpad8", @92: @"Numpad9", @65: @"NumpadDecimal", @67: @"NumpadMultiply", @69: @"NumpadAdd", @75: @"NumpadDivide", @78: @"NumpadSubtract", @76: @"NumpadEnter" };
    return t; }

// ---------------------------------------------------------------- the picture
static const int MODES[][2] = { { 512, 384 }, { 640, 400 }, { 640, 480 }, { 720, 400 }, { 800, 600 }, { 960, 600 }, { 960, 720 }, { 1024, 720 }, { 1280, 700 }, { 1280, 720 } };   // (the board centres its pictures)
@interface View : NSView
@property(nonatomic) BOOL crop, grabbed; @property(nonatomic) Sender *out; @property(nonatomic, copy) void (^changed)(void);
- (BOOL)step; - (void)grab:(BOOL)on; - (NSString *)status; - (NSSize)pictureSize;
@end
@implementation View { int _fd; uint8_t *_m; Head *_h; uint64_t _seen, _shown, _diff, _t_seen, _t_diff; double _tryAt, _tStat, _rate, _drate, _smallSince; CALayer *_pic; CATextLayer *_msg; NSMutableArray<IOSurface *> *_s; int _si, _w, _hh, _mode, _btn; uint64_t _last; NSMutableSet *_down; CGFloat _fx, _fy; }
- (instancetype)initWithFrame:(NSRect)f { self = [super initWithFrame:f]; self.wantsLayer = YES; self.layer.backgroundColor = CGColorGetConstantColor(kCGColorBlack); _pic = [CALayer layer]; _pic.contentsGravity = kCAGravityResize; _pic.opaque = YES; [self.layer addSublayer:_pic];
    _msg = [CATextLayer layer]; _msg.fontSize = 13; _msg.alignmentMode = kCAAlignmentCenter; _msg.wrapped = YES; _msg.foregroundColor = CGColorCreateGenericRGB(0.85, 0.9, 1, 1); _msg.contentsScale = 2; [self.layer addSublayer:_msg]; _s = [NSMutableArray new]; _down = [NSMutableSet new]; _crop = YES; _mode = 9; _fd = -1; return self; }
- (BOOL)isFlipped { return NO; } - (BOOL)acceptsFirstResponder { return YES; } - (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)detach { if (_m) munmap(_m, MAPSZ); _m = NULL; _h = NULL; _seen = 0; }
- (BOOL)attach { if (_h && mono() - _h->beat < 2) return YES; double t = mono(); if (t < _tryAt) return NO; _tryAt = t + 1; [self detach]; int f = shm_open("/ku5hdmi", O_RDONLY, 0); if (f < 0) return NO;
    void *p = mmap(0, MAPSZ, PROT_READ, MAP_SHARED, f, 0); close(f); if (p == MAP_FAILED) return NO; _m = p; _h = p; if (t - _h->beat > 2 || !_h->w || _h->size != _h->w * _h->h * 3) { [self detach]; return NO; } return YES; }
- (void)load:(const uint8_t *)bgr w:(int)w h:(int)h { if (w != _w || h != _hh || !_s.count) { [_s removeAllObjects]; _w = w; _hh = h; for (int i = 0; i < 3; i++) { IOSurface *s = [[IOSurface alloc] initWithProperties:@{ IOSurfacePropertyKeyWidth: @(w), IOSurfacePropertyKeyHeight: @(h), IOSurfacePropertyKeyBytesPerElement: @4, IOSurfacePropertyKeyPixelFormat: @((uint32_t)'BGRA') }]; [_s addObject:s];
        // (the numbers are sRGB: without this they go to a wide gamut monitor as they are, and all colours are too strong)
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); CFPropertyListRef pl = CGColorSpaceCopyPropertyList(cs); IOSurfaceSetValue((__bridge IOSurfaceRef)s, kIOSurfaceColorSpace, pl); CFRelease(pl); CGColorSpaceRelease(cs); } }
    _si = (_si + 1) % 3; IOSurface *s = _s[_si]; [s lockWithOptions:0 seed:nil]; vImage_Buffer a = { (void *)bgr, h, w, w * 3 }, b = { s.baseAddress, h, w, s.bytesPerRow }; vImageConvert_BGR888toBGRA8888(&a, NULL, 255, &b, false, kvImageNoFlags); [s unlockWithOptions:0 seed:nil]; }
- (void)findMode:(const uint8_t *)p { if (_w != 1280 || _hh != 720) { _mode = 9; return; } int x0 = 1280, x1 = -1, y0 = 720, y1 = -1;       // the smallest centred window that holds everything that is not black (every 4th dot looked at, and all four edges)
    for (int y = 0; y < 720; y += 4) { const uint8_t *q = p + y * 3840; int a = 0, b = 1279; while (a < 1280 && !(q[3 * a] | q[3 * a + 1] | q[3 * a + 2])) a++; if (a == 1280) continue; while (!(q[3 * b] | q[3 * b + 1] | q[3 * b + 2])) b--; x0 = MIN(x0, a); x1 = MAX(x1, b); y0 = MIN(y0, y); y1 = y; }
    if (x1 < 0) return; int m = 0; for (; m < 9; m++) { int w = MODES[m][0], h = MODES[m][1], x = (1280 - w) / 2, y = (720 - h) / 2; if (x0 >= x && x1 < x + w && y0 >= y - 3 && y1 < y + h + 3) break; }
    double t = mono(); if (m > _mode) { _mode = m; _smallSince = 0; self.needsLayout = YES; } else if (m < _mode) { if (!_smallSince) _smallSince = t; else if (t - _smallSince > 1.5) { _mode = m; _smallSince = 0; self.needsLayout = YES; } } else _smallSince = 0; }
- (NSSize)pictureSize { return _crop && _w == 1280 ? NSMakeSize(MODES[_mode][0], MODES[_mode][1]) : NSMakeSize(_w ? _w : 1280, _hh ? _hh : 720); }
- (void)setCrop:(BOOL)c { _crop = c; self.needsLayout = YES; }
- (void)layout { [super layout]; NSSize b = self.bounds.size, p = self.pictureSize; CGFloat k = MIN(b.width / p.width, b.height / p.height), sc = self.window ? self.window.backingScaleFactor : 1, f = k * sc; [CATransaction begin]; [CATransaction setDisableActions:YES];
    int W = _w ? _w : 1280, H = _hh ? _hh : 720; _pic.contentsRect = CGRectMake((W - p.width) / 2 / W, (H - p.height) / 2 / H, p.width / W, p.height / H); CGFloat w = round(p.width * k * sc) / sc, h = round(p.height * k * sc) / sc; _pic.frame = CGRectMake(round((b.width - w) / 2 * sc) / sc, round((b.height - h) / 2 * sc) / sc, w, h);
    _pic.magnificationFilter = _pic.minificationFilter = fabs(f - round(f)) < 0.004 && f > 0.9 ? kCAFilterNearest : kCAFilterLinear; _msg.frame = CGRectMake(20, b.height / 2 - 40, b.width - 40, 80); [CATransaction commit]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; _msg.contentsScale = self.window.backingScaleFactor; self.needsLayout = YES; }
- (void)message:(NSString *)m { [CATransaction begin]; [CATransaction setDisableActions:YES]; _msg.string = m ?: @""; _pic.hidden = m != nil; [CATransaction commit]; }
- (void)commit { [CATransaction begin]; [CATransaction setDisableActions:YES]; _pic.contents = _s[_si]; [CATransaction commit]; }
- (BOOL)step { double t = mono(); if (![self attach]) { [self message:@"没有画面。请在“终端”里运行：\nsudo …/ku5p-x86-claude/.build/bin/uvcrgb serve"]; _rate = _drate = 0; if (_changed && t - _tStat > 1) { _tStat = t; _changed(); } return NO; }
    uint64_t n = atomic_load(&_h->seq); BOOL neu = NO;
    if (n && n != _seen) { uint64_t from = _seen; const uint8_t *p = _m + DATA + (n % SLOTS) * (size_t)MAXF; if (!from || n - from > 20) from = n - 1; for (uint64_t i = from + 1; i <= n; i++) { const uint8_t *q = _m + DATA + (i % SLOTS) * (size_t)MAXF, *o = _m + DATA + ((i - 1) % SLOTS) * (size_t)MAXF; if (i == 1 || memcmp(q, o, _h->size)) { _diff++; neu = YES; } }
        if (!_seen) neu = YES; _t_seen += n - from; _seen = n; if (neu) { [self load:p w:_h->w h:_h->h]; [self findMode:p]; [self commit]; if (_msg.string && [_msg.string length]) [self message:nil]; _shown++; } }
    if (t - _tStat > 1) { double d = t - _tStat; _rate = d < 3 ? _t_seen / d : 0; _drate = d < 3 ? _diff / d : 0; _t_seen = _diff = 0; _tStat = t; if (_changed) _changed(); }
    return neu; }
- (NSString *)status { NSSize p = self.pictureSize; if (!_h) return @"KU5 HDMI – 没有画面"; return [NSString stringWithFormat:@"KU5 HDMI  %.0f×%.0f  %.0f 帧/秒，变化 %.0f%@", p.width, p.height, _rate, _drate, _grabbed ? (_out.reachable ? @"  ⌨︎ 控制中（⌃⌥ 释放）" : @"  ⌨︎ 控制服务没有应答") : @""]; }
// ---- input
- (void)grab:(BOOL)on { if (on == _grabbed) return; _grabbed = on; if (on) { [self.window makeFirstResponder:self]; CGAssociateMouseAndMouseCursorPosition(false); [NSCursor hide]; _btn = 0; _fx = _fy = 0; }
    else { CGAssociateMouseAndMouseCursorPosition(true); [NSCursor unhide]; for (NSString *c in _down) [_out key:c down:NO]; [_down removeAllObjects]; if (_btn) { _btn = 0; [_out mouse:0 dy:0 buttons:0]; } } if (_changed) _changed(); }
- (void)k:(NSString *)c down:(BOOL)d { if (!c) return; if (d) [_down addObject:c]; else if (![_down containsObject:c]) return; else [_down removeObject:c]; [_out key:c down:d]; }
- (void)keyDown:(NSEvent *)e { if (_grabbed && !(e.modifierFlags & NSEventModifierFlagCommand)) [self k:keyTable()[@(e.keyCode)] down:YES]; }     // (repeated ones, too: a PS/2 keyboard does that itself)
- (void)keyUp:(NSEvent *)e { if (_grabbed) [self k:keyTable()[@(e.keyCode)] down:NO]; }
- (void)flagsChanged:(NSEvent *)e { if (!_grabbed) return; NSUInteger f = e.modifierFlags; if ((f & NSEventModifierFlagControl) && (f & NSEventModifierFlagOption)) { [self grab:NO]; return; }
    static const struct { int code; NSUInteger bit; } M[] = { { 59, 0x1 }, { 56, 0x2 }, { 60, 0x4 }, { 58, 0x20 }, { 61, 0x40 }, { 62, 0x2000 } }; NSArray *N = @[ @"ControlLeft", @"ShiftLeft", @"ShiftRight", @"AltLeft", @"AltRight", @"ControlRight" ];
    if (e.keyCode == 57) { [_out key:@"CapsLock" down:YES]; [_out key:@"CapsLock" down:NO]; return; } for (int i = 0; i < 6; i++) if (e.keyCode == M[i].code) { BOOL d = (f & M[i].bit) != 0; if (d != [_down containsObject:N[i]]) [self k:N[i] down:d]; } }
- (void)move:(NSEvent *)e { if (!_grabbed) return; _fx += e.deltaX; _fy -= e.deltaY; int x = (int)_fx, y = (int)_fy; if (!x && !y) return; _fx -= x; _fy -= y; [_out mouse:x dy:y buttons:_btn]; }
- (void)button:(int)b down:(BOOL)d { if (!_grabbed) return; _btn = d ? _btn | b : _btn & ~b; [_out mouse:0 dy:0 buttons:_btn]; }
- (void)mouseMoved:(NSEvent *)e { [self move:e]; } - (void)mouseDragged:(NSEvent *)e { [self move:e]; } - (void)rightMouseDragged:(NSEvent *)e { [self move:e]; } - (void)otherMouseDragged:(NSEvent *)e { [self move:e]; }
- (void)mouseDown:(NSEvent *)e { [self button:1 down:YES]; } - (void)mouseUp:(NSEvent *)e { [self button:1 down:NO]; } - (void)rightMouseDown:(NSEvent *)e { [self button:2 down:YES]; } - (void)rightMouseUp:(NSEvent *)e { [self button:2 down:NO]; } - (void)otherMouseDown:(NSEvent *)e { [self button:4 down:YES]; } - (void)otherMouseUp:(NSEvent *)e { [self button:4 down:NO]; }
// ---- test: one picture through load, crop and layout into a file
- (int)test:(NSString *)out raw:(NSString *)raw { NSData *d = raw ? [NSData dataWithContentsOfFile:raw] : nil; if (!d) { if (![self attach]) { printf("no pictures\n"); return 1; } d = [NSData dataWithBytes:_m + DATA + (atomic_load(&_h->seq) % SLOTS) * (size_t)MAXF length:1280 * 720 * 3]; } if (d.length != 1280 * 720 * 3) return 1;
    _mode = 0; [self load:d.bytes w:1280 h:720]; [self findMode:d.bytes]; NSSize p = self.pictureSize; [self setFrameSize:p]; [self layout]; IOSurface *s = _s[_si]; const uint8_t *a = d.bytes, *b = s.baseAddress; long bad = 0; for (int y = 0; y < 720; y++) for (int x = 0; x < 1280; x++) { const uint8_t *q = a + (y * 1280 + x) * 3, *r = b + y * s.bytesPerRow + 4 * x; bad += q[0] != r[0] || q[1] != r[1] || q[2] != r[2]; }
    // the same surface through CoreAnimation: for an sRGB monitor the numbers must stay, for a Display P3 one they must be those of CoreGraphics' conversion (gamma and primaries; off by 3 at most)
    int W = p.width, H = p.height; for (int wide = 0; wide < 2; wide++) { id<MTLDevice> dev = MTLCreateSystemDefaultDevice(); MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead; td.storageMode = MTLStorageModeShared; id<MTLTexture> tx = [dev newTextureWithDescriptor:td]; id<MTLCommandQueue> cq = [dev newCommandQueue];
        CGColorSpaceRef to = CGColorSpaceCreateWithName(wide ? kCGColorSpaceDisplayP3 : kCGColorSpaceSRGB), from = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); CARenderer *cr = [CARenderer rendererWithMTLTexture:tx options:@{ kCARendererColorSpace: (__bridge id)to, kCARendererMetalCommandQueue: cq }]; CALayer *l = [CALayer layer]; l.frame = CGRectMake(0, 0, W, H); l.contents = s; l.contentsRect = _pic.contentsRect; l.contentsGravity = kCAGravityResize; l.opaque = YES; l.magnificationFilter = l.minificationFilter = kCAFilterNearest;
        cr.layer = l; cr.bounds = l.frame; [CATransaction flush]; [cr beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL]; [cr addUpdateRect:cr.bounds]; [cr render]; [cr endFrame]; id<MTLCommandBuffer> cb = [cq commandBuffer]; [cb commit]; [cb waitUntilCompleted]; NSMutableData *o = [NSMutableData dataWithLength:W * H * 4], *g = [NSMutableData dataWithLength:W * H * 4]; for (int y = 0; y < H; y++) [tx getBytes:(char *)o.mutableBytes + (H - 1 - y) * W * 4 bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, y, W, 1) mipmapLevel:0];     // (its first row is the lowest one)
        CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, s.baseAddress, s.bytesPerRow * 720, NULL); CGImageRef im = CGImageCreate(1280, 720, 8, 32, s.bytesPerRow, from, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, dp, NULL, false, kCGRenderingIntentRelativeColorimetric); CGContextRef c = CGBitmapContextCreate(g.mutableBytes, W, H, 8, W * 4, to, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst); CGContextSetInterpolationQuality(c, kCGInterpolationNone); CGContextDrawImage(c, CGRectMake(-(1280 - W) / 2, -(720 - H) / 2, 1280, 720), im);
        const uint8_t *u = o.bytes, *v = g.bytes; int mx = 0; long n = 0, ch = 0; for (long i = 0; i < (long)W * H * 4; i++) if (i % 4 != 3) { int e = abs(u[i] - v[i]); mx = MAX(mx, e); n += e > 3; } for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) { const uint8_t *q = d.bytes + (((720 - H) / 2 + y) * 1280 + (1280 - W) / 2 + x) * 3, *w = u + (y * W + x) * 4; ch += abs(q[0] - w[0]) + abs(q[1] - w[1]) + abs(q[2] - w[2]) > 6; }
        printf("compositor, %s monitor: largest difference %d, wrong %ld, changed dots %.0f %%\n", wide ? "P3" : "sRGB", mx, n, 100.0 * ch / (W * H)); bad += n + (wide ? 0 : ch); }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB(); CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, s.baseAddress, s.bytesPerRow * 720, NULL); CGImageRef im = CGImageCreate(1280, 720, 8, 32, s.bytesPerRow, cs, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, dp, NULL, false, kCGRenderingIntentDefault); _pic.contents = (__bridge id)im;
    CGContextRef c = CGBitmapContextCreate(NULL, p.width, p.height, 8, 0, cs, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst); [self.layer renderInContext:c]; CGImageRef o = CGBitmapContextCreateImage(c); [[[[NSBitmapImageRep alloc] initWithCGImage:o] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:out atomically:YES];
    printf("window %.0fx%.0f, wrong dots in the surface: %ld\n", p.width, p.height, bad); return bad != 0; }
@end

// ---------------------------------------------------------------- window, menus, menu bar item
@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation>
@end
@implementation App { NSWindow *_win; View *_v; NSStatusItem *_item; CADisplayLink *_link; }
- (NSMenuItem *)add:(NSMenu *)m title:(NSString *)t sel:(SEL)s key:(NSString *)k { NSMenuItem *i = [m addItemWithTitle:t action:s keyEquivalent:k]; i.target = [self respondsToSelector:s] ? self : nil; return i; }
- (void)fill:(NSMenu *)m { [self add:m title:@"显示 / 隐藏窗口" sel:@selector(toggle:) key:@"h"]; [self add:m title:@"总在最前" sel:@selector(top:) key:@"t"]; [self add:m title:@"裁掉黑边" sel:@selector(crop:) key:@"f"]; [m addItem:NSMenuItem.separatorItem];
    [self add:m title:@"半尺寸" sel:@selector(half:) key:@"0"]; [self add:m title:@"原尺寸" sel:@selector(full:) key:@"1"]; [self add:m title:@"两倍" sel:@selector(twice:) key:@"2"]; [m addItem:NSMenuItem.separatorItem];
    [self add:m title:@"键盘鼠标控制板子（⌃⌥ 释放）" sel:@selector(control:) key:@"k"]; [self add:m title:@"发送 Ctrl+Alt+Del" sel:@selector(cad:) key:@""]; [self add:m title:@"发送 Win 键（Ctrl+Esc）" sel:@selector(winkey:) key:@""]; }
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSMenu *bar = [NSMenu new], *a = [NSMenu new], *v = [[NSMenu alloc] initWithTitle:@"画面"], *w = [[NSMenu alloc] initWithTitle:@"窗口"]; [bar addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = a; [bar addItemWithTitle:@"画面" action:nil keyEquivalent:@""].submenu = v; [bar addItemWithTitle:@"窗口" action:nil keyEquivalent:@""].submenu = w;
    [a addItemWithTitle:@"退出 KU5View" action:@selector(terminate:) keyEquivalent:@"q"]; [self fill:v]; [w addItemWithTitle:@"最小化" action:@selector(performMiniaturize:) keyEquivalent:@"m"]; [w addItemWithTitle:@"关闭（隐藏）" action:@selector(performClose:) keyEquivalent:@"w"]; [w addItemWithTitle:@"全屏" action:@selector(toggleFullScreen:) keyEquivalent:@""]; NSApp.mainMenu = bar;
    _win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO]; _win.releasedWhenClosed = NO; _win.delegate = self; _win.title = @"KU5 HDMI"; _win.contentMinSize = NSMakeSize(240, 150); _win.acceptsMouseMovedEvents = YES; _win.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary; _win.tabbingMode = NSWindowTabbingModeDisallowed;
    _v = [[View alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)]; _v.out = [Sender new]; __weak App *me = self; _v.changed = ^{ [me update]; }; _win.contentView = _v; NSRect s = NSScreen.mainScreen.visibleFrame; [_win setFrameTopLeftPoint:NSMakePoint(NSMaxX(s) - NSWidth(_win.frame) - 16, NSMaxY(s) - 16)]; [_win setFrameAutosaveName:@"ku5view"]; [_win orderFrontRegardless]; [_win makeFirstResponder:_v];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength]; _item.button.title = @"KU5"; NSMenu *m = [NSMenu new]; [self fill:m]; [m addItem:NSMenuItem.separatorItem]; [m addItemWithTitle:@"退出" action:@selector(terminate:) keyEquivalent:@""]; _item.menu = m;
    _link = [_v displayLinkWithTarget:self selector:@selector(tick:)]; [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes]; }
- (void)tick:(CADisplayLink *)l { [_v step]; }
- (void)update { _win.title = _v.status; const char *f = getenv("KU5VIEW_LOG"); if (f) [[NSString stringWithFormat:@"%@ | window %@ | shown %d\n", _win.title, NSStringFromRect(_win.frame), self.visible] writeToFile:@(f) atomically:YES encoding:NSUTF8StringEncoding error:nil]; }     // (KU5VIEW_LOG: the state for a test)
- (BOOL)visible { return _win.visible && !_win.miniaturized; }
- (void)windowDidChangeOcclusionState:(NSNotification *)n { _link.paused = !(_win.occlusionState & NSWindowOcclusionStateVisible); }       // (nothing is computed for a window that nobody sees)
- (void)windowDidResignKey:(NSNotification *)n { [_v grab:NO]; } - (void)windowWillMiniaturize:(NSNotification *)n { [_v grab:NO]; } - (void)windowWillClose:(NSNotification *)n { [_v grab:NO]; }
- (void)applicationWillTerminate:(NSNotification *)n { [_v grab:NO]; [_v.out drain]; }
- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)f { [_win deminiaturize:nil]; [_win makeKeyAndOrderFront:nil]; return NO; }
- (void)toggle:(id)s { if (self.visible) [_win orderOut:nil], [_v grab:NO]; else { [_win deminiaturize:nil]; [_win makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; } }
- (void)top:(id)s { _win.level = _win.level == NSNormalWindowLevel ? NSFloatingWindowLevel : NSNormalWindowLevel; }
- (void)crop:(id)s { _v.crop = !_v.crop; }
- (void)size:(CGFloat)k { NSSize p = _v.pictureSize; NSRect f = _win.frame, r = [_win frameRectForContentRect:NSMakeRect(0, 0, p.width * k, p.height * k)]; CGFloat top = NSMaxY(f); f.size = r.size; f.origin.y = top - r.size.height; [_win setFrame:f display:YES]; }
- (void)half:(id)s { [self size:0.5]; } - (void)full:(id)s { [self size:1]; } - (void)twice:(id)s { [self size:2]; }
- (void)control:(id)s { if (!_v.grabbed) { [_win deminiaturize:nil]; [_win makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; } [_v grab:!_v.grabbed]; }
- (void)cad:(id)s { [_v.out hotkey:@[ @"ControlLeft", @"AltLeft", @"Delete" ]]; } - (void)winkey:(id)s { [_v.out hotkey:@[ @"ControlLeft", @"Escape" ]]; }
- (BOOL)validateMenuItem:(NSMenuItem *)i { if (i.action == @selector(top:)) i.state = _win.level != NSNormalWindowLevel; if (i.action == @selector(crop:)) i.state = _v.crop; if (i.action == @selector(control:)) i.state = _v.grabbed; return YES; }
@end
static int testinput(void) { View *v = [[View alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)]; v.out = [Sender new]; NSWindow *w = [[NSWindow alloc] initWithContentRect:v.frame styleMask:0 backing:NSBackingStoreBuffered defer:YES]; w.contentView = v; __block int mods = 0;
    void (^key)(int, NSString *, BOOL) = ^(int c, NSString *s, BOOL d) { NSEvent *e = [NSEvent keyEventWithType:d ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint modifierFlags:mods timestamp:0 windowNumber:0 context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:c]; if (d) [v keyDown:e]; else [v keyUp:e]; };
    void (^flag)(int, int) = ^(int c, int m) { mods = m; [v flagsChanged:[NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:m timestamp:0 windowNumber:0 context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:c]]; };
    void (^mv)(CGFloat, CGFloat) = ^(CGFloat x, CGFloat y) { CGEventRef c = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, CGPointZero, 0); CGEventSetIntegerValueField(c, kCGMouseEventDeltaX, x); CGEventSetIntegerValueField(c, kCGMouseEventDeltaY, y); [v mouseMoved:[NSEvent eventWithCGEvent:c]]; CFRelease(c); };
    key(0, @"a", YES); key(0, @"a", NO); mv(5, 5);                                   // not switched on: nothing may be sent
    [v grab:YES]; key(4, @"h", YES); key(4, @"h", NO); flag(56, NSEventModifierFlagShift | 2); key(34, @"I", YES); key(34, @"I", NO); flag(56, 0); [v.out drain]; mv(300, -40); [v.out drain]; mv(-3, 7); [v.out drain]; [v button:1 down:YES]; [v button:1 down:NO]; [v.out drain]; key(53, @"", YES);
    flag(59, NSEventModifierFlagControl | 1); flag(58, NSEventModifierFlagControl | NSEventModifierFlagOption | 1 | 0x20); key(0, @"a", YES); [v.out drain]; printf("%s\n", v.grabbed ? "STILL GRABBED" : "released"); return v.grabbed; }
int main(int argc, char **argv) { @autoreleasepool { [NSApplication sharedApplication];
    if (argc > 2 && !strcmp(argv[1], "--test")) return [[[View alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)] test:@(argv[2]) raw:argc > 3 ? @(argv[3]) : nil];
    if (argc > 2 && !strcmp(argv[1], "--testinput")) { PORT = atoi(argv[2]); return testinput(); }
    App *a = [App new]; NSApp.delegate = a; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp run]; } return 0; }
