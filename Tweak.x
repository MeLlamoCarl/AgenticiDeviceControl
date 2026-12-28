// AgenticiDeviceControl by MeLlamoCarl.
// SpringBoard side: answers "info" requests from the aic tool with the interface orientation,
// frontmost app and lock state, written as JSON to a cache file.

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <notify.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>

static NSString *const kCacheDir = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol";
static NSString *const kInfoPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/info.json";
static NSString *const kRecReqPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/record-req.json";
static NSString *const kRecDonePath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/record-done.json";
static NSString *const kRecVideoPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/record.mp4";
static NSString *const kStreamReqPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/stream-req.json";
static NSString *const kStreamStatusPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/stream-status.json";

typedef void (*CARenderServerRenderDisplayFn)(kern_return_t, CFStringRef, IOSurfaceRef, int, int);

static double NowMs(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e6;
}

static void EnsureCacheDir(void) {
    [[NSFileManager defaultManager] createDirectoryAtPath:kCacheDir
        withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0777} error:nil];
}

@interface SpringBoard : UIApplication
- (id)_accessibilityFrontMostApplication;
- (UIInterfaceOrientation)activeInterfaceOrientation;
@end
@interface SBApplication : NSObject
@property (nonatomic, readonly) NSString *bundleIdentifier;
@end
@interface SBLockScreenManager : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isUILocked;
@end

extern UIImage *_UICreateScreenUIImage(void);
static NSString *const kShotPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/shot.png";

static void WriteShot(void) {
    UIImage *image = _UICreateScreenUIImage();
    if (!image.CGImage) return;
    // Save the raw pixels; the aic tool rotates and scales them.
    NSData *png = UIImagePNGRepresentation([UIImage imageWithCGImage:image.CGImage]);
    [png writeToFile:kShotPath atomically:YES];
}

@interface SBSRelaunchAction : NSObject
+ (instancetype)actionWithReason:(NSString *)reason options:(NSUInteger)options targetURL:(NSURL *)url;
@end
@interface FBSSystemService : NSObject
+ (instancetype)sharedService;
- (void)sendActions:(NSSet *)actions withResult:(id)result;
@end

static NSString *const kRespringURLPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/respring-url";

// Same relaunch the Settings panels use (RestartRenderServer, fade to black), sent from inside the
// user session. Optional URL (written by aic) opens afterwards, e.g. prefs:root=CCGrid%2B.
static void Respring(void) {
    NSString *urlString = [NSString stringWithContentsOfFile:kRespringURLPath encoding:NSUTF8StringEncoding error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:kRespringURLPath error:nil];
    NSURL *url = urlString.length ? [NSURL URLWithString:[urlString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]] : nil;
    id action = [NSClassFromString(@"SBSRelaunchAction") actionWithReason:@"RestartRenderServer" options:4 targetURL:url];
    [[NSClassFromString(@"FBSSystemService") sharedService] sendActions:[NSSet setWithObject:action] withResult:nil];
}

@interface SBOrientationLockManager : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isUserLocked;
- (UIInterfaceOrientation)userLockOrientation;
- (void)lock:(UIInterfaceOrientation)orientation;
- (void)unlock;
@end

static NSString *const kRotateReqPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/rotate-req";
static NSString *const kRotateSavedPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/rotate-saved";
static long gForcedOrientation = 0; // 0 = not holding any, -1 = unsupported

// Holds an orientation with the system rotation lock (what Control Center uses), so it works with the
// device lying flat. The user's own setting is saved first (0 = unlocked, else the locked orientation)
// and restored by "auto", or on the next launch if SpringBoard restarted in between.
static void ApplyLock(SBOrientationLockManager *manager, long o) {
    // The screen only follows the second call: the first one just updates the lock state.
    [manager lock:o];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if ([manager isUserLocked] && [manager userLockOrientation] == o) [manager lock:o];
    });
}

static void Rotate(long o) {
    Class cls = NSClassFromString(@"SBOrientationLockManager");
    for (NSString *sel in @[@"isUserLocked", @"userLockOrientation", @"lock:", @"unlock"])
        if (![cls instancesRespondToSelector:NSSelectorFromString(sel)]) { gForcedOrientation = -1; return; }
    SBOrientationLockManager *manager = [cls sharedInstance];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *saved = [NSString stringWithContentsOfFile:kRotateSavedPath encoding:NSUTF8StringEncoding error:nil];
    if (o >= 1 && o <= 4) {
        if (!saved) {
            EnsureCacheDir();
            NSString *state = [NSString stringWithFormat:@"%ld", [manager isUserLocked] ? (long)[manager userLockOrientation] : 0L];
            if (![state writeToFile:kRotateSavedPath atomically:YES encoding:NSUTF8StringEncoding error:nil]) return;
        }
        ApplyLock(manager, o);
        gForcedOrientation = o;
    } else {
        if (saved) {
            long previous = saved.integerValue;
            if (previous >= 1 && previous <= 4) ApplyLock(manager, previous); else [manager unlock];
            [fm removeItemAtPath:kRotateSavedPath error:nil];
        }
        gForcedOrientation = 0;
    }
}

static void HandleRotateRequest(void) {
    NSString *request = [NSString stringWithContentsOfFile:kRotateReqPath encoding:NSUTF8StringEncoding error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:kRotateReqPath error:nil];
    if (request) Rotate(request.integerValue);
}

static void WriteInfo(void) {
    SpringBoard *sb = (SpringBoard *)[UIApplication sharedApplication];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    if ([sb respondsToSelector:@selector(activeInterfaceOrientation)]) info[@"orientation"] = @([sb activeInterfaceOrientation]);
    SBApplication *app = [sb respondsToSelector:@selector(_accessibilityFrontMostApplication)] ? [sb _accessibilityFrontMostApplication] : nil;
    info[@"frontmostApp"] = app.bundleIdentifier ?: @"com.apple.springboard";
    info[@"forcedOrientation"] = @(gForcedOrientation);
    Class olm = NSClassFromString(@"SBOrientationLockManager");
    if ([olm instancesRespondToSelector:@selector(isUserLocked)] && [olm instancesRespondToSelector:@selector(userLockOrientation)])
        info[@"rotationLock"] = @([[olm sharedInstance] isUserLocked] ? [[olm sharedInstance] userLockOrientation] : 0);
    Class lsm = NSClassFromString(@"SBLockScreenManager");
    if ([lsm respondsToSelector:@selector(sharedInstance)]) info[@"locked"] = @([[lsm sharedInstance] isUILocked]);
    NSData *json = [NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:kInfoPath.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0777} error:nil];
    [json writeToFile:kInfoPath atomically:YES];
}

#pragma mark - Continuous recording & frame metrics

static void WriteRecordResult(NSDictionary *dict) {
    EnsureCacheDir();
    NSData *json = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    [json writeToFile:kRecDonePath atomically:YES];
}

static uint64_t FastFrameHash(CVPixelBufferRef pb) {
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidth(pb);
    size_t h = CVPixelBufferGetHeight(pb);
    size_t bpr = CVPixelBufferGetBytesPerRow(pb);
    const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(pb);
    uint64_t hash = 14695981039346656037ULL;
    size_t stepY = MAX(1, h / 16);
    size_t stepX = MAX(1, w / 16);
    for (size_t y = stepY / 2; y < h; y += stepY) {
        const uint32_t *row = (const uint32_t *)(base + y * bpr);
        for (size_t x = stepX / 2; x < w; x += stepX) {
            uint32_t px = row[x] & 0x00FFFFFF;
            hash ^= px;
            hash *= 1099511628211ULL;
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    return hash;
}

static BOOL DisplayScanoutIsLandscape(void) {
    Class cad = NSClassFromString(@"CADisplay");
    if (cad && [cad respondsToSelector:@selector(mainDisplay)]) {
        id d = [cad performSelector:@selector(mainDisplay)];
        if (d && [d respondsToSelector:@selector(currentMode)]) {
            id mode = [d performSelector:@selector(currentMode)];
            if (mode && [mode respondsToSelector:@selector(width)] && [mode respondsToSelector:@selector(height)]) {
                NSUInteger mw = ((NSUInteger (*)(id, SEL))objc_msgSend)(mode, @selector(width));
                NSUInteger mh = ((NSUInteger (*)(id, SEL))objc_msgSend)(mode, @selector(height));
                if (mw > 0 && mh > 0) return mw > mh;
            }
        }
    }
    return [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad;
}

// AVAssetWriterInput.transform uses top-left origin (positive angle = clockwise).
static CGAffineTransform TransformForOrientation(UIInterfaceOrientation o, BOOL landscapePanel) {
    if (landscapePanel) {
        switch (o) {
            case UIInterfaceOrientationPortrait:           return CGAffineTransformMakeRotation(M_PI_2);
            case UIInterfaceOrientationPortraitUpsideDown: return CGAffineTransformMakeRotation(-M_PI_2);
            case UIInterfaceOrientationLandscapeLeft:      return CGAffineTransformMakeRotation(M_PI);
            default:                                       return CGAffineTransformIdentity;
        }
    }
    switch (o) {
        case UIInterfaceOrientationPortraitUpsideDown: return CGAffineTransformMakeRotation(M_PI);
        case UIInterfaceOrientationLandscapeRight:     return CGAffineTransformMakeRotation(-M_PI_2);
        case UIInterfaceOrientationLandscapeLeft:      return CGAffineTransformMakeRotation(M_PI_2);
        default:                                       return CGAffineTransformIdentity;
    }
}

// CIImage uses bottom-left origin (negative angle = clockwise).
static CGAffineTransform CITransformForOrientation(UIInterfaceOrientation o, BOOL landscapePanel) {
    if (landscapePanel) {
        switch (o) {
            case UIInterfaceOrientationPortrait:           return CGAffineTransformMakeRotation(-M_PI_2);
            case UIInterfaceOrientationPortraitUpsideDown: return CGAffineTransformMakeRotation(M_PI_2);
            case UIInterfaceOrientationLandscapeLeft:      return CGAffineTransformMakeRotation(M_PI);
            default:                                       return CGAffineTransformIdentity;
        }
    }
    switch (o) {
        case UIInterfaceOrientationPortraitUpsideDown: return CGAffineTransformMakeRotation(M_PI);
        case UIInterfaceOrientationLandscapeRight:     return CGAffineTransformMakeRotation(M_PI_2);
        case UIInterfaceOrientationLandscapeLeft:      return CGAffineTransformMakeRotation(-M_PI_2);
        default:                                       return CGAffineTransformIdentity;
    }
}

static BOOL gRecording = NO;

static void StartRecord(void) {
    if (gRecording) {
        WriteRecordResult(@{@"ok": @NO, @"error": @"recording already in progress"});
        return;
    }
    EnsureCacheDir();
    NSData *reqData = [NSData dataWithContentsOfFile:kRecReqPath];
    NSDictionary *req = reqData ? [NSJSONSerialization JSONObjectWithData:reqData options:0 error:nil] : @{};
    double duration = req[@"duration"] ? [req[@"duration"] doubleValue] : 3.0;
    if (duration < 0.2) duration = 0.2;
    if (duration > 30.0) duration = 30.0;
    int targetFps = req[@"fps"] ? [req[@"fps"] intValue] : 30;
    if (targetFps < 1) targetFps = 1;
    if (targetFps > 60) targetFps = 60;

    UIScreen *screen = [UIScreen mainScreen];
    CGFloat scale = screen.scale > 0 ? screen.scale : 2.0;
    CGFloat bw = screen.bounds.size.width;
    CGFloat bh = screen.bounds.size.height;
    BOOL landscapePanel = DisplayScanoutIsLandscape();
    size_t rawNatW = ((size_t)llround(bw * scale)) & ~1UL;
    size_t rawNatH = ((size_t)llround(bh * scale)) & ~1UL;
    size_t natW = landscapePanel ? MAX(rawNatW, rawNatH) : MIN(rawNatW, rawNatH);
    size_t natH = landscapePanel ? MIN(rawNatW, rawNatH) : MAX(rawNatW, rawNatH);
    size_t rawW = ((size_t)llround(bw)) & ~1UL;
    size_t rawH = ((size_t)llround(bh)) & ~1UL;
    size_t width = landscapePanel ? MAX(rawW, rawH) : MIN(rawW, rawH);
    size_t height = landscapePanel ? MIN(rawW, rawH) : MAX(rawW, rawH);
    SpringBoard *sb = (SpringBoard *)[UIApplication sharedApplication];
    UIInterfaceOrientation orient = [sb respondsToSelector:@selector(activeInterfaceOrientation)] ? [sb activeInterfaceOrientation] : UIInterfaceOrientationPortrait;

    gRecording = YES;
    static dispatch_queue_t recQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ recQueue = dispatch_queue_create("com.mellamocarl.aic.record", DISPATCH_QUEUE_SERIAL); });

    dispatch_async(recQueue, ^{
        void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_NOW);
        CARenderServerRenderDisplayFn renderFn = qc ? dlsym(qc, "CARenderServerRenderDisplay") : NULL;
        if (!renderFn) {
            gRecording = NO;
            WriteRecordResult(@{@"ok": @NO, @"error": @"CARenderServerRenderDisplay unavailable"});
            return;
        }

        CVPixelBufferRef pb = NULL;
        NSDictionary *pbAttrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
        CVReturn cvr = CVPixelBufferCreate(kCFAllocatorDefault, natW, natH, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)pbAttrs, &pb);
        IOSurfaceRef surf = pb ? CVPixelBufferGetIOSurface(pb) : NULL;
        if (cvr != kCVReturnSuccess || !surf) {
            if (pb) CFRelease(pb);
            gRecording = NO;
            WriteRecordResult(@{@"ok": @NO, @"error": [NSString stringWithFormat:@"CVPixelBufferCreate failed (%d)", cvr]});
            return;
        }

        [[NSFileManager defaultManager] removeItemAtPath:kRecVideoPath error:nil];
        NSError *err = nil;
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:kRecVideoPath] fileType:AVFileTypeMPEG4 error:&err];
        if (!writer || err) {
            CFRelease(pb);
            gRecording = NO;
            WriteRecordResult(@{@"ok": @NO, @"error": err.localizedDescription ?: @"AVAssetWriter init failed"});
            return;
        }

        NSDictionary *videoSettings = @{
            AVVideoCodecKey: AVVideoCodecTypeH264,
            AVVideoWidthKey: @(width),
            AVVideoHeightKey: @(height),
            AVVideoCompressionPropertiesKey: @{
                AVVideoAverageBitRateKey: @(4000000),
                AVVideoExpectedSourceFrameRateKey: @(targetFps),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            }
        };
        AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:videoSettings];
        input.expectsMediaDataInRealTime = YES;
        input.transform = TransformForOrientation(orient, landscapePanel);
        AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
        [writer addInput:input];
        if (![writer startWriting]) {
            CFRelease(pb);
            gRecording = NO;
            WriteRecordResult(@{@"ok": @NO, @"error": writer.error.localizedDescription ?: @"startWriting failed"});
            return;
        }
        [writer startSessionAtSourceTime:kCMTimeZero];

        double startMs = NowMs();
        double endMs = startMs + duration * 1000.0;
        double frameIntervalMs = 1000.0 / targetFps;
        int captured = 0, unique = 0, duplicates = 0, drops = 0;
        double totalRenderMs = 0, maxRenderMs = 0, maxFreezeMs = 0;
        uint64_t prevHash = 0;
        double lastUniqueMs = startMs;
        NSMutableArray<NSNumber *> *uniqueIntervals = [NSMutableArray array];

        while (NowMs() < endMs) {
            double tFrameStart = NowMs();
            renderFn(0, CFSTR("LCD"), surf, 0, 0);
            double renderMs = NowMs() - tFrameStart;
            totalRenderMs += renderMs;
            if (renderMs > maxRenderMs) maxRenderMs = renderMs;

            uint64_t h = FastFrameHash(pb);
            double elapsedMs = tFrameStart - startMs;
            if (captured == 0 || h != prevHash) {
                if (captured > 0) {
                    double dt = tFrameStart - lastUniqueMs;
                    [uniqueIntervals addObject:@(dt)];
                    if (dt > maxFreezeMs) maxFreezeMs = dt;
                    if (dt > frameIntervalMs * 1.5) drops++;
                }
                unique++;
                lastUniqueMs = tFrameStart;
                prevHash = h;
            } else {
                duplicates++;
                double freeze = tFrameStart - lastUniqueMs;
                if (freeze > maxFreezeMs) maxFreezeMs = freeze;
            }

            if (input.isReadyForMoreMediaData) {
                CMTime pts = CMTimeMake((int64_t)llround(elapsedMs * 1000.0), 1000000);
                [adaptor appendPixelBuffer:pb withPresentationTime:pts];
            }
            captured++;

            double nextTarget = startMs + captured * frameIntervalMs;
            double sleepMs = nextTarget - NowMs();
            if (sleepMs > 0.5) usleep((useconds_t)(sleepMs * 1000.0));
        }

        double actualDurationS = (NowMs() - startMs) / 1000.0;
        [input markAsFinished];
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(sem); }];
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
        CFRelease(pb);
        gRecording = NO;

        double p95 = 0;
        if (uniqueIntervals.count > 0) {
            NSArray<NSNumber *> *sorted = [uniqueIntervals sortedArrayUsingSelector:@selector(compare:)];
            NSUInteger idx = (NSUInteger)MIN((double)sorted.count - 1, floor(sorted.count * 0.95));
            p95 = sorted[idx].doubleValue;
        }

        WriteRecordResult(@{
            @"ok": @(writer.status == AVAssetWriterStatusCompleted),
            @"error": writer.error ? writer.error.localizedDescription : [NSNull null],
            @"path": kRecVideoPath,
            @"width": @(width),
            @"height": @(height),
            @"orientation": @(orient),
            @"duration_s": @(round(actualDurationS * 1000.0) / 1000.0),
            @"target_fps": @(targetFps),
            @"captured_frames": @(captured),
            @"unique_frames": @(unique),
            @"duplicate_frames": @(duplicates),
            @"capture_fps": @(round((captured / actualDurationS) * 10.0) / 10.0),
            @"effective_fps": @(round((unique / actualDurationS) * 10.0) / 10.0),
            @"avg_render_ms": @(captured ? round((totalRenderMs / captured) * 100.0) / 100.0 : 0),
            @"max_render_ms": @(round(maxRenderMs * 100.0) / 100.0),
            @"max_freeze_ms": @(round(maxFreezeMs * 100.0) / 100.0),
            @"p95_unique_interval_ms": @(round(p95 * 100.0) / 100.0),
            @"stutter_events": @(drops),
        });
    });
}

#pragma mark - Live HTTP MJPEG stream

static volatile BOOL gStreamRunning = NO;
static int gStreamSock = -1;
static int gStreamPort = 8765;
static int gStreamFps = 20;
static double gStreamQuality = 0.7;
static volatile int gStreamClients = 0;
static volatile uint64_t gStreamSentFrames = 0;
static double gStreamAvgRenderMs = 0;
static double gStreamAvgEncodeMs = 0;
static size_t gStreamWidth = 0;
static size_t gStreamHeight = 0;
static UIInterfaceOrientation gStreamOrient = UIInterfaceOrientationPortrait;

static NSDictionary *StreamStatusDict(NSString *err) {
    return @{
        @"ok": @(err == nil),
        @"error": err ?: [NSNull null],
        @"running": @(gStreamRunning),
        @"bind": @"127.0.0.1",
        @"port": @(gStreamPort),
        @"fps": @(gStreamFps),
        @"quality": @(round(gStreamQuality * 100.0) / 100.0),
        @"clients": @(gStreamClients),
        @"sent_frames": @(gStreamSentFrames),
        @"avg_render_ms": @(round(gStreamAvgRenderMs * 100.0) / 100.0),
        @"avg_encode_ms": @(round(gStreamAvgEncodeMs * 100.0) / 100.0),
        @"width": @(gStreamWidth),
        @"height": @(gStreamHeight),
        @"orientation": @(gStreamOrient),
    };
}

static void WriteStreamStatus(NSString *err) {
    EnsureCacheDir();
    NSData *json = [NSJSONSerialization dataWithJSONObject:StreamStatusDict(err)
        options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    [json writeToFile:kStreamStatusPath atomically:YES];
}

static BOOL SendAll(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    while (len > 0) {
        ssize_t n = send(fd, p, len, 0);
        if (n <= 0) return NO;
        p += n;
        len -= (size_t)n;
    }
    return YES;
}

static NSData *CaptureJPEGFrame(double quality, double *outRenderMs, double *outEncodeMs) {
    static dispatch_queue_t capQueue;
    static dispatch_once_t once;
    static CARenderServerRenderDisplayFn renderFn = NULL;
    static CIContext *ciCtx = nil;
    static CGColorSpaceRef srgb = NULL;
    static CVPixelBufferRef pb = NULL;
    static IOSurfaceRef surf = NULL;
    static size_t pbW = 0, pbH = 0;
    dispatch_once(&once, ^{
        capQueue = dispatch_queue_create("com.mellamocarl.aic.stream.cap", DISPATCH_QUEUE_SERIAL);
        void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_NOW);
        if (qc) renderFn = dlsym(qc, "CARenderServerRenderDisplay");
        ciCtx = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO}];
        srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    });

    __block NSData *jpeg = nil;
    __block double rMs = 0, eMs = 0;
    dispatch_sync(capQueue, ^{
        @autoreleasepool {
            if (!renderFn) return;
            __block CGFloat bw = 0, bh = 0, scale = 2.0;
            __block UIInterfaceOrientation orient = UIInterfaceOrientationPortrait;
            dispatch_sync(dispatch_get_main_queue(), ^{
                UIScreen *screen = [UIScreen mainScreen];
                scale = screen.scale > 0 ? screen.scale : 2.0;
                bw = screen.bounds.size.width;
                bh = screen.bounds.size.height;
                SpringBoard *sb = (SpringBoard *)[UIApplication sharedApplication];
                if ([sb respondsToSelector:@selector(activeInterfaceOrientation)]) orient = [sb activeInterfaceOrientation];
            });
            BOOL landscapePanel = DisplayScanoutIsLandscape();
            size_t rawNatW = ((size_t)llround(bw * scale)) & ~1UL;
            size_t rawNatH = ((size_t)llround(bh * scale)) & ~1UL;
            size_t natW = landscapePanel ? MAX(rawNatW, rawNatH) : MIN(rawNatW, rawNatH);
            size_t natH = landscapePanel ? MIN(rawNatW, rawNatH) : MAX(rawNatW, rawNatH);
            if (natW == 0 || natH == 0) return;
            if (!pb || pbW != natW || pbH != natH) {
                if (pb) { CFRelease(pb); pb = NULL; surf = NULL; }
                NSDictionary *pbAttrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
                if (CVPixelBufferCreate(kCFAllocatorDefault, natW, natH, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)pbAttrs, &pb) == kCVReturnSuccess && pb) {
                    surf = CVPixelBufferGetIOSurface(pb);
                    pbW = natW; pbH = natH;
                }
            }
            if (!surf) return;

            double t0 = NowMs();
            renderFn(0, CFSTR("LCD"), surf, 0, 0);
            rMs = NowMs() - t0;

            double t1 = NowMs();
            CIImage *img = [CIImage imageWithCVPixelBuffer:pb];
            CGFloat invScale = 1.0 / scale;
            CGAffineTransform tx = CGAffineTransformConcat(CGAffineTransformMakeScale(invScale, invScale), CITransformForOrientation(orient, landscapePanel));
            img = [img imageByApplyingTransform:tx];
            jpeg = [ciCtx JPEGRepresentationOfImage:img colorSpace:srgb options:@{(id)kCGImageDestinationLossyCompressionQuality: @(quality)}];
            eMs = NowMs() - t1;

            gStreamWidth = ((size_t)llround(bw)) & ~1UL;
            gStreamHeight = ((size_t)llround(bh)) & ~1UL;
            gStreamOrient = orient;
            gStreamAvgRenderMs = gStreamAvgRenderMs == 0 ? rMs : (gStreamAvgRenderMs * 0.85 + rMs * 0.15);
            gStreamAvgEncodeMs = gStreamAvgEncodeMs == 0 ? eMs : (gStreamAvgEncodeMs * 0.85 + eMs * 0.15);
        }
    });
    if (outRenderMs) *outRenderMs = rMs;
    if (outEncodeMs) *outEncodeMs = eMs;
    return jpeg;
}

static void HandleStreamClient(int fd) {
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    struct timeval tv = { .tv_sec = 5, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    char reqBuf[1024];
    ssize_t n = recv(fd, reqBuf, sizeof(reqBuf) - 1, 0);
    if (n <= 0) { close(fd); return; }
    reqBuf[n] = 0;

    if (strncmp(reqBuf, "GET /stream", 11) == 0) {
        const char *hdr =
            "HTTP/1.1 200 OK\r\n"
            "Content-Type: multipart/x-mixed-replace; boundary=aicframe\r\n"
            "Cache-Control: no-cache, no-store, must-revalidate\r\n"
            "Connection: close\r\n\r\n";
        if (!SendAll(fd, hdr, strlen(hdr))) { close(fd); return; }
        __sync_add_and_fetch(&gStreamClients, 1);
        while (gStreamRunning) {
            double tStart = NowMs();
            NSData *jpeg = CaptureJPEGFrame(gStreamQuality, NULL, NULL);
            if (jpeg.length > 0) {
                char part[160];
                int plen = snprintf(part, sizeof(part),
                    "--aicframe\r\nContent-Type: image/jpeg\r\nContent-Length: %lu\r\n\r\n",
                    (unsigned long)jpeg.length);
                if (!SendAll(fd, part, (size_t)plen) || !SendAll(fd, jpeg.bytes, jpeg.length) || !SendAll(fd, "\r\n", 2)) {
                    break;
                }
                __sync_add_and_fetch(&gStreamSentFrames, 1);
            }
            double intervalMs = 1000.0 / (gStreamFps > 0 ? gStreamFps : 20);
            double sleepMs = intervalMs - (NowMs() - tStart);
            if (sleepMs > 1.0) usleep((useconds_t)(sleepMs * 1000.0));
        }
        __sync_sub_and_fetch(&gStreamClients, 1);
    } else if (strncmp(reqBuf, "GET /frame", 10) == 0) {
        NSData *jpeg = CaptureJPEGFrame(gStreamQuality, NULL, NULL);
        if (jpeg.length > 0) {
            char hdr[200];
            int hlen = snprintf(hdr, sizeof(hdr),
                "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: %lu\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n",
                (unsigned long)jpeg.length);
            SendAll(fd, hdr, (size_t)hlen);
            SendAll(fd, jpeg.bytes, jpeg.length);
        }
    } else if (strncmp(reqBuf, "GET /metrics", 12) == 0) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:StreamStatusDict(nil) options:0 error:nil];
        char hdr[200];
        int hlen = snprintf(hdr, sizeof(hdr),
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %lu\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n",
            (unsigned long)json.length);
        SendAll(fd, hdr, (size_t)hlen);
        SendAll(fd, json.bytes, json.length);
    } else {
        const char *html =
            "<!doctype html><html><head><meta charset=utf-8><title>aic live</title>"
            "<style>body{margin:0;background:#111;color:#eee;font-family:system-ui;display:flex;flex-direction:column;align-items:center;height:100vh}"
            "#bar{padding:8px 14px;font-size:13px;color:#aaa;width:100%;box-sizing:border-box;display:flex;justify-content:space-between;background:#1a1a1a}"
            "img{max-width:100%;max-height:calc(100vh - 38px);object-fit:contain;margin:auto}</style></head>"
            "<body><div id=bar><span>AgenticiDeviceControl Live</span><span id=st>connecting...</span></div>"
            "<img src='/stream'><script>setInterval(async()=>{try{let r=await fetch('/metrics');let m=await r.json();"
            "document.getElementById('st').textContent=`${m.width}x${m.height} | ${m.fps} fps | render ${m.avg_render_ms}ms | enc ${m.avg_encode_ms}ms | frames ${m.sent_frames}`;"
            "}catch(e){}},1000);</script></body></html>";
        char hdr[200];
        int hlen = snprintf(hdr, sizeof(hdr),
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n",
            strlen(html));
        SendAll(fd, hdr, (size_t)hlen);
        SendAll(fd, html, strlen(html));
    }
    close(fd);
}

static void StopStream(void) {
    gStreamRunning = NO;
    if (gStreamSock >= 0) {
        int s = gStreamSock;
        gStreamSock = -1;
        shutdown(s, SHUT_RDWR);
        close(s);
    }
    WriteStreamStatus(nil);
}

static void StartStream(void) {
    EnsureCacheDir();
    NSData *reqData = [NSData dataWithContentsOfFile:kStreamReqPath];
    NSDictionary *req = reqData ? [NSJSONSerialization JSONObjectWithData:reqData options:0 error:nil] : @{};
    int port = req[@"port"] ? [req[@"port"] intValue] : 8765;
    if (port < 1024 || port > 65535) port = 8765;
    int fps = req[@"fps"] ? [req[@"fps"] intValue] : 20;
    if (fps < 1) fps = 1;
    if (fps > 60) fps = 60;
    double quality = req[@"quality"] ? [req[@"quality"] doubleValue] : 0.7;
    if (quality < 0.1) quality = 0.1;
    if (quality > 1.0) quality = 1.0;

    if (gStreamRunning) StopStream();

    int sock = socket(AF_INET, SOCK_STREAM, 0);
    if (sock < 0) { WriteStreamStatus(@"socket() failed"); return; }
    int reuse = 1;
    setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons((uint16_t)port);
    if (bind(sock, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(sock, 8) < 0) {
        close(sock);
        WriteStreamStatus([NSString stringWithFormat:@"bind/listen on port %d failed", port]);
        return;
    }

    gStreamSock = sock;
    gStreamPort = port;
    gStreamFps = fps;
    gStreamQuality = quality;
    gStreamSentFrames = 0;
    gStreamAvgRenderMs = 0;
    gStreamAvgEncodeMs = 0;
    gStreamRunning = YES;
    WriteStreamStatus(nil);

    dispatch_queue_t acceptQ = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_async(acceptQ, ^{
        while (gStreamRunning) {
            struct sockaddr_in caddr;
            socklen_t clen = sizeof(caddr);
            int cfd = accept(sock, (struct sockaddr *)&caddr, &clen);
            if (cfd < 0) {
                if (!gStreamRunning) break;
                usleep(10000);
                continue;
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                HandleStreamClient(cfd);
            });
        }
    });
}

#pragma mark - Touch Visualizer Overlay (UDP 127.0.0.1:47321)

#define kTouchOverlayPort 47321

@interface AICTouchDot : NSObject
@property (nonatomic, assign) int fid;
@property (nonatomic, assign) CGPoint point;
@property (nonatomic, assign) BOOL down;
@property (nonatomic, assign) double lastUpdate;
@property (nonatomic, strong) NSMutableArray<NSValue *> *trail;
@end

@implementation AICTouchDot
- (instancetype)init {
    if ((self = [super init])) { _trail = [NSMutableArray array]; }
    return self;
}
@end

@interface AICTouchOverlayView : UIView
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, AICTouchDot *> *dots;
@property (nonatomic, assign) long uiOrientation;
@end

@implementation AICTouchOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _dots = [NSMutableDictionary dictionary];
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (CGPoint)mapUIPoint:(CGPoint)p {
    // Window bounds may be portrait even when UI is landscape; map UI points into view bounds.
    CGSize bs = self.bounds.size;
    long o = self.uiOrientation;
    BOOL viewIsLandscape = bs.width > bs.height;
    BOOL uiIsLandscape = (o == 3 || o == 4);
    if (viewIsLandscape == uiIsLandscape) return p;
    // Portrait view, landscape UI:
    if (o == 3) return CGPointMake(bs.width - p.y, p.x);
    if (o == 4) return CGPointMake(p.y, bs.height - p.x);
    if (o == 2) return CGPointMake(bs.width - p.x, bs.height - p.y);
    return p;
}

- (UIColor *)colorForFinger:(int)fid {
    static NSArray<UIColor *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[
            [UIColor colorWithRed:0.0 green:0.83 blue:1.0 alpha:1.0],
            [UIColor colorWithRed:1.0 green:0.37 blue:0.23 alpha:1.0],
            [UIColor colorWithRed:0.20 green:0.78 blue:0.35 alpha:1.0],
            [UIColor colorWithRed:0.69 green:0.32 blue:0.87 alpha:1.0],
            [UIColor colorWithRed:1.0 green:0.80 blue:0.0 alpha:1.0]
        ];
    });
    int idx = (fid > 0 ? fid - 1 : 0) % (int)palette.count;
    return palette[idx];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    double now = NowMs();
    for (AICTouchDot *dot in self.dots.allValues) {
        double age = dot.down ? 0.0 : (now - dot.lastUpdate);
        CGFloat alpha = dot.down ? 1.0 : (CGFloat)MAX(0.0, 1.0 - age / 380.0);
        if (alpha <= 0.01) continue;
        UIColor *col = [self colorForFinger:dot.fid];

        if (dot.trail.count >= 2) {
            CGContextSaveGState(ctx);
            CGContextSetLineCap(ctx, kCGLineCapRound);
            CGContextSetLineJoin(ctx, kCGLineJoinRound);
            CGContextSetLineWidth(ctx, 5.0);
            CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.45 * alpha].CGColor);
            CGPoint p0 = [self mapUIPoint:dot.trail[0].CGPointValue];
            CGContextMoveToPoint(ctx, p0.x, p0.y);
            for (NSUInteger i = 1; i < dot.trail.count; i++) {
                CGPoint pi = [self mapUIPoint:dot.trail[i].CGPointValue];
                CGContextAddLineToPoint(ctx, pi.x, pi.y);
            }
            CGContextStrokePath(ctx);
            CGContextRestoreGState(ctx);
        }

        CGPoint pt = [self mapUIPoint:dot.point];
        CGFloat r = dot.down ? 22.0 : (22.0 + 10.0 * (1.0 - alpha));
        CGRect circle = CGRectMake(pt.x - r, pt.y - r, r * 2.0, r * 2.0);
        CGContextSetFillColorWithColor(ctx, [col colorWithAlphaComponent:0.32 * alpha].CGColor);
        CGContextFillEllipseInRect(ctx, circle);
        CGContextSetLineWidth(ctx, 2.8);
        CGContextSetStrokeColorWithColor(ctx, [[UIColor whiteColor] colorWithAlphaComponent:0.9 * alpha].CGColor);
        CGContextStrokeEllipseInRect(ctx, circle);
        CGRect inner = CGRectMake(pt.x - 4.0, pt.y - 4.0, 8.0, 8.0);
        CGContextSetFillColorWithColor(ctx, [col colorWithAlphaComponent:0.95 * alpha].CGColor);
        CGContextFillEllipseInRect(ctx, inner);

        NSString *label = [NSString stringWithFormat:@"%d", dot.fid];
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:13.0],
            NSForegroundColorAttributeName: [[UIColor whiteColor] colorWithAlphaComponent:0.95 * alpha]
        };
        CGSize sz = [label sizeWithAttributes:attrs];
        [label drawAtPoint:CGPointMake(pt.x - sz.width * 0.5, pt.y - r - sz.height - 2.0) withAttributes:attrs];
    }
}
@end

static UIWindow *gTouchWin = nil;
static AICTouchOverlayView *gTouchView = nil;
static dispatch_source_t gTouchFadeTimer = nil;

static void EnsureTouchOverlayWindow(void) {
    if (gTouchWin) return;
    UIWindowScene *targetScene = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive) {
            targetScene = (UIWindowScene *)s;
            break;
        }
    }
    if (!targetScene) {
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]]) { targetScene = (UIWindowScene *)s; break; }
        }
    }
    if (targetScene) {
        gTouchWin = [[UIWindow alloc] initWithWindowScene:targetScene];
    } else {
        gTouchWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    gTouchWin.windowLevel = 1000000.0;
    gTouchWin.backgroundColor = [UIColor clearColor];
    gTouchWin.opaque = NO;
    gTouchWin.userInteractionEnabled = NO;
    gTouchWin.hidden = YES;
    gTouchView = [[AICTouchOverlayView alloc] initWithFrame:gTouchWin.bounds];
    gTouchView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [gTouchWin addSubview:gTouchView];
}

static void ScheduleTouchFadeTimer(void) {
    if (gTouchFadeTimer) return;
    gTouchFadeTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(gTouchFadeTimer, dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), 16 * NSEC_PER_MSEC, 4 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gTouchFadeTimer, ^{
        if (!gTouchView) return;
        double now = NowMs();
        NSMutableArray *expired = [NSMutableArray array];
        for (NSNumber *k in gTouchView.dots) {
            AICTouchDot *d = gTouchView.dots[k];
            if (!d.down && (now - d.lastUpdate) > 400.0) [expired addObject:k];
            else if (d.down && (now - d.lastUpdate) > 5000.0) [expired addObject:k];
        }
        for (NSNumber *k in expired) [gTouchView.dots removeObjectForKey:k];
        [gTouchView setNeedsDisplay];
        if (gTouchView.dots.count == 0) {
            gTouchWin.hidden = YES;
            dispatch_source_cancel(gTouchFadeTimer);
            gTouchFadeTimer = nil;
        }
    });
    dispatch_resume(gTouchFadeTimer);
}

static void HandleTouchOverlayPacket(NSDictionary *pkt) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *op = pkt[@"op"];
        if ([op isEqualToString:@"clear"]) {
            if (gTouchView) { [gTouchView.dots removeAllObjects]; [gTouchView setNeedsDisplay]; }
            if (gTouchWin) gTouchWin.hidden = YES;
            return;
        }
        if (![op isEqualToString:@"frame"]) return;
        EnsureTouchOverlayWindow();
        gTouchView.frame = gTouchWin.bounds;
        gTouchView.uiOrientation = [(id)[UIApplication sharedApplication] activeInterfaceOrientation];
        double now = NowMs();
        NSArray *pts = pkt[@"points"];
        for (NSDictionary *p in pts) {
            int fid = [p[@"id"] intValue];
            if (fid <= 0) fid = 1;
            CGFloat x = [p[@"x"] doubleValue];
            CGFloat y = [p[@"y"] doubleValue];
            BOOL down = [p[@"down"] boolValue];
            NSNumber *key = @(fid);
            AICTouchDot *dot = gTouchView.dots[key];
            if (!dot) {
                dot = [[AICTouchDot alloc] init];
                dot.fid = fid;
                gTouchView.dots[key] = dot;
            } else if (!dot.down && down) {
                [dot.trail removeAllObjects];
            }
            dot.point = CGPointMake(x, y);
            dot.down = down;
            dot.lastUpdate = now;
            [dot.trail addObject:[NSValue valueWithCGPoint:dot.point]];
            if (dot.trail.count > 24) [dot.trail removeObjectAtIndex:0];
        }
        gTouchWin.hidden = NO;
        [gTouchView setNeedsDisplay];
        ScheduleTouchFadeTimer();
    });
}

static void StartTouchOverlayListener(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int sock = socket(AF_INET, SOCK_DGRAM, 0);
        if (sock < 0) return;
        int reuse = 1;
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = htons(kTouchOverlayPort);
        if (bind(sock, (struct sockaddr *)&addr, sizeof(addr)) < 0) { close(sock); return; }
        char buf[4096];
        for (;;) {
            ssize_t n = recvfrom(sock, buf, sizeof(buf) - 1, 0, NULL, NULL);
            if (n <= 0) continue;
            buf[n] = 0;
            NSData *data = [NSData dataWithBytes:buf length:(NSUInteger)n];
            NSDictionary *pkt = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([pkt isKindOfClass:[NSDictionary class]]) HandleTouchOverlayPacket(pkt);
        }
    });
}

%ctor {
    StartTouchOverlayListener();
    int token;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/info", &token, dispatch_get_main_queue(), ^(int t) { WriteInfo(); });
    int shotToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/shot", &shotToken, dispatch_get_main_queue(), ^(int t) { WriteShot(); });
    int rotateToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/rotate", &rotateToken, dispatch_get_main_queue(), ^(int t) { HandleRotateRequest(); });
    if ([[NSFileManager defaultManager] fileExistsAtPath:kRotateSavedPath])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (!gForcedOrientation) Rotate(0); });
    int recToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/record", &recToken, dispatch_get_main_queue(), ^(int t) { StartRecord(); });
    int streamStartToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/stream-start", &streamStartToken, dispatch_get_main_queue(), ^(int t) { StartStream(); });
    int streamStopToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/stream-stop", &streamStopToken, dispatch_get_main_queue(), ^(int t) { StopStream(); });
    int streamStatusToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/stream-status", &streamStatusToken, dispatch_get_main_queue(), ^(int t) { WriteStreamStatus(nil); });
    int respringToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/respring", &respringToken, dispatch_get_main_queue(), ^(int t) { Respring(); });
}
