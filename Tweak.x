// AgenticiDeviceControl by MeLlamoCarl.
// SpringBoard side: answers "info" requests from the aic tool with the interface orientation,
// frontmost app and lock state, written as JSON to a cache file.

#import <UIKit/UIKit.h>
#import <notify.h>

static NSString *const kInfoPath = @"/var/mobile/Library/Caches/com.mellamocarl.agenticidevicecontrol/info.json";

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

static void WriteInfo(void) {
    SpringBoard *sb = (SpringBoard *)[UIApplication sharedApplication];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    if ([sb respondsToSelector:@selector(activeInterfaceOrientation)]) info[@"orientation"] = @([sb activeInterfaceOrientation]);
    SBApplication *app = [sb respondsToSelector:@selector(_accessibilityFrontMostApplication)] ? [sb _accessibilityFrontMostApplication] : nil;
    info[@"frontmostApp"] = app.bundleIdentifier ?: @"com.apple.springboard";
    Class lsm = NSClassFromString(@"SBLockScreenManager");
    if ([lsm respondsToSelector:@selector(sharedInstance)]) info[@"locked"] = @([[lsm sharedInstance] isUILocked]);
    NSData *json = [NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:kInfoPath.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0777} error:nil];
    [json writeToFile:kInfoPath atomically:YES];
}

%ctor {
    int token;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/info", &token, dispatch_get_main_queue(), ^(int t) { WriteInfo(); });
    int shotToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/shot", &shotToken, dispatch_get_main_queue(), ^(int t) { WriteShot(); });
    int respringToken;
    notify_register_dispatch("com.mellamocarl.agenticidevicecontrol/respring", &respringToken, dispatch_get_main_queue(), ^(int t) { Respring(); });
}
