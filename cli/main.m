// aic: AgenticiDeviceControl command line tool by MeLlamoCarl.
// Lets an agent connected over SSH see the screen and send touches, keys and buttons.
// All coordinates are in UI points of the current interface orientation, the same space
// as a default screenshot (1 image pixel = 1 point).

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMedia/CoreMedia.h>

#import <mach/mach_time.h>
#import <math.h>
#import <notify.h>
#import <dlfcn.h>
#import <sys/socket.h>
#import <sys/utsname.h>
#import <netinet/in.h>
#import <arpa/inet.h>

#pragma mark - Private API declarations

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef double IOHIDFloat;

static IOHIDEventSystemClientRef (*pIOHIDEventSystemClientCreateWithType)(CFAllocatorRef, int, CFDictionaryRef);
static void (*pIOHIDEventSystemClientDispatchEvent)(IOHIDEventSystemClientRef, IOHIDEventRef);
static IOHIDEventRef (*pIOHIDEventCreateDigitizerEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
    IOHIDFloat, IOHIDFloat, IOHIDFloat, IOHIDFloat, IOHIDFloat, Boolean, Boolean, uint32_t);
static IOHIDEventRef (*pIOHIDEventCreateDigitizerFingerEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
    IOHIDFloat, IOHIDFloat, IOHIDFloat, IOHIDFloat, IOHIDFloat, Boolean, Boolean, uint32_t);
static IOHIDEventRef (*pIOHIDEventCreateKeyboardEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, Boolean, uint32_t);
static IOHIDEventRef (*pIOHIDEventCreateUnicodeEvent)(CFAllocatorRef, uint64_t, const uint8_t *, uint32_t, uint32_t, uint32_t);
static void (*pIOHIDEventAppendEvent)(IOHIDEventRef, IOHIDEventRef, uint32_t);
static void (*pIOHIDEventSetIntegerValue)(IOHIDEventRef, uint32_t, long);
static void (*pIOHIDEventSetSenderID)(IOHIDEventRef, uint64_t);
static CFArrayRef (*pIOHIDEventSystemClientCopyServices)(IOHIDEventSystemClientRef);
static CFTypeRef (*pIOHIDServiceClientCopyProperty)(CFTypeRef, CFStringRef);
static CFTypeRef (*pIOHIDServiceClientGetRegistryID)(CFTypeRef);


@protocol AICWorkspace
- (BOOL)openSensitiveURL:(NSURL *)url withOptions:(NSDictionary *)options;
@end

#define kDigitizerHand 3
#define kMaskRange 1
#define kMaskTouch 2
#define kMaskPosition 4
#define kMaskFromEdgeTip 0x800
#define kEdgeZone 12.0 // points from a screen edge where a touch counts as an edge touch
#define kFieldDisplayIntegrated 0xB0019
#define kSenderID 0x000000010000027FULL

static NSString *const kInfoPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/info.json";

static void Die(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void Die(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    fprintf(stderr, "aic: %s\n", msg.UTF8String);
    exit(1);
}

static void LoadHID(void) {
    void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    if (!h) Die(@"cannot load IOKit");
#define SYM(n) p##n = dlsym(h, #n); if (!p##n) Die(@"missing symbol %s", #n);
    SYM(IOHIDEventSystemClientCreateWithType) SYM(IOHIDEventSystemClientDispatchEvent)
    SYM(IOHIDEventCreateDigitizerEvent) SYM(IOHIDEventCreateDigitizerFingerEvent)
    SYM(IOHIDEventCreateKeyboardEvent) SYM(IOHIDEventCreateUnicodeEvent) SYM(IOHIDEventAppendEvent)
    SYM(IOHIDEventSetIntegerValue) SYM(IOHIDEventSetSenderID)
    SYM(IOHIDEventSystemClientCopyServices) SYM(IOHIDServiceClientCopyProperty) SYM(IOHIDServiceClientGetRegistryID)
#undef SYM
}

static IOHIDEventSystemClientRef Client(void) {
    static IOHIDEventSystemClientRef client;
    if (!client) { LoadHID(); client = pIOHIDEventSystemClientCreateWithType(kCFAllocatorDefault, 1, NULL); } // admin client
    if (!client) Die(@"cannot create HID client");
    return client;
}

// Registry ID of the built-in touch screen (usage page 0x0D, usage 0x04); backboardd routes
// digitizer events by sender. Falls back to the value most devices used before.
static uint64_t TouchSenderID(void) {
    static uint64_t sender;
    if (sender) return sender;
    sender = kSenderID;
    CFArrayRef services = pIOHIDEventSystemClientCopyServices(Client());
    for (CFIndex i = 0; services && i < CFArrayGetCount(services); i++) {
        CFTypeRef svc = CFArrayGetValueAtIndex(services, i);
        NSNumber *page = CFBridgingRelease(pIOHIDServiceClientCopyProperty(svc, CFSTR("PrimaryUsagePage")));
        NSNumber *usage = CFBridgingRelease(pIOHIDServiceClientCopyProperty(svc, CFSTR("PrimaryUsage")));
        NSNumber *builtIn = CFBridgingRelease(pIOHIDServiceClientCopyProperty(svc, CFSTR("Built-In")));
        if (page.intValue == 0x0D && usage.intValue == 0x04 && (!builtIn || builtIn.boolValue)) {
            NSNumber *rid = (__bridge NSNumber *)pIOHIDServiceClientGetRegistryID(svc);
            if (rid) { sender = rid.unsignedLongLongValue; break; }
        }
    }
    if (services) CFRelease(services);
    if (getenv("AIC_DEBUG")) fprintf(stderr, "touch sender 0x%llx\n", sender);
    return sender;
}

#pragma mark - Screen geometry

typedef struct { CGFloat pw, ph; CGFloat scale; long orientation; } Geometry; // native portrait pixels

static NSDictionary *SpringBoardInfo(void) {
    NSDate *before = [[[NSFileManager defaultManager] attributesOfItemAtPath:kInfoPath error:nil] fileModificationDate];
    notify_post("com.mellamocarl.agenticidevicecontrol/info");
    BOOL fresh = NO;
    for (int i = 0; i < 80 && !fresh; i++) {
        NSDate *now = [[[NSFileManager defaultManager] attributesOfItemAtPath:kInfoPath error:nil] fileModificationDate];
        fresh = now && (!before || [now compare:before] == NSOrderedDescending);
        if (!fresh) usleep(25000);
    }
    if (!fresh) return nil; // never report an old file as the current state
    NSData *data = [NSData dataWithContentsOfFile:kInfoPath];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

static Geometry GetGeometry(void) {
    Geometry g;
    UIScreen *s = [UIScreen mainScreen];
    g.pw = s.nativeBounds.size.width; g.ph = s.nativeBounds.size.height; g.scale = s.scale;
    if (g.pw > g.ph) { CGFloat t = g.pw; g.pw = g.ph; g.ph = t; }
    NSDictionary *info = SpringBoardInfo();
    g.orientation = info[@"orientation"] ? [info[@"orientation"] longValue] : 1;
    if (g.orientation < 1 || g.orientation > 4) g.orientation = 1;
    return g;
}

static BOOL IsLandscape(long o) { return o == 3 || o == 4; }

// UI points (current orientation) -> normalized native portrait coordinates [0,1].
static CGPoint ToNative(Geometry g, CGFloat x, CGFloat y) {
    CGFloat W = g.pw / g.scale, H = g.ph / g.scale; // portrait size in points
    CGFloat nx, ny;
    switch (g.orientation) {
        case 2: nx = W - x; ny = H - y; break;          // portrait upside down
        case 3: nx = W - y; ny = x; break;              // landscape right (home side left)
        case 4: nx = y; ny = H - x; break;              // landscape left (home side right)
        default: nx = x; ny = y; break;
    }
    return CGPointMake(nx / W, ny / H);
}

#pragma mark - Touches & Multi-touch Gestures

#define kTouchOverlayPort 47321
static NSString *const kShowTouchesFlagPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/show-touches";
static int gShowTouchesOverride = -1; // -1 = use flag file, 0 = force off, 1 = force on

static BOOL ShouldShowTouches(void) {
    if (gShowTouchesOverride >= 0) return gShowTouchesOverride == 1;
    return [[NSFileManager defaultManager] fileExistsAtPath:kShowTouchesFlagPath];
}

static void SendOverlayPacket(NSDictionary *pkt) {
    static int udpSock = -1;
    static struct sockaddr_in addr;
    if (udpSock < 0) {
        udpSock = socket(AF_INET, SOCK_DGRAM, 0);
        if (udpSock < 0) return;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = htons(kTouchOverlayPort);
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:pkt options:0 error:nil];
    if (data.length > 0) sendto(udpSock, data.bytes, data.length, 0, (struct sockaddr *)&addr, sizeof(addr));
}

static void SendOverlayClear(void) {
    SendOverlayPacket(@{@"op": @"clear"});
}

typedef struct {
    int fid;
    CGFloat x, y; // UI points
    BOOL down;
    BOOL moving;
} TouchPoint;

static BOOL IsPhone(void) {
    static int phone = -1;
    if (phone < 0) { struct utsname u; phone = uname(&u) == 0 && strncmp(u.machine, "iPhone", 6) == 0; }
    return phone == 1;
}

// Digitizers flag contacts that start at a screen edge, and the system edge gestures (home, app
// switcher, back) only accept flagged contacts. The flag must stay on for the whole contact.
static uint32_t EdgeMask(Geometry g, const TouchPoint *p) {
    static BOOL fromEdge[32];
    BOOL *edge = &fromEdge[p->fid & 31];
    if (p->down && !p->moving) {
        CGFloat W = (IsLandscape(g.orientation) ? g.ph : g.pw) / g.scale;
        CGFloat H = (IsLandscape(g.orientation) ? g.pw : g.ph) / g.scale;
        *edge = p->x <= kEdgeZone || p->y <= kEdgeZone || p->x >= W - kEdgeZone || p->y >= H - kEdgeZone;
    }
    return *edge ? kMaskFromEdgeTip : 0;
}

static void SendMultiTouch(Geometry g, const TouchPoint *pts, int count) {
    if (count <= 0) return;
    uint64_t t = mach_absolute_time();
    BOOL anyDown = NO;
    uint32_t handMask = 0, edges[5] = {0};
    count = MIN(count, 5);
    for (int i = 0; i < count; i++) {
        if (pts[i].down) anyDown = YES;
        edges[i] = EdgeMask(g, &pts[i]);
        handMask |= (pts[i].moving ? kMaskPosition : (kMaskRange | kMaskTouch)) | edges[i];
    }
    IOHIDEventRef hand = pIOHIDEventCreateDigitizerEvent(kCFAllocatorDefault, t, kDigitizerHand, 0, 0, handMask, 0,
        0, 0, 0, 0, 0, 0, anyDown, 0);
    pIOHIDEventSetIntegerValue(hand, kFieldDisplayIntegrated, 1);
    NSMutableArray *overlayPts = ShouldShowTouches() ? [NSMutableArray arrayWithCapacity:(NSUInteger)count] : nil;
    for (int i = 0; i < count; i++) {
        CGPoint n = ToNative(g, pts[i].x, pts[i].y);
        uint32_t fmask = (pts[i].moving ? kMaskPosition : (kMaskRange | kMaskTouch)) | edges[i];
        BOOL touching = pts[i].down;
        IOHIDEventRef finger = pIOHIDEventCreateDigitizerFingerEvent(kCFAllocatorDefault, t,
            (uint32_t)pts[i].fid, (uint32_t)(pts[i].fid + 1), fmask,
            n.x, n.y, 0, touching ? 1 : 0, 0, touching, touching, 0);
        pIOHIDEventAppendEvent(hand, finger, 0);
        CFRelease(finger);
        if (overlayPts) {
            [overlayPts addObject:@{@"id": @(pts[i].fid), @"x": @(pts[i].x), @"y": @(pts[i].y), @"down": @(touching)}];
        }
    }
    pIOHIDEventSetSenderID(hand, TouchSenderID());
    pIOHIDEventSystemClientDispatchEvent(Client(), hand);
    CFRelease(hand);
    if (overlayPts) {
        SendOverlayPacket(@{@"op": @"frame", @"points": overlayPts});
    }
}

static void Drag(Geometry g, CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2, double seconds, double holdFirst) {
    Client();
    TouchPoint p = {1, x1, y1, YES, NO};
    SendMultiTouch(g, &p, 1);
    if (holdFirst > 0) usleep((useconds_t)(holdFirst * 1e6));
    int steps = MAX(1, (int)(seconds * 60));
    for (int i = 1; i <= steps; i++) {
        CGFloat f = (CGFloat)i / steps;
        p.x = x1 + (x2 - x1) * f; p.y = y1 + (y2 - y1) * f; p.down = YES; p.moving = YES;
        SendMultiTouch(g, &p, 1);
        usleep((useconds_t)(seconds * 1e6 / steps));
    }
    p.x = x2; p.y = y2; p.down = NO; p.moving = NO;
    SendMultiTouch(g, &p, 1);
}

// Keyframe-based multi-finger gesture runner.
// fingers: @[ @{ @"id": @1, @"points": @[ @{@"x":@100, @"y":@200, @"t":@0}, ... ] }, ... ]
static void RunGestureFingers(Geometry g, NSArray<NSDictionary *> *fingers) {
    if (!fingers.count) Die(@"gesture has no fingers");
    Client();
    double maxT = 0;
    for (NSDictionary *f in fingers) {
        NSArray *pts = f[@"points"];
        for (NSDictionary *pt in pts) {
            double tm = [pt[@"t"] doubleValue];
            if (tm > maxT) maxT = tm;
        }
    }
    if (maxT < 16.0) maxT = 16.0;
    int count = (int)MIN(fingers.count, 5);
    BOOL prevDown[5] = {NO, NO, NO, NO, NO};
    double stepMs = 16.6667;
    int totalSteps = (int)ceil(maxT / stepMs);
    for (int s = 0; s <= totalSteps; s++) {
        double t = MIN(maxT, s * stepMs);
        TouchPoint frame[5];
        int nframe = 0;
        for (int i = 0; i < count; i++) {
            NSDictionary *f = fingers[i];
            int fid = f[@"id"] ? [f[@"id"] intValue] : (i + 1);
            NSArray *pts = f[@"points"];
            if (!pts.count) continue;
            double t0 = [pts.firstObject[@"t"] doubleValue];
            double tEnd = [pts.lastObject[@"t"] doubleValue];
            if (t < t0) continue;
            if (t >= tEnd) {
                if (prevDown[i]) {
                    frame[nframe++] = (TouchPoint){fid, [pts.lastObject[@"x"] doubleValue], [pts.lastObject[@"y"] doubleValue], NO, NO};
                    prevDown[i] = NO;
                }
                continue;
            }
            // Interpolate between surrounding keyframes
            CGFloat x = [pts.firstObject[@"x"] doubleValue], y = [pts.firstObject[@"y"] doubleValue];
            for (NSUInteger k = 0; k + 1 < pts.count; k++) {
                double ta = [pts[k][@"t"] doubleValue];
                double tb = [pts[k + 1][@"t"] doubleValue];
                if (t >= ta && t <= tb) {
                    double frac = (tb > ta) ? (t - ta) / (tb - ta) : 1.0;
                    x = [pts[k][@"x"] doubleValue] + ([pts[k + 1][@"x"] doubleValue] - [pts[k][@"x"] doubleValue]) * frac;
                    y = [pts[k][@"y"] doubleValue] + ([pts[k + 1][@"y"] doubleValue] - [pts[k][@"y"] doubleValue]) * frac;
                    break;
                }
            }
            BOOL moving = prevDown[i];
            frame[nframe++] = (TouchPoint){fid, x, y, YES, moving};
            prevDown[i] = YES;
        }
        if (nframe > 0) SendMultiTouch(g, frame, nframe);
        if (s < totalSteps) usleep((useconds_t)(stepMs * 1000.0));
    }
    // Ensure any still-down fingers are lifted
    TouchPoint lift[5]; int nlift = 0;
    for (int i = 0; i < count; i++) {
        if (prevDown[i]) {
            NSDictionary *f = fingers[i];
            int fid = f[@"id"] ? [f[@"id"] intValue] : (i + 1);
            NSArray *pts = f[@"points"];
            lift[nlift++] = (TouchPoint){fid, [pts.lastObject[@"x"] doubleValue], [pts.lastObject[@"y"] doubleValue], NO, NO};
        }
    }
    if (nlift > 0) SendMultiTouch(g, lift, nlift);
}

static NSDictionary *LinearFinger(int fid, CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2, double durMs, double holdEndMs) {
    NSMutableArray *pts = [NSMutableArray arrayWithObjects:
        @{@"x": @(x1), @"y": @(y1), @"t": @0},
        @{@"x": @(x2), @"y": @(y2), @"t": @(durMs)}, nil];
    if (holdEndMs > 0) [pts addObject:@{@"x": @(x2), @"y": @(y2), @"t": @(durMs + holdEndMs)}];
    return @{@"id": @(fid), @"points": pts};
}

static void RunGestureCmd(NSArray<NSString *> *args) {
    if (args.count < 2) Die(@"usage: gesture <name|custom> [options]");
    NSString *name = args[1].lowercaseString;
    Geometry g = GetGeometry();
    CGFloat W = IsLandscape(g.orientation) ? g.ph / g.scale : g.pw / g.scale;
    CGFloat H = IsLandscape(g.orientation) ? g.pw / g.scale : g.ph / g.scale;

    if ([name isEqualToString:@"custom"]) {
        if (args.count < 3) Die(@"usage: gesture custom <file.json | json>");
        NSString *spec = args[2];
        NSData *data = [[NSFileManager defaultManager] fileExistsAtPath:spec]
            ? [NSData dataWithContentsOfFile:spec]
            : [spec dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) Die(@"cannot read custom gesture spec");
        NSError *err = nil;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
        if (![obj isKindOfClass:[NSDictionary class]] || ![obj[@"fingers"] isKindOfClass:[NSArray class]])
            Die(@"invalid gesture JSON: %@", err.localizedDescription ?: @"expected {\"fingers\":[...]}");
        RunGestureFingers(g, obj[@"fingers"]);
        return;
    }

    // Parse common options
    int fingers = 0;
    CGFloat cx = W * 0.5, cy = H * 0.5;
    double dist = MIN(W, H) * 0.35;
    double dur = 0.35;
    double radius = 120.0;
    double angleDeg = 90.0;
    NSString *dir = nil;
    for (NSUInteger i = 2; i < args.count; i++) {
        NSString *o = args[i];
        if ([o isEqualToString:@"--fingers"] && i + 1 < args.count) fingers = args[++i].intValue;
        else if ([o isEqualToString:@"--x"] && i + 1 < args.count) cx = args[++i].doubleValue;
        else if ([o isEqualToString:@"--y"] && i + 1 < args.count) cy = args[++i].doubleValue;
        else if ([o isEqualToString:@"--distance"] && i + 1 < args.count) dist = args[++i].doubleValue;
        else if ([o isEqualToString:@"--duration"] && i + 1 < args.count) dur = args[++i].doubleValue;
        else if ([o isEqualToString:@"--radius"] && i + 1 < args.count) radius = args[++i].doubleValue;
        else if ([o isEqualToString:@"--angle"] && i + 1 < args.count) angleDeg = args[++i].doubleValue;
        else if (![o hasPrefix:@"--"]) dir = o.lowercaseString;
    }
    double durMs = MAX(50.0, dur * 1000.0);

    if ([name isEqualToString:@"control-center"] || [name isEqualToString:@"cc"]) {
        RunGestureFingers(g, @[LinearFinger(1, W - 36, 8, W - 36, H * 0.38, durMs, 0)]);
    } else if ([name isEqualToString:@"notification-center"] || [name isEqualToString:@"nc"]) {
        RunGestureFingers(g, @[LinearFinger(1, W * 0.35, 8, W * 0.35, H * 0.55, durMs, 0)]);
    } else if ([name isEqualToString:@"home"]) {
        RunGestureFingers(g, @[LinearFinger(1, W * 0.5, H - 6, W * 0.5, H * 0.55, 250.0, 0)]);
    } else if ([name isEqualToString:@"app-switcher"] || [name isEqualToString:@"switcher"]) {
        if (fingers >= 3) {
            CGFloat sp = 56.0;
            NSMutableArray *arr = [NSMutableArray array];
            int n = MIN(fingers, 4);
            for (int i = 0; i < n; i++) {
                CGFloat ox = (i - (n - 1) * 0.5) * sp;
                [arr addObject:LinearFinger(i + 1, W * 0.5 + ox, H * 0.68, W * 0.5 + ox, H * 0.32, durMs, 250.0)];
            }
            RunGestureFingers(g, arr);
        } else {
            RunGestureFingers(g, @[LinearFinger(1, W * 0.5, H - 6, W * 0.5, H * 0.65, IsPhone() ? 600.0 : 300.0, IsPhone() ? 500.0 : 350.0)]);
        }
    } else if ([name isEqualToString:@"next-app"] || [name isEqualToString:@"prev-app"]) {
        BOOL next = [name isEqualToString:@"next-app"];
        int n = fingers > 0 ? MIN(fingers, 5) : 1; // more fingers only work on iPad
        CGFloat x1 = next ? W * 0.72 : W * 0.28;
        CGFloat x2 = next ? W * 0.28 : W * 0.72;
        if (n == 1) {
            RunGestureFingers(g, @[LinearFinger(1, x1, H - 10, x2, H - 10, durMs, 0)]);
        } else {
            CGFloat sp = 48.0;
            NSMutableArray *arr = [NSMutableArray array];
            for (int i = 0; i < n; i++) {
                CGFloat oy = (i - (n - 1) * 0.5) * sp;
                [arr addObject:LinearFinger(i + 1, x1, H * 0.5 + oy, x2, H * 0.5 + oy, durMs, 0)];
            }
            RunGestureFingers(g, arr);
        }
    } else if ([name isEqualToString:@"spotlight"]) {
        RunGestureFingers(g, @[LinearFinger(1, W * 0.5, H * 0.32, W * 0.5, H * 0.62, durMs, 0)]);
    } else if ([name isEqualToString:@"back"]) {
        RunGestureFingers(g, @[LinearFinger(1, 4, H * 0.5, W * 0.45, H * 0.5, durMs, 0)]);
    } else if ([name isEqualToString:@"scroll"]) {
        int n = fingers > 0 ? MIN(fingers, 3) : 1;
        CGFloat dx = 0, dy = 0;
        if ([dir isEqualToString:@"up"]) dy = -dist;
        else if ([dir isEqualToString:@"down"]) dy = dist;
        else if ([dir isEqualToString:@"left"]) dx = -dist;
        else if ([dir isEqualToString:@"right"]) dx = dist;
        else dy = -dist; // default scroll up (content moves up)
        CGFloat sp = 44.0;
        NSMutableArray *arr = [NSMutableArray array];
        for (int i = 0; i < n; i++) {
            CGFloat off = (i - (n - 1) * 0.5) * sp;
            CGFloat ox = (dx == 0) ? off : 0;
            CGFloat oy = (dy == 0) ? off : 0;
            [arr addObject:LinearFinger(i + 1, cx + ox - dx * 0.5, cy + oy - dy * 0.5, cx + ox + dx * 0.5, cy + oy + dy * 0.5, durMs, 0)];
        }
        RunGestureFingers(g, arr);
    } else if ([name isEqualToString:@"pinch-in"] || [name isEqualToString:@"pinch-out"]) {
        BOOL out = [name isEqualToString:@"pinch-out"];
        CGFloat r1 = out ? radius * 0.25 : radius;
        CGFloat r2 = out ? radius : radius * 0.25;
        RunGestureFingers(g, @[
            LinearFinger(1, cx - r1, cy, cx - r2, cy, durMs, 0),
            LinearFinger(2, cx + r1, cy, cx + r2, cy, durMs, 0)
        ]);
    } else if ([name isEqualToString:@"rotate"]) {
        int steps = 20;
        NSMutableArray *p1 = [NSMutableArray array], *p2 = [NSMutableArray array];
        double radTotal = angleDeg * M_PI / 180.0;
        for (int i = 0; i <= steps; i++) {
            double f = (double)i / steps;
            double ang = radTotal * f;
            double tm = durMs * f;
            [p1 addObject:@{@"x": @(cx + radius * cos(ang)), @"y": @(cy + radius * sin(ang)), @"t": @(tm)}];
            [p2 addObject:@{@"x": @(cx - radius * cos(ang)), @"y": @(cy - radius * sin(ang)), @"t": @(tm)}];
        }
        RunGestureFingers(g, @[@{@"id": @1, @"points": p1}, @{@"id": @2, @"points": p2}]);
    } else {
        Die(@"unknown gesture '%@' (try: control-center, notification-center, home, app-switcher, next-app, prev-app, spotlight, back, scroll, pinch-in, pinch-out, rotate, custom)", name);
    }
}

#pragma mark - Keys

static void Key(uint32_t page, uint32_t usage, BOOL down) {
    IOHIDEventRef e = pIOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, mach_absolute_time(), page, usage, down, 0);
    pIOHIDEventSetSenderID(e, kSenderID);
    pIOHIDEventSystemClientDispatchEvent(Client(), e);
    CFRelease(e);
}

static void Press(uint32_t page, uint32_t usage, double hold) {
    Client();
    Key(page, usage, YES);
    usleep((useconds_t)(hold * 1e6));
    Key(page, usage, NO);
}

// ASCII -> HID keyboard usage (page 7). Returns 0 if unsupported.
static uint32_t UsageForChar(unichar c, BOOL *shift) {
    *shift = NO;
    if (c >= 'a' && c <= 'z') return 4 + (c - 'a');
    if (c >= 'A' && c <= 'Z') { *shift = YES; return 4 + (c - 'A'); }
    if (c >= '1' && c <= '9') return 30 + (c - '1');
    if (c == '0') return 39;
    const char *plain = "\n\t -=[]\\;'`,./";
    const uint32_t plainU[] = {40, 43, 44, 45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56};
    for (int i = 0; plain[i]; i++) if (c == (unichar)plain[i]) return plainU[i];
    const char *shifted = "!@#$%^&*()_+{}|:\"~<>?";
    const uint32_t shiftedU[] = {30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 45, 46, 47, 48, 49, 51, 52, 53, 54, 55, 56};
    for (int i = 0; shifted[i]; i++) if (c == (unichar)shifted[i]) { *shift = YES; return shiftedU[i]; }
    return 0;
}

// Text the US key map cannot produce (accents, emoji) goes as a Unicode HID event. It skips the
// pasteboard, which rejects a root process and makes iOS ask for paste permission.
static void TypeUnicode(NSString *text) {
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8.length) return;
    IOHIDEventSystemClientRef client = Client();
    IOHIDEventRef e = pIOHIDEventCreateUnicodeEvent(kCFAllocatorDefault, mach_absolute_time(), utf8.bytes, (uint32_t)utf8.length, 0, 0); // 0 = UTF-8
    if (!e) Die(@"cannot create the Unicode event");
    pIOHIDEventSetSenderID(e, kSenderID);
    pIOHIDEventSystemClientDispatchEvent(client, e);
    CFRelease(e);
    usleep(50000);
}

static void TypeText(NSString *text) {
    Client();
    for (NSUInteger i = 0; i < text.length; i++) {
        BOOL shift;
        uint32_t u = UsageForChar([text characterAtIndex:i], &shift);
        if (!u) { TypeUnicode([text substringFromIndex:i]); return; } // non-ASCII: send the rest as Unicode
        if (shift) Key(7, 225, YES);
        Key(7, u, YES); usleep(8000); Key(7, u, NO);
        if (shift) Key(7, 225, NO);
        usleep(12000);
    }
}

static const struct { const char *name; uint32_t page, usage; } kKeys[] = {
    {"return", 7, 40}, {"enter", 7, 40}, {"escape", 7, 41}, {"esc", 7, 41}, {"backspace", 7, 42}, {"delete", 7, 42},
    {"tab", 7, 43}, {"space", 7, 44}, {"right", 7, 79}, {"left", 7, 80}, {"down", 7, 81}, {"up", 7, 82},
    {"cmd", 7, 227}, {"command", 7, 227}, {"shift", 7, 225}, {"ctrl", 7, 224}, {"control", 7, 224}, {"alt", 7, 226}, {"option", 7, 226},
};

static uint32_t KeyUsage(NSString *name, uint32_t *page) {
    *page = 7;
    for (size_t i = 0; i < sizeof(kKeys) / sizeof(kKeys[0]); i++)
        if ([name caseInsensitiveCompare:@(kKeys[i].name)] == NSOrderedSame) { *page = kKeys[i].page; return kKeys[i].usage; }
    BOOL shift;
    if (name.length == 1) return UsageForChar([name.lowercaseString characterAtIndex:0], &shift);
    return 0;
}

// "cmd+shift+3", "return", "a"
static void KeyCombo(NSString *combo) {
    Client();
    NSArray *parts = [combo componentsSeparatedByString:@"+"];
    uint32_t usages[8], pages[8]; int n = 0;
    for (NSString *p in parts) {
        if (n >= 8) break;
        usages[n] = KeyUsage(p, &pages[n]);
        if (!usages[n]) Die(@"unknown key '%@'", p);
        n++;
    }
    for (int i = 0; i < n; i++) { Key(pages[i], usages[i], YES); usleep(20000); }
    usleep(40000);
    for (int i = n - 1; i >= 0; i--) { Key(pages[i], usages[i], NO); usleep(10000); }
}

#pragma mark - Rotation

static NSString *const kRotatePath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/rotate-req";

// Same numbers as "orientation" in aic info (UIInterfaceOrientation).
static void RotateCmd(NSString *name) {
    NSDictionary *names = @{@"auto": @0, @"portrait": @1, @"upside-down": @2, @"landscape-right": @3, @"landscape-left": @4, @"landscape": @3};
    NSNumber *want = names[name.lowercaseString];
    if (!want) Die(@"usage: rotate portrait|landscape-left|landscape-right|upside-down|auto");
    if (want.intValue == 2 && IsPhone()) Die(@"upside-down is iPad only");
    NSError *err = nil;
    if (![want.stringValue writeToFile:kRotatePath atomically:YES encoding:NSUTF8StringEncoding error:&err]) Die(@"cannot write the request: %@", err.localizedDescription);
    notify_post("com.mellamocarl.agenticidevicecontrol/rotate");
    NSDictionary *info = nil;
    for (int i = 0; i < 12; i++) {
        usleep(200000);
        info = SpringBoardInfo();
        if (!info[@"forcedOrientation"]) Die(@"SpringBoard did not answer (is the tweak loaded and up to date?)");
        if ([info[@"forcedOrientation"] intValue] < 0) Die(@"rotation is not supported on this iOS version");
        if (want.intValue ? [info[@"orientation"] isEqual:want] : i >= 4) break;
    }
    usleep(500000); // let the rotation animation finish
    BOOL ok = !want.intValue || [info[@"orientation"] isEqual:want];
    printf("{\"orientation\": %d, \"forced\": %d, \"rotated\": %s}\n", [info[@"orientation"] intValue], [info[@"forcedOrientation"] intValue], ok ? "true" : "false");
    if (!ok) fprintf(stderr, "aic: the current screen does not support that orientation; apps that do will use it\n");
}

#pragma mark - Screenshot

static void Screenshot(NSString *path, BOOL full, BOOL rawOrientation, double quality) {
    Geometry g = GetGeometry();
    static NSString *shotPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/shot.png";
    NSDate *before = [[[NSFileManager defaultManager] attributesOfItemAtPath:shotPath error:nil] fileModificationDate];
    notify_post("com.mellamocarl.agenticidevicecontrol/shot");
    NSDate *now = nil;
    for (int i = 0; i < 120; i++) {
        now = [[[NSFileManager defaultManager] attributesOfItemAtPath:shotPath error:nil] fileModificationDate];
        if (now && (!before || [now compare:before] == NSOrderedDescending)) break;
        now = nil; usleep(25000);
    }
    if (!now) Die(@"SpringBoard did not answer (is the tweak loaded?)");
    CGImageSourceRef isrc = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:shotPath], NULL);
    CGImageRef native = isrc ? CGImageSourceCreateImageAtIndex(isrc, 0, NULL) : NULL;
    if (isrc) CFRelease(isrc);
    if (!native) Die(@"cannot read the screen capture");
    size_t W = CGImageGetWidth(native), H = CGImageGetHeight(native);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    // Already in UI orientation when SpringBoard hands back a landscape image.
    if (W > H && IsLandscape(g.orientation)) rawOrientation = YES;

    long o = rawOrientation ? 1 : g.orientation;
    CGFloat s = full ? 1 : (MAX(g.pw, g.ph) / g.scale) / MAX(W, H);
    size_t outW = (size_t)llround((IsLandscape(o) ? H : W) * s), outH = (size_t)llround((IsLandscape(o) ? W : H) * s);
    CGContextRef dst = CGBitmapContextCreate(NULL, outW, outH, 8, 0, cs, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGContextSetInterpolationQuality(dst, kCGInterpolationHigh);
    // CG origin is bottom-left; rotate the native portrait image into the UI orientation.
    CGContextTranslateCTM(dst, outW / 2.0, outH / 2.0);
    switch (o) {
        case 2: CGContextRotateCTM(dst, M_PI); break;
        case 3: CGContextRotateCTM(dst, M_PI_2); break;
        case 4: CGContextRotateCTM(dst, -M_PI_2); break;
    }
    CGContextDrawImage(dst, CGRectMake(-(W * s) / 2, -(H * s) / 2, W * s, H * s), native);
    CGImageRef out = CGBitmapContextCreateImage(dst);

    BOOL jpeg = [path.pathExtension.lowercaseString hasPrefix:@"jp"];
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, jpeg ? CFSTR("public.jpeg") : CFSTR("public.png"), 1, NULL);
    if (!d) Die(@"cannot write %@", path);
    CGImageDestinationAddImage(d, out, jpeg ? (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @(quality)} : NULL);
    if (!CGImageDestinationFinalize(d)) Die(@"cannot write %@", path);
    CFRelease(d); CGImageRelease(out); CGImageRelease(native); CGContextRelease(dst); CGColorSpaceRelease(cs);
    printf("%s %zux%zu\n", path.UTF8String, outW, outH);
}

#pragma mark - Audio capture (ATAudioTap + AudioQueue)

@interface ATAudioTapDescription : NSObject
- (instancetype)initSystemTapWithFormat:(AVAudioFormat *)format;
- (instancetype)initProcessTapWithFormat:(AVAudioFormat *)format PID:(pid_t)pid;
@end

@interface ATAudioTap : NSObject
- (instancetype)initWithTapDescription:(ATAudioTapDescription *)desc;
@end

typedef struct {
    AudioQueueRef aq;
    ExtAudioFileRef extFile;
    id tapObj;
    double sampleRate;
    UInt32 channels;
    uint64_t callbacks;
    uint64_t totalFrames;
    uint64_t clippedSamples;
    double sumSq;
    float peak;
    // 50ms window silence tracking
    uint64_t winFrames;
    double winSumSq;
    uint64_t silentWindows;
    uint64_t totalWindows;
    uint64_t startMach;
    BOOL running;
} AudioTapCtx;

static void AudioTapCallback(void *inUserData, AudioQueueRef inAQ, AudioQueueBufferRef inBuffer,
                             const AudioTimeStamp *inStartTime, UInt32 inNumPackets,
                             const AudioStreamPacketDescription *inPacketDesc) {
    AudioTapCtx *ctx = (AudioTapCtx *)inUserData;
    if (!ctx || !ctx->running) return;
    UInt32 bytes = inBuffer->mAudioDataByteSize;
    if (bytes > 0) {
        ctx->callbacks++;
        UInt32 bytesPerFrame = ctx->channels * sizeof(float);
        UInt32 frames = bytes / bytesPerFrame;
        const float *s = (const float *)inBuffer->mAudioData;
        uint64_t winTarget = (uint64_t)(ctx->sampleRate * 0.05);
        for (UInt32 f = 0; f < frames; f++) {
            double fSq = 0.0;
            for (UInt32 c = 0; c < ctx->channels; c++) {
                float v = s[f * ctx->channels + c];
                float av = fabsf(v);
                if (av > ctx->peak) ctx->peak = av;
                if (av >= 0.999f) ctx->clippedSamples++;
                double dv = (double)v * (double)v;
                ctx->sumSq += dv;
                fSq += dv;
            }
            ctx->winSumSq += fSq / ctx->channels;
            ctx->winFrames++;
            if (ctx->winFrames >= winTarget) {
                double wRms = sqrt(ctx->winSumSq / ctx->winFrames);
                if (wRms < 1e-3) ctx->silentWindows++; // < -60 dBFS
                ctx->totalWindows++;
                ctx->winFrames = 0;
                ctx->winSumSq = 0.0;
            }
        }
        ctx->totalFrames += frames;
        if (ctx->extFile && frames > 0) {
            AudioBufferList abl;
            abl.mNumberBuffers = 1;
            abl.mBuffers[0].mNumberChannels = ctx->channels;
            abl.mBuffers[0].mDataByteSize = bytes;
            abl.mBuffers[0].mData = inBuffer->mAudioData;
            ExtAudioFileWrite(ctx->extFile, frames, &abl);
        }
    }
    if (ctx->running) AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, NULL);
}

static AudioTapCtx *AudioTapStart(NSString *outPath, pid_t pid, NSString **outErr) {
    Class descCls = NSClassFromString(@"ATAudioTapDescription");
    Class tapCls = NSClassFromString(@"ATAudioTap");
    if (!descCls || !tapCls) {
        if (outErr) *outErr = @"ATAudioTap unavailable on this iOS version";
        return NULL;
    }
    double sr = 48000.0;
    UInt32 ch = 2;
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:sr channels:ch interleaved:YES];
    id desc = (pid > 0) ? [[descCls alloc] initProcessTapWithFormat:fmt PID:pid]
                        : [[descCls alloc] initSystemTapWithFormat:fmt];
    if (!desc) {
        if (outErr) *outErr = @"failed to create ATAudioTapDescription";
        return NULL;
    }
    id tap = [[tapCls alloc] initWithTapDescription:desc];
    if (!tap) {
        if (outErr) *outErr = @"failed to create ATAudioTap";
        return NULL;
    }

    AudioStreamBasicDescription clientASBD = {0};
    clientASBD.mSampleRate = sr;
    clientASBD.mFormatID = kAudioFormatLinearPCM;
    clientASBD.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    clientASBD.mFramesPerPacket = 1;
    clientASBD.mChannelsPerFrame = ch;
    clientASBD.mBitsPerChannel = 32;
    clientASBD.mBytesPerFrame = ch * sizeof(float);
    clientASBD.mBytesPerPacket = ch * sizeof(float);

    ExtAudioFileRef extFile = NULL;
    if (outPath.length) {
        [[NSFileManager defaultManager] removeItemAtPath:outPath error:nil];
        BOOL isWav = [outPath.lowercaseString hasSuffix:@".wav"];
        AudioFileTypeID ftype = isWav ? kAudioFileWAVEType : kAudioFileM4AType;
        AudioStreamBasicDescription fileASBD = {0};
        fileASBD.mSampleRate = sr;
        fileASBD.mChannelsPerFrame = ch;
        if (isWav) {
            fileASBD.mFormatID = kAudioFormatLinearPCM;
            fileASBD.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
            fileASBD.mFramesPerPacket = 1;
            fileASBD.mBitsPerChannel = 16;
            fileASBD.mBytesPerFrame = ch * 2;
            fileASBD.mBytesPerPacket = ch * 2;
        } else {
            fileASBD.mFormatID = kAudioFormatMPEG4AAC;
        }
        OSStatus fst = ExtAudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:outPath],
                                                 ftype, &fileASBD, NULL, kAudioFileFlags_EraseFile, &extFile);
        if (fst != noErr) {
            if (outErr) *outErr = [NSString stringWithFormat:@"ExtAudioFileCreateWithURL failed (%d)", (int)fst];
            return NULL;
        }
        fst = ExtAudioFileSetProperty(extFile, kExtAudioFileProperty_ClientDataFormat, sizeof(clientASBD), &clientASBD);
        if (fst != noErr) {
            ExtAudioFileDispose(extFile);
            if (outErr) *outErr = [NSString stringWithFormat:@"ExtAudioFileSetProperty failed (%d)", (int)fst];
            return NULL;
        }
    }

    AudioTapCtx *ctx = calloc(1, sizeof(AudioTapCtx));
    ctx->extFile = extFile;
    ctx->tapObj = tap;
    ctx->sampleRate = sr;
    ctx->channels = ch;
    ctx->running = YES;

    // 0x800 is the private AudioQueue tap-input flag used by replayd.
    OSStatus st = AudioQueueNewInput(&clientASBD, AudioTapCallback, ctx, NULL, NULL, 0x800, &ctx->aq);
    if (st != noErr) {
        if (extFile) ExtAudioFileDispose(extFile);
        ctx->tapObj = nil; free(ctx);
        if (outErr) *outErr = [NSString stringWithFormat:@"AudioQueueNewInput failed (%d)", (int)st];
        return NULL;
    }
    // 'qtob' (0x71746f62) attaches the ATAudioTap object to the AudioQueue.
    st = AudioQueueSetProperty(ctx->aq, 0x71746f62, (__bridge const void *)tap, sizeof(tap));
    if (st != noErr) {
        AudioQueueDispose(ctx->aq, true);
        if (extFile) ExtAudioFileDispose(extFile);
        ctx->tapObj = nil; free(ctx);
        if (outErr) *outErr = [NSString stringWithFormat:@"AudioQueueSetProperty('qtob') failed (%d)", (int)st];
        return NULL;
    }
    for (int i = 0; i < 4; i++) {
        AudioQueueBufferRef buf = NULL;
        AudioQueueAllocateBuffer(ctx->aq, 4800 * ch * sizeof(float), &buf);
        AudioQueueEnqueueBuffer(ctx->aq, buf, 0, NULL);
    }
    ctx->startMach = mach_absolute_time();
    st = AudioQueueStart(ctx->aq, NULL);
    if (st != noErr) {
        AudioQueueDispose(ctx->aq, true);
        if (extFile) ExtAudioFileDispose(extFile);
        ctx->tapObj = nil; free(ctx);
        if (outErr) *outErr = [NSString stringWithFormat:@"AudioQueueStart failed (%d)", (int)st];
        return NULL;
    }
    return ctx;
}

static NSDictionary *AudioTapStop(AudioTapCtx *ctx, NSString *outPath) {
    if (!ctx) return @{};
    ctx->running = NO;
    AudioQueueStop(ctx->aq, true);
    AudioQueueDispose(ctx->aq, true);
    if (ctx->extFile) ExtAudioFileDispose(ctx->extFile);

    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    double durS = (double)(mach_absolute_time() - ctx->startMach) * tb.numer / tb.denom / 1e9;
    uint64_t totalSamples = ctx->totalFrames * ctx->channels;
    double rms = totalSamples > 0 ? sqrt(ctx->sumSq / totalSamples) : 0.0;
    double rmsDb = rms > 1e-9 ? 20.0 * log10(rms) : -120.0;
    double peakDb = ctx->peak > 1e-9 ? 20.0 * log10(ctx->peak) : -120.0;
    double silencePct = ctx->totalWindows > 0 ? (100.0 * ctx->silentWindows / ctx->totalWindows) : 100.0;

    NSMutableDictionary *res = [@{
        @"ok": @YES,
        @"duration_s": @(round(durS * 1000.0) / 1000.0),
        @"sample_rate": @((int)ctx->sampleRate),
        @"channels": @(ctx->channels),
        @"callbacks": @(ctx->callbacks),
        @"frames": @(ctx->totalFrames),
        @"peak_dbfs": @(round(peakDb * 10.0) / 10.0),
        @"rms_dbfs": @(round(rmsDb * 10.0) / 10.0),
        @"silence_pct": @(round(silencePct * 10.0) / 10.0),
        @"has_audio": @(peakDb > -55.0),
        @"clipped_samples": @(ctx->clippedSamples),
    } mutableCopy];
    if (outPath.length) res[@"path"] = outPath;
    ctx->tapObj = nil;
    free(ctx);
    return res;
}

static void AudioCmd(double duration, NSString *outPath, pid_t pid) {
    if (duration < 0.2) duration = 0.2;
    if (duration > 60.0) duration = 60.0;
    NSString *err = nil;
    AudioTapCtx *ctx = AudioTapStart(outPath, pid, &err);
    if (!ctx) Die(@"audio capture failed: %@", err ?: @"unknown");
    usleep((useconds_t)(duration * 1e6));
    NSDictionary *res = AudioTapStop(ctx, outPath);
    NSData *outJson = [NSJSONSerialization dataWithJSONObject:res options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    puts([[NSString alloc] initWithData:outJson encoding:NSUTF8StringEncoding].UTF8String);
}

static BOOL MuxVideoAndAudio(NSString *videoPath, NSString *audioPath, NSString *outPath, NSString **outErr) {
    AVMutableComposition *comp = [AVMutableComposition composition];
    AVURLAsset *vAsset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:videoPath] options:nil];
    AVURLAsset *aAsset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:audioPath] options:nil];
    AVAssetTrack *vTrack = [[vAsset tracksWithMediaType:AVMediaTypeVideo] firstObject];
    AVAssetTrack *aTrack = [[aAsset tracksWithMediaType:AVMediaTypeAudio] firstObject];
    if (!vTrack) { if (outErr) *outErr = @"no video track"; return NO; }
    NSError *err = nil;
    AVMutableCompositionTrack *cv = [comp addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    cv.preferredTransform = vTrack.preferredTransform;
    [cv insertTimeRange:CMTimeRangeMake(kCMTimeZero, vAsset.duration) ofTrack:vTrack atTime:kCMTimeZero error:&err];
    if (aTrack && CMTimeCompare(aAsset.duration, kCMTimeZero) > 0) {
        CMTime dur = CMTimeMinimum(vAsset.duration, aAsset.duration);
        AVMutableCompositionTrack *ca = [comp addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
        [ca insertTimeRange:CMTimeRangeMake(kCMTimeZero, dur) ofTrack:aTrack atTime:kCMTimeZero error:&err];
    }
    [[NSFileManager defaultManager] removeItemAtPath:outPath error:nil];
    AVAssetExportSession *exp = [[AVAssetExportSession alloc] initWithAsset:comp presetName:AVAssetExportPresetPassthrough];
    exp.outputURL = [NSURL fileURLWithPath:outPath];
    exp.outputFileType = AVFileTypeMPEG4;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [exp exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(sem); }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
    if (exp.status != AVAssetExportSessionStatusCompleted) {
        if (outErr) *outErr = exp.error.localizedDescription ?: @"mux failed";
        return NO;
    }
    return YES;
}

#pragma mark - Record

static void Record(double duration, NSString *outPath, int fps, BOOL withAudio, pid_t audioPid) {
    static NSString *reqPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/record-req.json";
    static NSString *donePath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/record-done.json";
    NSDate *before = [[[NSFileManager defaultManager] attributesOfItemAtPath:donePath error:nil] fileModificationDate];
    NSDictionary *req = @{@"duration": @(duration), @"fps": @(fps)};
    NSData *reqData = [NSJSONSerialization dataWithJSONObject:req options:0 error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:reqPath.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0777} error:nil];
    [reqData writeToFile:reqPath atomically:YES];

    NSString *tmpAudio = @"/tmp/aic-rec-audio.m4a";
    AudioTapCtx *audioCtx = NULL;
    NSString *audioErr = nil;
    if (withAudio) {
        audioCtx = AudioTapStart(tmpAudio, audioPid, &audioErr);
    }
    notify_post("com.mellamocarl.agenticidevicecontrol/record");

    NSDate *now = nil;
    int maxPolls = (int)((duration + 12.0) * 20); // 50ms polls
    for (int i = 0; i < maxPolls; i++) {
        now = [[[NSFileManager defaultManager] attributesOfItemAtPath:donePath error:nil] fileModificationDate];
        if (now && (!before || [now compare:before] == NSOrderedDescending)) break;
        now = nil; usleep(50000);
    }
    NSDictionary *audioRes = audioCtx ? AudioTapStop(audioCtx, nil) : nil;
    if (!now) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpAudio error:nil];
        Die(@"SpringBoard did not finish recording (is the tweak loaded?)");
    }
    NSData *resData = [NSData dataWithContentsOfFile:donePath];
    NSMutableDictionary *res = resData ? [[NSJSONSerialization JSONObjectWithData:resData options:0 error:nil] mutableCopy] : nil;
    if (!res || ![res[@"ok"] boolValue]) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpAudio error:nil];
        Die(@"record failed: %@", res[@"error"] ?: @"unknown");
    }
    NSString *src = res[@"path"];
    NSString *dest = outPath.length ? outPath : src;
    if (withAudio) {
        if (audioRes) {
            res[@"audio"] = audioRes;
            NSString *muxErr = nil;
            // The export runs in a system daemon that cannot write to root-only folders: mux next to
            // the source, then copy. If muxing fails, still deliver the silent video.
            NSString *muxOut = [src.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"record-muxed.mp4"];
            BOOL muxed = MuxVideoAndAudio(src, tmpAudio, muxOut, &muxErr);
            if (!muxed) res[@"audio_mux_error"] = muxErr ?: @"unknown";
            NSString *from = muxed ? muxOut : src;
            if (![dest isEqualToString:from]) {
                NSError *err = nil;
                [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
                if (![[NSFileManager defaultManager] copyItemAtPath:from toPath:dest error:&err])
                    Die(@"cannot copy video to %@: %@", dest, err.localizedDescription);
            }
            [[NSFileManager defaultManager] removeItemAtPath:muxOut error:nil];
            res[@"path"] = dest;
        } else if (audioErr) {
            res[@"audio"] = @{@"ok": @NO, @"error": audioErr};
        }
        [[NSFileManager defaultManager] removeItemAtPath:tmpAudio error:nil];
    } else if (outPath.length && ![outPath isEqualToString:src]) {
        [[NSFileManager defaultManager] removeItemAtPath:outPath error:nil];
        NSError *err = nil;
        if (![[NSFileManager defaultManager] copyItemAtPath:src toPath:outPath error:&err])
            Die(@"cannot copy video to %@: %@", outPath, err.localizedDescription);
        res[@"path"] = outPath;
    }
    NSData *outJson = [NSJSONSerialization dataWithJSONObject:res options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    puts([[NSString alloc] initWithData:outJson encoding:NSUTF8StringEncoding].UTF8String);
}

#pragma mark - Main

static void StreamCmd(NSString *action, int port, int fps, double quality) {
    NSString *dir = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol";
    NSString *reqPath = [dir stringByAppendingPathComponent:@"stream-req.json"];
    NSString *statusPath = [dir stringByAppendingPathComponent:@"stream-status.json"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0777} error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:statusPath error:nil];

    const char *notif = "com.mellamocarl.agenticidevicecontrol/stream-status";
    if ([action isEqualToString:@"start"]) {
        NSData *req = [NSJSONSerialization dataWithJSONObject:@{@"port": @(port), @"fps": @(fps), @"quality": @(quality)} options:0 error:nil];
        [req writeToFile:reqPath atomically:YES];
        notif = "com.mellamocarl.agenticidevicecontrol/stream-start";
    } else if ([action isEqualToString:@"stop"]) {
        notif = "com.mellamocarl.agenticidevicecontrol/stream-stop";
    }
    notify_post(notif);

    NSData *data = nil;
    for (int i = 0; i < 40; i++) {
        usleep(50000);
        data = [NSData dataWithContentsOfFile:statusPath];
        if (data.length) break;
    }
    if (!data.length) Die(@"stream: no response from SpringBoard");
    puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
}

static void Usage(void) {
    puts("aic - AgenticiDeviceControl\n"
         "Coordinates are UI points in the current orientation (same space as a default screenshot).\n\n"
         "  aic screenshot [file.png|file.jpg] [--full] [--native] [--quality 0.7]\n"
         "  aic record [seconds=3] [out.mp4] [--fps 30] [--audio] [--pid PID]  (H.264 + optional AAC + metrics JSON)\n"
         "  aic audio [seconds=3] [out.m4a|out.wav] [--pid PID]                (system/process audio + dBFS/silence JSON)\n"
         "  aic stream start|stop|status [--port 8765] [--fps 20] [--quality 0.7]\n"
         "  aic tap X Y\n"
         "  aic doubletap X Y\n"
         "  aic longpress X Y [seconds=1]\n"
         "  aic swipe X1 Y1 X2 Y2 [seconds=0.3]\n"
         "  aic drag X1 Y1 X2 Y2 [seconds=1] [hold=0.6]   (long-press, then move)\n"
         "  aic gesture <name> [options]     control-center, notification-center, home, app-switcher,\n"
         "                                   next-app, prev-app, spotlight, back, scroll, pinch-in,\n"
         "                                   pinch-out, rotate, or custom <file.json|json>\n"
         "  aic rotate portrait|landscape-left|landscape-right|upside-down|auto\n"
         "                                   hold an orientation (upside-down: iPad only; auto: release)\n"
         "  aic touches on|off|status        toggle on-screen touch visualizer (off by default;\n"
         "                                   or pass --show-touches to any touch/gesture command)\n"
         "  aic type \"text\"          (accents and emoji included)\n"
         "  aic key return|esc|cmd+space|...\n"
         "  aic button home|lock|volup|voldown|mute [hold seconds]\n"
         "  aic open <bundle id | url>\n"
         "  aic info                 (orientation, size, frontmost app, lock state as JSON)\n"
         "  aic respring [url]       (relaunch SpringBoard from inside the session, then open url)\n"
         "  aic wait SECONDS");
}

static double Arg(NSArray<NSString *> *a, NSUInteger i, double fallback) {
    return i < a.count ? a[i].doubleValue : fallback;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSMutableArray<NSString *> *a = [NSMutableArray array];
        for (int i = 1; i < argc; i++) {
            NSString *arg = @(argv[i]);
            if ([arg isEqualToString:@"--show-touches"]) gShowTouchesOverride = 1;
            else if ([arg isEqualToString:@"--no-show-touches"]) gShowTouchesOverride = 0;
            else [a addObject:arg];
        }
        if (!a.count || [a[0] isEqualToString:@"help"] || [a[0] hasPrefix:@"-h"]) { Usage(); return 0; }
        NSString *cmd = a[0];

        if ([cmd isEqualToString:@"screenshot"] || [cmd isEqualToString:@"shot"]) {
            NSString *path = @"/tmp/aic.png"; BOOL full = NO, raw = NO; double q = 0.7;
            for (NSUInteger i = 1; i < a.count; i++) {
                if ([a[i] isEqualToString:@"--full"]) full = YES;
                else if ([a[i] isEqualToString:@"--native"]) raw = YES;
                else if ([a[i] isEqualToString:@"--quality"] && i + 1 < a.count) q = a[++i].doubleValue;
                else path = a[i];
            }
            Screenshot(path, full, raw, q);
        } else if ([cmd isEqualToString:@"record"] || [cmd isEqualToString:@"rec"]) {
            double dur = 3.0; int fps = 30; NSString *out = @"/tmp/aic.mp4"; BOOL withAudio = NO; pid_t apid = 0;
            for (NSUInteger i = 1; i < a.count; i++) {
                if ([a[i] isEqualToString:@"--fps"] && i + 1 < a.count) fps = a[++i].intValue;
                else if ([a[i] isEqualToString:@"--audio"]) withAudio = YES;
                else if ([a[i] isEqualToString:@"--pid"] && i + 1 < a.count) { apid = (pid_t)a[++i].intValue; withAudio = YES; }
                else if ([a[i] hasSuffix:@".mp4"] || [a[i] hasPrefix:@"/"]) out = a[i];
                else if (a[i].doubleValue > 0) dur = a[i].doubleValue;
            }
            Record(dur, out, fps, withAudio, apid);
        } else if ([cmd isEqualToString:@"audio"]) {
            double dur = 3.0; NSString *out = @"/tmp/aic.m4a"; pid_t apid = 0;
            for (NSUInteger i = 1; i < a.count; i++) {
                if ([a[i] isEqualToString:@"--pid"] && i + 1 < a.count) apid = (pid_t)a[++i].intValue;
                else if ([a[i] hasSuffix:@".m4a"] || [a[i] hasSuffix:@".wav"] || [a[i] hasPrefix:@"/"]) out = a[i];
                else if (a[i].doubleValue > 0) dur = a[i].doubleValue;
            }
            AudioCmd(dur, out, apid);
        } else if ([cmd isEqualToString:@"stream"]) {
            NSString *action = a.count > 1 ? a[1].lowercaseString : @"status";
            int port = 8765, fps = 20; double q = 0.7;
            for (NSUInteger i = 2; i < a.count; i++) {
                if ([a[i] isEqualToString:@"--port"] && i + 1 < a.count) port = a[++i].intValue;
                else if ([a[i] isEqualToString:@"--fps"] && i + 1 < a.count) fps = a[++i].intValue;
                else if ([a[i] isEqualToString:@"--quality"] && i + 1 < a.count) q = a[++i].doubleValue;
            }
            StreamCmd(action, port, fps, q);
        } else if ([cmd isEqualToString:@"gesture"]) {
            RunGestureCmd(a);
        } else if ([cmd isEqualToString:@"touches"]) {
            NSString *act = a.count > 1 ? a[1].lowercaseString : @"status";
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm createDirectoryAtPath:[kShowTouchesFlagPath stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
            if ([act isEqualToString:@"on"]) {
                [@"1" writeToFile:kShowTouchesFlagPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
                puts("{\"enabled\": true}");
            } else if ([act isEqualToString:@"off"]) {
                [fm removeItemAtPath:kShowTouchesFlagPath error:nil];
                SendOverlayClear();
                puts("{\"enabled\": false}");
            } else {
                printf("{\"enabled\": %s}\n", [fm fileExistsAtPath:kShowTouchesFlagPath] ? "true" : "false");
            }
        } else if ([cmd isEqualToString:@"tap"] || [cmd isEqualToString:@"doubletap"]) {
            if (a.count < 3) Die(@"usage: %@ X Y", cmd);
            Geometry g = GetGeometry();
            int times = [cmd isEqualToString:@"doubletap"] ? 2 : 1;
            for (int i = 0; i < times; i++) { Drag(g, Arg(a, 1, 0), Arg(a, 2, 0), Arg(a, 1, 0), Arg(a, 2, 0), 0.05, 0); usleep(80000); }
        } else if ([cmd isEqualToString:@"longpress"]) {
            if (a.count < 3) Die(@"usage: longpress X Y [seconds]");
            Geometry g = GetGeometry();
            Drag(g, Arg(a, 1, 0), Arg(a, 2, 0), Arg(a, 1, 0), Arg(a, 2, 0), 0.05, Arg(a, 3, 1));
        } else if ([cmd isEqualToString:@"swipe"] || [cmd isEqualToString:@"drag"]) {
            if (a.count < 5) Die(@"usage: %@ X1 Y1 X2 Y2 [seconds]", cmd);
            Geometry g = GetGeometry();
            BOOL drag = [cmd isEqualToString:@"drag"];
            Drag(g, Arg(a, 1, 0), Arg(a, 2, 0), Arg(a, 3, 0), Arg(a, 4, 0), Arg(a, 5, drag ? 1 : 0.3), drag ? Arg(a, 6, 0.6) : 0);
        } else if ([cmd isEqualToString:@"type"]) {
            if (a.count < 2) Die(@"usage: type \"text\"");
            TypeText([[a subarrayWithRange:NSMakeRange(1, a.count - 1)] componentsJoinedByString:@" "]);
        } else if ([cmd isEqualToString:@"paste"]) {
            TypeUnicode([[a subarrayWithRange:NSMakeRange(1, a.count - 1)] componentsJoinedByString:@" "]);
        } else if ([cmd isEqualToString:@"key"]) {
            if (a.count < 2) Die(@"usage: key NAME[+NAME...]");
            for (NSUInteger i = 1; i < a.count; i++) KeyCombo(a[i]);
        } else if ([cmd isEqualToString:@"button"]) {
            if (a.count < 2) Die(@"usage: button home|lock|volup|voldown|mute");
            NSString *b = a[1].lowercaseString; double hold = Arg(a, 2, 0.05);
            uint32_t usage = [b isEqualToString:@"home"] ? 0x40 : [b isEqualToString:@"lock"] ? 0x30 :
                [b isEqualToString:@"volup"] ? 0xE9 : [b isEqualToString:@"voldown"] ? 0xEA : [b isEqualToString:@"mute"] ? 0xE2 : 0;
            if (!usage) Die(@"unknown button '%@'", b);
            Press(0x0C, usage, hold);
        } else if ([cmd isEqualToString:@"open"]) {
            if (a.count < 2) Die(@"usage: open <bundle id | url>");
            dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_NOW);
            id ws = [NSClassFromString(@"LSApplicationWorkspace") performSelector:@selector(defaultWorkspace)];
            BOOL ok = YES;
            if ([a[1] containsString:@":"]) ok = [(id<AICWorkspace>)ws openSensitiveURL:[NSURL URLWithString:a[1]] withOptions:nil];
            else [ws performSelector:@selector(openApplicationWithBundleID:) withObject:a[1]];
            if (!ok) Die(@"could not open %@", a[1]);
        } else if ([cmd isEqualToString:@"rotate"]) {
            if (a.count < 2) Die(@"usage: rotate portrait|landscape-left|landscape-right|upside-down|auto");
            RotateCmd(a[1]);
        } else if ([cmd isEqualToString:@"info"]) {
            Geometry g = GetGeometry();
            NSMutableDictionary *info = [SpringBoardInfo() mutableCopy];
            if (!info) Die(@"SpringBoard did not answer (safe mode, or the tweak is not loaded)");
            info[@"pointWidth"] = @(IsLandscape(g.orientation) ? g.ph / g.scale : g.pw / g.scale);
            info[@"pointHeight"] = @(IsLandscape(g.orientation) ? g.pw / g.scale : g.ph / g.scale);
            info[@"scale"] = @(g.scale);
            NSData *json = [NSJSONSerialization dataWithJSONObject:info options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
            puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
        } else if ([cmd isEqualToString:@"respring"]) {
            // A value that is not a URL leaves the respring screen (black, spinner) stuck.
            if (a.count > 1 && ![NSURL URLWithString:a[1]].scheme.length) Die(@"respring takes a URL, for example prefs:root=General");
            NSString *urlPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/respring-url";
            if (a.count > 1) [a[1] writeToFile:urlPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            else [[NSFileManager defaultManager] removeItemAtPath:urlPath error:nil];
            notify_post("com.mellamocarl.agenticidevicecontrol/respring");
        } else if ([cmd isEqualToString:@"wait"]) {
            usleep((useconds_t)(Arg(a, 1, 1) * 1e6));
        } else {
            Usage(); return 1;
        }
    }
    return 0;
}
