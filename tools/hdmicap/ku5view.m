// ku5view.m: a window with the live HDMI picture of the board (from the shared memory of "uvcrgb serve"; no root, no camera permission, read only), and - when switched on - the Mac's keyboard and mouse for the board.
//   python3 -B mkview.py            builds .build/KU5View.app          open .build/KU5View.app
//   Cmd-K   control on and off (off at the start). While it is on and the window is in front, all keys go to the board, and the pointer of the PC goes where the Mac's pointer is over the picture (which is not
//           drawn there, so there is one pointer); it leaves the window like any other.        Combinations with Cmd stay with the Mac.
//   Cmd-G   game mode: the pointer is captured, the board gets its movement (for programs that read nothing else). Control+Option leaves it.
//   ku5view --test <out.png> [raw picture 1280x720]   draws one picture (of the shared memory, or a file with the same order of bytes: blue, green, red) through the same path into a file and checks that every dot is right
//   test_view.m drives keys, pointer and menus without a window on the screen (for test_view.py)
#import <Accelerate/Accelerate.h>
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <Metal/Metal.h>
#import <QuartzCore/CARenderer.h>
#import <QuartzCore/QuartzCore.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include "hdmishm.h"
static double mono(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static const size_t MAPSZ = 16384 + 32 * (size_t)(1920 * 1080 * 3);
static int PORT = 8652, VPORT = 8653; static const char *SHM = "/ku5hdmi";
static BOOL TEST; static NSUInteger TESTMODS;                          // (test_view.m: no window, the user's pointer is left alone, the modifier keys are those of the test)

// ---------------------------------------------------------------- the host program (tools/ku5_server.py): takes JSON datagrams on UDP port 8653, a line each, and tells the state of the PC:
//   {"k":"KeyA","d":1}   {"x":400,"y":300,"b":0}   {"dx":3,"dy":-2,"dz":0,"b":1}   {"release":1}   {"state":1} -> {"v":2,"w":800,"h":600,"leds":2,"mouse":true, ...}
// If nobody answers there, the old way: one HTTP request after the other to port 8652, with keys and movement only
typedef enum { NOBODY, DATAGRAMS, HTTP } Way;
@interface Host : NSObject
@property(atomic) BOOL reachable;                                                                 // somebody answers
@property(nonatomic) BOOL http; @property(nonatomic, copy) void (^news)(void);                    // the old way; called with every state that comes, and when the answers stop
@property(nonatomic, readonly) int v, w, h, leds; @property(nonatomic, readonly) BOOL mouse;      // the PC: version of the link, size of its picture, LEDs of the keyboard (4: Caps Lock), it listens to the mouse
- (void)find:(void (^)(Way))then;                                                                 // who is there? Answered in a millisecond as a rule; after 3 s if somebody has the port and is silent
- (void)ask;                                                                                      // for the state
- (void)key:(NSString *)code down:(BOOL)d;
- (void)toX:(int)x y:(int)y;                                                                      // the pointer goes to this dot of the PC's picture ...
- (void)byX:(int)x y:(int)y;                                                                      // ... or by so much, right and up are positive.   Movement: at once, but not more often than every 4 ms
- (void)buttons:(int)b; - (void)wheel:(int)steps;                                                 // 1 left, 2 right, 4 middle; steps away from the user are positive.   At once, after the movement so far
- (void)release:(NSSet<NSString *> *)down;                                                        // all keys and buttons up; the next position is sent even if it is the same
- (void)press:(NSArray<NSString *> *)keys;                                                        // together, then up again
- (void)drain;                                                                                    // before the program ends
@end
static int num(id o) { return [o isKindOfClass:NSNumber.class] ? [o intValue] : 0; }
static struct sockaddr_in local(int port) { return (struct sockaddr_in){ .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) }; }
@implementation Host { NSMutableArray *_q, *_then; NSArray *_combo; dispatch_queue_t _w1; dispatch_source_t _rd, _tm; BOOL _busy, _armed, _knocks; int _s, _b, _x, _y, _dx, _dy; enum { NONE, TO, BY } _mv; double _tMove, _tAsk, _tLast, _tHeard, _tFind; }
- (instancetype)init { self = [super init]; _q = [NSMutableArray new]; _then = [NSMutableArray new]; _w1 = dispatch_queue_create("ku5.input", DISPATCH_QUEUE_SERIAL); _reachable = YES; _x = -1; __weak Host *me = self;
    struct sockaddr_in a = local(VPORT); _s = socket(AF_INET, SOCK_DGRAM, 0); fcntl(_s, F_SETFD, FD_CLOEXEC); fcntl(_s, F_SETFL, O_NONBLOCK); connect(_s, (struct sockaddr *)&a, sizeof a);      // (connected: a port without a listener is told)
    _rd = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _s, 0, dispatch_get_main_queue()); dispatch_source_set_event_handler(_rd, ^{ [me hear]; }); dispatch_resume(_rd);
    _tm = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_main_queue()); dispatch_source_set_event_handler(_tm, ^{ [me late]; }); dispatch_resume(_tm); return self; }
// ---- datagrams
- (void)say:(NSString *)m { const char *c = m.UTF8String; for (int i = 0; i < 5 && send(_s, c, strlen(c), 0) < 0; i++) { if (errno == ENOBUFS || errno == EAGAIN) usleep(300); else if (errno != ECONNREFUSED && errno != EINTR) break; } }     // (refused: that was the one before)
- (void)hear { char b[2048]; ssize_t n; while ((n = recv(_s, b, sizeof b, 0)) >= 0 || errno == ECONNREFUSED || errno == EINTR) { if (n < 0) { if (errno == ECONNREFUSED) [self silence]; continue; }
        NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:b length:n] options:0 error:nil]; if (![d isKindOfClass:NSDictionary.class] || !d[@"w"]) continue;
        _v = num(d[@"v"]); _w = num(d[@"w"]); _h = num(d[@"h"]); _leds = num(d[@"leds"]); _mouse = !d[@"mouse"] || num(d[@"mouse"]); _tAsk = 0; _tHeard = mono(); if (!_http) self.reachable = YES;
        if (_then.count) [self found:DATAGRAMS]; if (_news) _news(); } }
- (void)silence { if (_then.count) [self knock]; else if (!_http && self.reachable) { self.reachable = NO; if (_news) _news(); } }
- (void)ask { double t = mono(); if (!_tAsk || t - _tLast > 1) _tAsk = t; else if (t - _tAsk > 1.5 && !_then.count) [self silence]; _tLast = t; [self say:@"{\"state\":1}"]; }                    // (_tAsk: the first question without an answer)
- (void)find:(void (^)(Way))then { [_then addObject:[then copy]]; if (_then.count == 1) { _tFind = mono(); [self seek]; } }
- (void)seek { if (!_then.count) return; if (mono() - _tFind > 3) { [self knock]; return; } [self ask]; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self seek]; }); }
- (void)found:(Way)w { NSArray *a = _then; _then = [NSMutableArray new]; for (void (^b)(Way) in a) b(w); }
- (void)knock { if (_knocks) return; _knocks = YES; dispatch_async(_w1, ^{ BOOL ok = NO; struct sockaddr_in a = local(PORT); int s = socket(AF_INET, SOCK_STREAM, 0); fcntl(s, F_SETFL, O_NONBLOCK);                       // is there an HTTP server?
        if (!connect(s, (struct sockaddr *)&a, sizeof a)) ok = YES; else if (errno == EINPROGRESS) { struct pollfd p = { s, POLLOUT, 0 }; int e = 1; socklen_t z = sizeof e; ok = poll(&p, 1, 500) > 0 && !getsockopt(s, SOL_SOCKET, SO_ERROR, &e, &z) && !e; } close(s);
        dispatch_async(dispatch_get_main_queue(), ^{ self->_knocks = NO; if (self->_then.count) [self found:ok ? HTTP : NOBODY]; }); }); }
// ---- movement: what has not been sent yet waits for its time, a later position takes its place, a later step is added
- (void)soon { double t = mono(), d = _tMove + 0.004 - t; if (d <= 0) [self flush]; else if (!_armed) { _armed = YES; dispatch_source_set_timer(_tm, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * 1e9)), DISPATCH_TIME_FOREVER, 0); } }
- (void)late { _armed = NO; if (_mv != NONE) [self soon]; }
- (void)flush { if (_mv == NONE) return; if (_mv == TO) [self say:[NSString stringWithFormat:@"{\"x\":%d,\"y\":%d,\"b\":%d}", _x, _y, _b]]; else [self say:[NSString stringWithFormat:@"{\"dx\":%d,\"dy\":%d,\"dz\":0,\"b\":%d}", _dx, _dy, _b]]; _mv = NONE; _dx = _dy = 0; _tMove = mono(); }
- (void)toX:(int)x y:(int)y { if (_http || (x == _x && y == _y)) return; if (_mv == BY) [self flush]; _x = x; _y = y; _mv = TO; [self soon]; }
- (void)byX:(int)x y:(int)y { if (_http) { [self put:[@{ @"t": @"m", @"dx": @(x), @"dy": @(y), @"b": @(_b) } mutableCopy]]; return; } if (_mv == TO) [self flush]; _x = -1; _dx += x; _dy += y; _mv = BY; [self soon]; }
- (void)buttons:(int)b { [self flush]; _b = b; if (_http) [self put:[@{ @"t": @"m", @"dx": @0, @"dy": @0, @"b": @(b) } mutableCopy]]; else [self say:_x < 0 ? [NSString stringWithFormat:@"{\"dx\":0,\"dy\":0,\"dz\":0,\"b\":%d}", b] : [NSString stringWithFormat:@"{\"x\":%d,\"y\":%d,\"b\":%d}", _x, _y, b]]; }
- (void)wheel:(int)n { [self flush]; if (_http) [self put:[@{ @"t": @"m", @"dx": @0, @"dy": @0, @"dz": @(n), @"b": @(_b) } mutableCopy]]; else [self say:[NSString stringWithFormat:@"{\"dx\":0,\"dy\":0,\"dz\":%d,\"b\":%d}", n, _b]]; }
// ---- keys
- (void)key:(NSString *)c down:(BOOL)d by:(BOOL)http { if (http) [self put:[@{ @"t": @"k", @"c": c, @"d": @(d ? 1 : 0) } mutableCopy]]; else [self say:[NSString stringWithFormat:@"{\"k\":\"%@\",\"d\":%d}", c, d]]; }
- (void)key:(NSString *)c down:(BOOL)d { [self key:c down:d by:_http]; }
- (void)release:(NSSet *)down { [self flush]; if (_http) { for (NSString *c in down) [self key:c down:NO]; if (_b) [self buttons:0]; } else [self say:@"{\"release\":1}"]; _b = 0; _x = -1; }
- (void)press:(NSArray *)k { void (^go)(Way) = ^(Way w) { if (w == NOBODY) { if (!TEST) NSBeep(); } else if (w == HTTP) [self put:[@{ @"keys": k, @"hold": @0.08 } mutableCopy]]; else { [self lift]; self->_combo = k; for (NSString *c in k) [self key:c down:YES by:NO];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (self->_combo == k) [self lift]; }); } };
    if (_tHeard && mono() - _tHeard < 1) go(DATAGRAMS); else [self find:go]; }
- (void)lift { for (NSString *c in _combo.reverseObjectEnumerator) [self key:c down:NO by:NO]; _combo = nil; }
// ---- the old way
- (BOOL)post:(NSString *)path body:(NSString *)b {
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1; struct sockaddr_in a = local(PORT); struct timeval tv = { 2, 0 };
    if (s < 0) return NO; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one); setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); BOOL ok = NO;
    if (!connect(s, (struct sockaddr *)&a, sizeof a)) { NSString *m = [NSString stringWithFormat:@"POST %@ HTTP/1.0\r\nContent-Type: application/json\r\nContent-Length: %lu\r\n\r\n%@", path, (unsigned long)[b lengthOfBytesUsingEncoding:NSUTF8StringEncoding], b]; const char *c = m.UTF8String; char r[512];
        ok = send(s, c, strlen(c), 0) == (ssize_t)strlen(c) && recv(s, r, sizeof r, 0) > 12 && r[9] == '2'; }
    close(s); return ok; }
- (void)put:(NSMutableDictionary *)e { @synchronized (_q) { NSMutableDictionary *l = _q.lastObject;      // (movements that have not been sent yet are added up)
        if ([e[@"t"] isEqual:@"m"] && [l[@"t"] isEqual:@"m"] && [l[@"b"] isEqual:e[@"b"]] && !l[@"dz"] && !e[@"dz"]) { l[@"dx"] = @([l[@"dx"] intValue] + [e[@"dx"] intValue]); l[@"dy"] = @([l[@"dy"] intValue] + [e[@"dy"] intValue]); } else [_q addObject:e];
        if (!_busy) { _busy = YES; dispatch_async(_w1, ^{ [self work]; }); } } }
- (void)work { for (;;) { NSMutableDictionary *e; @synchronized (_q) { if (!_q.count) { _busy = NO; return; } e = _q[0];
            if ([e[@"t"] isEqual:@"m"] && (abs([e[@"dx"] intValue]) > 127 || abs([e[@"dy"] intValue]) > 127)) {  // (a mouse packet holds 127 at most)
                int x = [e[@"dx"] intValue], y = [e[@"dy"] intValue], n = (MAX(abs(x), abs(y)) + 126) / 127, px = x / n, py = y / n; e[@"dx"] = @(x - px); e[@"dy"] = @(y - py); e = [@{ @"t": @"m", @"dx": @(px), @"dy": @(py), @"b": e[@"b"] } mutableCopy]; } else [_q removeObjectAtIndex:0]; }
        NSString *path = e[@"keys"] ? @"/hotkey" : @"/hid"; NSData *d = [NSJSONSerialization dataWithJSONObject:e options:0 error:nil]; BOOL ok = [self post:path body:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]]; if (_http) self.reachable = ok;
        if (!ok) @synchronized (_q) { [_q removeAllObjects]; } } }
- (void)drain { [self lift]; for (int i = 0; i < 500; i++) { @synchronized (_q) { if (!_busy) return; } usleep(10000); } }
@end
static NSDictionary<NSNumber *, NSString *> *keyTable(void) { static NSDictionary *t; if (!t) t = @{   // key code of the Mac -> name of the key in the browser standard
    @0: @"KeyA", @1: @"KeyS", @2: @"KeyD", @3: @"KeyF", @4: @"KeyH", @5: @"KeyG", @6: @"KeyZ", @7: @"KeyX", @8: @"KeyC", @9: @"KeyV", @11: @"KeyB", @12: @"KeyQ", @13: @"KeyW", @14: @"KeyE", @15: @"KeyR", @16: @"KeyY", @17: @"KeyT", @31: @"KeyO", @32: @"KeyU", @34: @"KeyI", @35: @"KeyP",
    @37: @"KeyL", @38: @"KeyJ", @40: @"KeyK", @45: @"KeyN", @46: @"KeyM", @18: @"Digit1", @19: @"Digit2", @20: @"Digit3", @21: @"Digit4", @23: @"Digit5", @22: @"Digit6", @26: @"Digit7", @28: @"Digit8", @25: @"Digit9", @29: @"Digit0", @24: @"Equal", @27: @"Minus", @30: @"BracketRight", @33: @"BracketLeft",
    @39: @"Quote", @41: @"Semicolon", @42: @"Backslash", @43: @"Comma", @44: @"Slash", @47: @"Period", @50: @"Backquote", @10: @"Backquote", @36: @"Enter", @48: @"Tab", @49: @"Space", @51: @"Backspace", @53: @"Escape", @117: @"Delete", @114: @"Insert", @115: @"Home", @119: @"End", @116: @"PageUp", @121: @"PageDown",
    @123: @"ArrowLeft", @124: @"ArrowRight", @125: @"ArrowDown", @126: @"ArrowUp", @122: @"F1", @120: @"F2", @99: @"F3", @118: @"F4", @96: @"F5", @97: @"F6", @98: @"F7", @100: @"F8", @101: @"F9", @109: @"F10", @103: @"F11", @111: @"F12",
    @82: @"Numpad0", @83: @"Numpad1", @84: @"Numpad2", @85: @"Numpad3", @86: @"Numpad4", @87: @"Numpad5", @88: @"Numpad6", @89: @"Numpad7", @91: @"Numpad8", @92: @"Numpad9", @65: @"NumpadDecimal", @67: @"NumpadMultiply", @69: @"NumpadAdd", @75: @"NumpadDivide", @78: @"NumpadSubtract", @76: @"NumpadEnter", @81: @"Equal",
    @71: @"NumLock", @105: @"PrintScreen", @107: @"ScrollLock", @113: @"Pause", @110: @"ContextMenu" };      // (the last row: Clear, F13, F14, F15 where a PC keyboard has Num Lock, Print Screen, Scroll Lock, Pause; the menu key of one)
    return t; }

// ---------------------------------------------------------------- where the scaler of the board (soc/pc_video_scaler_720p.sv) puts a picture of w x h dots in its frame of 1280x720
typedef struct { int zx, zy, x0, y0, w, h; } Place;                   // enlargement; first dot and size in the frame
static Place place(int w, int h) { int z = w <= 426 && h <= 240 ? 3 : w <= 640 && h <= 360 ? 2 : 1, zx = z == 1 && h > w && w <= 640 ? 2 : z, n = z > 1 ? h * z : h > 720 ? h - h / 16 : h; return (Place){ zx, z, (1280 - w * zx) / 2, n <= 720 ? (720 - n) / 2 : 0, w * zx, MIN(n, 720) }; }
static BOOL dotAt(int w, int h, int X, int Y, int *x, int *y) {       // dot X, Y of the frame -> dot of the picture (the nearest one, if the result is NO: beside the picture)
    Place p = place(w, h); int r = MAX(0, Y - p.y0) / p.zy; if (h > 720) r += r / 15; *x = MIN(MAX(0, X - p.x0) / p.zx, w - 1); *y = MIN(r, h - 1);     // (more than 720 rows: rows 15, 31, 47 ... are left out)
    return X >= p.x0 && X < p.x0 + p.w && Y >= p.y0 && Y < p.y0 + p.h; }

// ---------------------------------------------------------------- the picture
static const int MODES[][2] = { { 512, 384 }, { 640, 400 }, { 640, 480 }, { 720, 400 }, { 800, 600 }, { 960, 600 }, { 960, 720 }, { 1024, 720 }, { 1280, 700 }, { 1280, 720 } };   // (the board centres its pictures)
@interface View : NSView
@property(nonatomic) BOOL crop; @property(nonatomic) Host *host; @property(nonatomic, copy) void (^changed)(void);
@property(nonatomic, readonly) BOOL on, held, live;                   // control is switched on; the pointer is captured; events go to the board now
@property(nonatomic) BOOL active;                                     // the window has the keyboard
- (BOOL)step; - (void)control:(BOOL)on game:(BOOL)g; - (void)leave; - (void)letGo; - (void)news; - (NSString *)status; - (NSSize)pictureSize;
@end
@implementation View { int _fd; uint8_t *_m; Head *_h; uint64_t _seen, _shown, _diff, _t_seen, _t_diff; double _tryAt, _tStat, _rate, _drate, _smallSince; CALayer *_pic; CATextLayer *_msg; NSMutableArray<IOSurface *> *_s; int _si, _w, _hh, _mode; uint64_t _last;
    NSMutableSet *_down; NSTrackingArea *_area; NSPoint _at; CGFloat _fx, _fy, _wheel; int _btn, _told; double _tPoll; NSRect _blank; BOOL _ready, _old, _game, _was, _in, _skip, _hold, _caps, _capsAsk, _sized; }
- (instancetype)initWithFrame:(NSRect)f { self = [super initWithFrame:f]; self.wantsLayer = YES; self.layer.backgroundColor = CGColorGetConstantColor(kCGColorBlack); _pic = [CALayer layer]; _pic.contentsGravity = kCAGravityResize; _pic.opaque = YES; [self.layer addSublayer:_pic];
    _msg = [CATextLayer layer]; _msg.fontSize = 13; _msg.alignmentMode = kCAAlignmentCenter; _msg.wrapped = YES; _msg.foregroundColor = CGColorCreateGenericRGB(0.85, 0.9, 1, 1); _msg.contentsScale = 2; [self.layer addSublayer:_msg]; _s = [NSMutableArray new]; _down = [NSMutableSet new]; _crop = YES; _mode = 9; _fd = -1; return self; }
- (BOOL)isFlipped { return NO; } - (BOOL)acceptsFirstResponder { return YES; } - (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)detach { if (_m) munmap(_m, MAPSZ); _m = NULL; _h = NULL; _seen = 0; }
- (BOOL)attach { if (_h && mono() - _h->beat < 2) return YES; double t = mono(); if (t < _tryAt) return NO; _tryAt = t + 1; [self detach]; int f = shm_open(SHM, O_RDONLY, 0); if (f < 0) return NO;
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
- (void)layout { [super layout]; NSSize b = self.bounds.size, p = self.pictureSize; CGFloat k = MIN(b.width / p.width, b.height / p.height), sc = self.window && !TEST ? self.window.backingScaleFactor : 1, f = k * sc; [CATransaction begin]; [CATransaction setDisableActions:YES];
    int W = _w ? _w : 1280, H = _hh ? _hh : 720; _pic.contentsRect = CGRectMake((W - p.width) / 2 / W, (H - p.height) / 2 / H, p.width / W, p.height / H); CGFloat w = round(p.width * k * sc) / sc, h = round(p.height * k * sc) / sc; _pic.frame = CGRectMake(round((b.width - w) / 2 * sc) / sc, round((b.height - h) / 2 * sc) / sc, w, h);
    _pic.magnificationFilter = _pic.minificationFilter = fabs(f - round(f)) < 0.004 && f > 0.9 ? kCAFilterNearest : kCAFilterLinear; _msg.frame = CGRectMake(20, b.height / 2 - 40, b.width - 40, 80); [CATransaction commit]; [self cursor]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; _msg.contentsScale = self.window.backingScaleFactor; self.needsLayout = YES; }
- (void)message:(NSString *)m { [CATransaction begin]; [CATransaction setDisableActions:YES]; _msg.string = m ?: @""; _pic.hidden = m != nil; [CATransaction commit]; [self cursor]; }
- (void)commit { [CATransaction begin]; [CATransaction setDisableActions:YES]; _pic.contents = _s[_si]; [CATransaction commit]; }
- (BOOL)step { double t = mono(); if (self.live && !_host.http && t - _tPoll > 0.2) { _tPoll = t; [_host ask]; }                    // (the size of the PC's picture may change at any time)
    if (![self attach]) { [self message:@"没有画面。请在“终端”里运行：\nsudo …/ku5p-x86-claude/.build/bin/uvcrgb serve"]; _rate = _drate = 0; if (_changed && t - _tStat > 1) { _tStat = t; _changed(); } return NO; }
    uint64_t n = atomic_load(&_h->seq); BOOL neu = NO;
    if (n && n != _seen) { uint64_t from = _seen; const uint8_t *p = _m + DATA + (n % SLOTS) * (size_t)MAXF; if (!from || n - from > 20) from = n - 1; for (uint64_t i = from + 1; i <= n; i++) { const uint8_t *q = _m + DATA + (i % SLOTS) * (size_t)MAXF, *o = _m + DATA + ((i - 1) % SLOTS) * (size_t)MAXF; if (i == 1 || memcmp(q, o, _h->size)) { _diff++; neu = YES; } }
        if (!_seen) neu = YES; _t_seen += n - from; _seen = n; if (neu) { [self load:p w:_h->w h:_h->h]; [self findMode:p]; [self commit]; if (_msg.string && [_msg.string length]) [self message:nil]; _shown++; } }
    if (t - _tStat > 1) { double d = t - _tStat; _rate = d < 3 ? _t_seen / d : 0; _drate = d < 3 ? _diff / d : 0; _t_seen = _diff = 0; _tStat = t; if (_changed) _changed(); }
    return neu; }
- (NSString *)status { NSSize p = self.pictureSize; NSString *s = _h ? [NSString stringWithFormat:@"KU5 HDMI  %.0f×%.0f  %.0f 帧/秒，变化 %.0f", p.width, p.height, _rate, _drate] : @"KU5 HDMI – 没有画面"; if (!_on) return s;      // (the control first: a narrow window cuts the end off)
    return [NSString stringWithFormat:@"⌨︎ %@ – %@", !_active ? @"控制暂停，点一下窗口继续" : !_ready ? @"正在连接控制服务" : !_host.reachable ? @"控制服务没有应答" : !_host.http && _host.v < 1 ? @"板子没有应答" : _old ? @"控制中，⌃⌥ 释放" : _game ? @"游戏模式，⌃⌥ 退出" : @"控制中，⌘K 关闭", s]; }
// ---- control.  Switched on (_on), the window in front (_active) and somebody there (_ready): events go to the board (live). Then either the pointer is free and its place counts, or it is captured (_held): game mode, or
// the old way (_old), which knows no places
#define MODS (NSEventModifierFlagShift | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand)
static NSUInteger modifiers(void) { return TEST ? TESTMODS : NSEvent.modifierFlags; }
- (BOOL)live { return _on && _active && _ready; }
- (void)control:(BOOL)on game:(BOOL)g { g = g && on && (!_ready || _host.reachable); if (on == _on && g == _game) return; BOOL start = on && !_on; _on = on; _game = g; if (!on) _ready = _old = NO; [self apply]; if (start) { __weak View *me = self; [_host find:^(Way w) { [me begin:w]; }]; } }
- (void)begin:(Way)w { if (!_on || _ready) return; _host.http = w == HTTP; _host.reachable = w != NOBODY; _old = w == HTTP || (w == DATAGRAMS && _host.v == 1 && _host.w < 1); if (w == NOBODY) _game = NO; _ready = YES; [self wake:YES]; [self apply]; }   // (version 1 of the link does not tell the size of the picture; the pointer is not captured for nobody)
- (void)setActive:(BOOL)a { if (a == _active) return; _active = a; if (!a) { _game = NO; if (_old || !_ready) _on = _ready = _old = NO; } else if (_on && _ready) [self wake:NO]; [self apply]; }
// the window has the keyboard (again): modifier keys that are down were meant for the Mac; Caps Lock of the PC as the Mac's light, if that has changed meanwhile
- (void)wake:(BOOL)first { NSUInteger f = modifiers(); BOOL c = (f & NSEventModifierFlagCapsLock) != 0; _hold = (f & MODS) != 0; _capsAsk = _capsAsk || first || c != _caps; _caps = c; if (!_host.http) [_host ask]; }
- (void)apply { BOOL live = self.live, held = live && (_game || _old); if (_was && !(live && held == _held)) { [_host release:_down]; [_down removeAllObjects]; _btn = 0; } if (held != _held) { _held = held; [self capture]; }
    if (live && !_was) [self.window makeFirstResponder:self]; _was = live; [self cursor]; if (live && !held) { _in = NO; [self aim:self.mouse]; } if (_changed) _changed(); }
- (void)leave { [self control:!_old game:NO]; }                         // out of the game mode; the old way ends altogether
- (void)letGo { if (_down.count || _btn) [_host release:_down]; [_down removeAllObjects]; _btn = 0; }
- (void)news { if (_capsAsk && self.live && !_host.http && _host.w > 0) { _capsAsk = NO; if (_caps != ((_host.leds & 4) != 0)) [self capsLock]; } [self cursor]; int t = _host.reachable + 2 * (_host.v > 0); if (_changed && t != _told) { _told = t; _changed(); }
    if (_host.w > 0 && !_sized && self.live && !_held) { _in = NO; [self aim:self.mouse]; } _sized = _host.w > 0; }
// ---- the pointer
- (NSPoint)mouse { return TEST ? _at : [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil]; }
- (int)dot:(NSPoint)p x:(int *)x y:(int *)y {                          // a point of the view -> dot of the PC's picture. 1: over it; 0: beside it, the nearest dot; -1: there is no picture, or its size is not known
    int w = _host.w, h = _host.h; if (w < 1 || h < 1 || !_h || _pic.hidden) return -1; NSRect f = _pic.frame; NSSize c = self.pictureSize; double W = _w ?: 1280, H = _hh ?: 720;
    double u = (p.x - NSMinX(f)) / NSWidth(f), v = (NSMaxY(f) - p.y) / NSHeight(f);                                          // (AppKit: the pointer in the uppermost row has y = the height, in the lowest one y = 1)
    return dotAt(w, h, (int)floor((u * c.width + (W - c.width) / 2) * 1280 / W + 1e-6), (int)floor((v * c.height + (H - c.height) / 2) * 720 / H + 1e-6), x, y) && u >= 0 && u < 1 && v >= 0 && v < 1; }
- (NSRect)area { Place q = place(_host.w, _host.h); NSRect f = _pic.frame; NSSize c = self.pictureSize; double W = _w ?: 1280, H = _hh ?: 720, kx = NSWidth(f) / c.width, ky = NSHeight(f) / c.height;          // the PC's picture in the view
    return NSIntersectionRect(f, NSMakeRect(NSMinX(f) + (q.x0 * W / 1280 - (W - c.width) / 2) * kx, NSMaxY(f) - ((q.y0 + q.h) * H / 720 - (H - c.height) / 2) * ky, q.w * W / 1280 * kx, q.h * H / 720 * ky)); }
- (BOOL)hides { return self.live && !_held && _host.reachable && _host.mouse && _host.w > 0 && _host.h > 0 && _h && !_pic.hidden; }      // (a PC that does not listen to its mouse shows no pointer: the Mac's stays)
- (void)cursor { NSRect r = self.hides ? self.area : NSZeroRect; if (NSEqualRects(r, _blank)) return; _blank = r; [self.window invalidateCursorRectsForView:self]; if (NSIsEmptyRect(r) && !TEST) [NSCursor.arrowCursor set]; }      // (a window without the keyboard has no cursor areas: the arrow at once)
- (void)resetCursorRects { static NSCursor *none; if (!none) { NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:16 pixelsHigh:16 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:64 bitsPerPixel:32];
        memset(b.bitmapData, 0, 16 * 64); NSImage *i = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)]; [i addRepresentation:b]; none = [[NSCursor alloc] initWithImage:i hotSpot:NSZeroPoint]; } BOOL b = NSIsEmptyRect(_blank); [self addCursorRect:b ? self.bounds : _blank cursor:b ? NSCursor.arrowCursor : none]; }
- (void)capture { _fx = _fy = 0; _skip = NO; if (TEST) return; if (!_held) { CGAssociateMouseAndMouseCursorPosition(true); [NSCursor unhide]; return; }
    if (!NSPointInRect(self.mouse, NSInsetRect(self.bounds, 12, 12))) { NSPoint p = [self.window convertPointToScreen:[self convertPoint:NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds)) toView:nil]];       // (clicks have to hit the view)
        CGWarpMouseCursorPosition(CGPointMake(p.x, NSMaxY(NSScreen.screens[0].frame) - p.y)); _skip = YES; }              // (the next event contains this jump)
    CGAssociateMouseAndMouseCursorPosition(false); [NSCursor hide]; }
- (BOOL)aim:(NSPoint)p { int x, y, k = [self dot:p x:&x y:&y]; if (k > 0 || (k == 0 && (_in || _btn))) [_host toX:x y:y]; _in = k > 0; return _in; }                       // (leaving the picture: to its edge; with a button down also from outside)
- (BOOL)aimBy:(NSEvent *)e { return [self aim:[self convertPoint:e.locationInWindow fromView:nil]]; }
- (void)moved:(NSEvent *)e { if (!self.live) return; if (!_held) { [self aimBy:e]; return; } if (_skip) { _skip = NO; return; } _fx += e.deltaX; _fy -= e.deltaY; int x = (int)_fx, y = (int)_fy; if (x || y) { _fx -= x; _fy -= y; [_host byX:x y:y]; } }
- (void)button:(int)b down:(BOOL)d by:(NSEvent *)e { if (!self.live || (!d && !(_btn & b))) return; if (!_held && ![self aimBy:e] && d && !_btn) return;                           // (a click beside the picture is not for the PC)
    if (d) [self mods:e.modifierFlags press:YES]; _btn = d ? _btn | b : _btn & ~b; [_host buttons:_btn]; }
- (void)scrollWheel:(NSEvent *)e { if (!self.live || !(_held || _in)) return; double d = e.scrollingDeltaY; int n = (d > 0) - (d < 0);                                          // (a wheel with notches: one event for each)
    if (e.hasPreciseScrollingDeltas) { if (e.phase & NSEventPhaseBegan) _wheel = 0; _wheel += d / 40; n = (int)_wheel; _wheel -= n; } if (n) [_host wheel:n]; }                   // (a trackpad: 40 points are a step)
- (void)updateTrackingAreas { [super updateTrackingAreas]; if (_area) return; _area = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]; [self addTrackingArea:_area]; }
- (void)mouseEntered:(NSEvent *)e { if (self.live && !_held) [self aimBy:e]; } - (void)mouseExited:(NSEvent *)e { if (self.live && !_held) [self aimBy:e]; }
- (void)mouseMoved:(NSEvent *)e { [self moved:e]; } - (void)mouseDragged:(NSEvent *)e { [self moved:e]; } - (void)rightMouseDragged:(NSEvent *)e { [self moved:e]; } - (void)otherMouseDragged:(NSEvent *)e { [self moved:e]; }
- (void)mouseDown:(NSEvent *)e { [self button:1 down:YES by:e]; } - (void)mouseUp:(NSEvent *)e { [self button:1 down:NO by:e]; } - (void)rightMouseDown:(NSEvent *)e { [self button:2 down:YES by:e]; } - (void)rightMouseUp:(NSEvent *)e { [self button:2 down:NO by:e]; }
- (void)otherMouseDown:(NSEvent *)e { if (e.buttonNumber == 2) [self button:4 down:YES by:e]; } - (void)otherMouseUp:(NSEvent *)e { if (e.buttonNumber == 2) [self button:4 down:NO by:e]; }
// ---- the keys
- (void)k:(NSString *)c down:(BOOL)d { if (d) [_down addObject:c]; else if ([_down containsObject:c]) [_down removeObject:c]; else return; [_host key:c down:d]; }
- (void)capsLock { [_host key:@"CapsLock" down:YES]; [_host key:@"CapsLock" down:NO]; }
- (void)mods:(NSUInteger)f press:(BOOL)p {                             // Shift, Control, Option at the PC as in f; p = NO: only what is no longer down goes up
    static const struct { NSUInteger any, bit[2]; } M[] = { { NSEventModifierFlagShift, { 2, 4 } }, { NSEventModifierFlagControl, { 1, 0x2000 } }, { NSEventModifierFlagOption, { 0x20, 0x40 } } }; static NSString *const N[][2] = { { @"ShiftLeft", @"ShiftRight" }, { @"ControlLeft", @"ControlRight" }, { @"AltLeft", @"AltRight" } };
    for (int i = 0; i < 3; i++) for (int r = 0; r < 2; r++) { BOOL side = (f & M[i].bit[r]) || (!r && !(f & (M[i].bit[0] | M[i].bit[1]))), d = !(f & NSEventModifierFlagCommand) && (f & M[i].any) && side; if (d != [_down containsObject:N[i][r]] && (p || !d)) [self k:N[i][r] down:d]; } }     // (events of other programs may not tell the side)
- (void)keyDown:(NSEvent *)e { NSString *c = keyTable()[@(e.keyCode)]; if (!c || !self.live || (e.modifierFlags & NSEventModifierFlagCommand)) return; [self mods:e.modifierFlags press:YES]; [self k:c down:YES]; }     // (repeated ones, too: a PS/2 keyboard does that itself)
- (void)keyUp:(NSEvent *)e { NSString *c = keyTable()[@(e.keyCode)]; if (c && self.live) [self k:c down:NO]; }
- (void)flagsChanged:(NSEvent *)e { NSUInteger f = e.modifierFlags; if (!self.live) return; BOOL caps = (f & NSEventModifierFlagCapsLock) != 0; if (caps != _caps) { _caps = caps; [self capsLock]; }
    if (_held && (f & NSEventModifierFlagControl) && (f & NSEventModifierFlagOption)) { _hold = YES; [self leave]; return; }
    if (f & NSEventModifierFlagCommand) { for (NSString *c in _down.allObjects) [self k:c down:NO]; _hold = YES; return; }              // (macOS does not tell when keys go up while Cmd is down)
    if (!(f & MODS)) _hold = NO; [self mods:f press:!_hold]; }                                                                              // (_hold: what was pressed together with Cmd, or to leave the game mode, is not for the PC)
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
    [self add:m title:@"半尺寸" sel:@selector(half:) key:@"0"]; [self add:m title:@"原尺寸" sel:@selector(full:) key:@"1"]; [self add:m title:@"两倍" sel:@selector(twice:) key:@"2"]; }
- (void)steer:(NSMenu *)m { [self add:m title:@"键盘鼠标控制板子" sel:@selector(control:) key:@"k"]; [self add:m title:@"游戏模式：锁定鼠标（按 ⌃⌥ 退出）" sel:@selector(gameMode:) key:@"g"]; [m addItem:NSMenuItem.separatorItem];
    for (NSArray *k in @[ @[ @"Ctrl+Alt+Del", @"ControlLeft", @"AltLeft", @"Delete" ], @[ @"Alt+Tab", @"AltLeft", @"Tab" ], @[ @"Alt+F4", @"AltLeft", @"F4" ], @[ @"Print Screen", @"PrintScreen" ], @[ @"Windows 键", @"MetaLeft" ] ])
        [self add:m title:[@"发送 " stringByAppendingString:k[0]] sel:@selector(press:) key:@""].representedObject = [k subarrayWithRange:NSMakeRange(1, k.count - 1)];
    [m addItem:NSMenuItem.separatorItem]; for (NSString *t in @[ @"控制打开、窗口在最前时，按键和画面上的鼠标都归板子", @"⌘ 组合键总是归 Mac；⌃ 是 Ctrl，⌥ 是 Alt", @"苹果键盘要按住 fn 才是 F1–F12" ]) [m addItemWithTitle:t action:nil keyEquivalent:@""]; }
- (void)build {
    NSMenu *bar = [NSMenu new]; NSMenu *(^sub)(NSString *) = ^(NSString *t) { NSMenu *m = [[NSMenu alloc] initWithTitle:t]; [bar addItemWithTitle:t action:nil keyEquivalent:@""].submenu = m; return m; }; NSMenu *a = sub(@""), *v = sub(@"画面"), *c = sub(@"控制"), *w = sub(@"窗口");
    [a addItemWithTitle:@"退出 KU5View" action:@selector(terminate:) keyEquivalent:@"q"]; [self fill:v]; [self steer:c]; [w addItemWithTitle:@"最小化" action:@selector(performMiniaturize:) keyEquivalent:@"m"]; [w addItemWithTitle:@"关闭（隐藏）" action:@selector(performClose:) keyEquivalent:@"w"]; [w addItemWithTitle:@"全屏" action:@selector(toggleFullScreen:) keyEquivalent:@""]; NSApp.mainMenu = bar;
    _win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:TEST]; _win.releasedWhenClosed = NO; _win.delegate = self; _win.title = @"KU5 HDMI"; _win.contentMinSize = NSMakeSize(240, 150); _win.acceptsMouseMovedEvents = YES; _win.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary; _win.tabbingMode = NSWindowTabbingModeDisallowed;
    _v = [[View alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)]; _v.host = [Host new]; __weak App *me = self; __weak View *mv = _v; _v.changed = ^{ [me update]; }; _v.host.news = ^{ [mv news]; }; _win.contentView = _v; [_win makeFirstResponder:_v];
    [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n) { [mv letGo]; }]; }                       // (while a menu is open nobody tells when keys go up)
- (void)applicationDidFinishLaunching:(NSNotification *)n { [self build];
    NSRect s = NSScreen.mainScreen.visibleFrame; [_win setFrameTopLeftPoint:NSMakePoint(NSMaxX(s) - NSWidth(_win.frame) - 16, NSMaxY(s) - 16)]; [_win setFrameAutosaveName:@"ku5view"]; [_win orderFrontRegardless]; [_win makeFirstResponder:_v];
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength]; _item.button.title = @"KU5"; NSMenu *m = [NSMenu new]; [self fill:m]; [m addItem:NSMenuItem.separatorItem]; [self steer:m]; [m addItem:NSMenuItem.separatorItem]; [m addItemWithTitle:@"退出" action:@selector(terminate:) keyEquivalent:@""]; _item.menu = m;
    _link = [_v displayLinkWithTarget:self selector:@selector(tick:)]; [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes]; }
- (void)tick:(CADisplayLink *)l { [_v step]; }
- (void)update { _win.title = _v.status; const char *f = getenv("KU5VIEW_LOG"); if (f) [[NSString stringWithFormat:@"%@ | window %@ | shown %d\n", _win.title, NSStringFromRect(_win.frame), self.visible] writeToFile:@(f) atomically:YES encoding:NSUTF8StringEncoding error:nil]; }     // (KU5VIEW_LOG: the state for a test)
- (BOOL)visible { return _win.visible && !_win.miniaturized; }
- (void)windowDidChangeOcclusionState:(NSNotification *)n { _link.paused = !(_win.occlusionState & NSWindowOcclusionStateVisible); }       // (nothing is computed for a window that nobody sees)
- (void)windowDidBecomeKey:(NSNotification *)n { _v.active = YES; } - (void)windowDidResignKey:(NSNotification *)n { _v.active = NO; } - (void)windowWillMiniaturize:(NSNotification *)n { _v.active = NO; } - (void)windowWillClose:(NSNotification *)n { _v.active = NO; }
- (void)applicationWillTerminate:(NSNotification *)n { [_v control:NO game:NO]; [_v.host drain]; }
- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)f { [_win deminiaturize:nil]; [_win makeKeyAndOrderFront:nil]; return NO; }
- (void)front { if (TEST) return; [_win deminiaturize:nil]; [_win makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES]; if (_win.keyWindow) _v.active = YES; }
- (void)toggle:(id)s { if (self.visible) { [_win orderOut:nil]; _v.active = NO; } else [self front]; }
- (void)top:(id)s { _win.level = _win.level == NSNormalWindowLevel ? NSFloatingWindowLevel : NSNormalWindowLevel; }
- (void)crop:(id)s { _v.crop = !_v.crop; }
- (void)size:(CGFloat)k { NSSize p = _v.pictureSize; NSRect f = _win.frame, r = [_win frameRectForContentRect:NSMakeRect(0, 0, p.width * k, p.height * k)]; CGFloat top = NSMaxY(f); f.size = r.size; f.origin.y = top - r.size.height; [_win setFrame:f display:YES]; }
- (void)half:(id)s { [self size:0.5]; } - (void)full:(id)s { [self size:1]; } - (void)twice:(id)s { [self size:2]; }
- (void)control:(id)s { if (!_v.on) [self front]; [_v control:!_v.on game:NO]; }
- (void)gameMode:(id)s { if (_v.held) { [_v leave]; return; } [self front]; [_v control:YES game:YES]; }
- (void)press:(NSMenuItem *)i { [_v.host press:i.representedObject]; }
- (BOOL)validateMenuItem:(NSMenuItem *)i { if (i.action == @selector(top:)) i.state = _win.level != NSNormalWindowLevel; if (i.action == @selector(crop:)) i.state = _v.crop; if (i.action == @selector(control:)) i.state = _v.on; if (i.action == @selector(gameMode:)) i.state = _v.held; return YES; }
@end
int main(int argc, char **argv) { @autoreleasepool { [NSApplication sharedApplication];
    if (argc > 2 && !strcmp(argv[1], "--test")) { [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited]; return [[[View alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)] test:@(argv[2]) raw:argc > 3 ? @(argv[3]) : nil]; }
    App *a = [App new]; NSApp.delegate = a; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp run]; } return 0; }
