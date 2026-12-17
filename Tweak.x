#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <notify.h>

static CFStringRef const kVSPrefsDomain = CFSTR("com.veilshot.privacy.prefs");
static const char *const kVSPrefsNotifyName = "com.veilshot.privacy.prefs/ReloadPrefs";

static NSString *VSGuardFilePath(void) {
    NSString *caches = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches"];
    return [caches stringByAppendingPathComponent:@"com.veilshot.privacy.guard.plist"];
}

static BOOL VSCrashGuardShouldAbortStartup(void) {
    @try {
        NSString *path = VSGuardFilePath();
        NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        BOOL prevIncomplete = [dict[@"pendingBoot"] boolValue];
        NSTimeInterval prevTs = [dict[@"lastStart"] doubleValue];
        NSInteger failCount = [dict[@"failCount"] integerValue];

        if (prevIncomplete && (now - prevTs) < 45.0) {
            failCount += 1;
        } else if ((now - prevTs) >= 45.0) {
            failCount = 0;
        }

        if (failCount >= 2) {
            dict[@"pendingBoot"] = @NO;
            dict[@"failCount"] = @(0);
            dict[@"trippedAt"] = @(now);
            [dict writeToFile:path atomically:YES];
            return YES;
        }

        dict[@"pendingBoot"] = @YES;
        dict[@"lastStart"] = @(now);
        dict[@"failCount"] = @(failCount);
        [dict writeToFile:path atomically:YES];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @try {
                NSMutableDictionary *ok = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
                ok[@"pendingBoot"] = @NO;
                ok[@"failCount"] = @(0);
                [ok writeToFile:path atomically:YES];
            } @catch (NSException *e) {}
        });
    } @catch (NSException *e) {}
    return NO;
}

@interface VSMaskItem : NSObject
@property (nonatomic, assign) CGRect rect;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) BOOL isAuto;
@property (nonatomic, strong) UIView *view;
@end

@implementation VSMaskItem
@end

@interface VSRegRule : NSObject
@property (nonatomic, strong) NSRegularExpression *regex;
@property (nonatomic, copy) NSString *prefKey;
@property (nonatomic, copy) NSString *maskLabel;
@end

@implementation VSRegRule
@end
#import "VSSmartRedactor.h"

static NSArray<VSRegRule *> *VSBuiltInRules(void) {
    static NSArray<VSRegRule *> *rules = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSArray<NSString *> *> *defs = @[
            @[@"maskPhone",   @"(?<!\\d)1[3-9]\\d[\\s\\-]?\\d{4}[\\s\\-]?\\d{4}(?!\\d)", @"手机号已遮挡"],
            @[@"maskPhone",   @"(?<!\\d)1[3-9]\\d[\\*xX]{3,4}\\d{4}(?!\\d)",             @"手机号已遮挡"],
            @[@"maskPhone",   @"(?<!\\d)0\\d{2,3}[\\-\\s]\\d{7,8}(?!\\d)",               @"电话已遮挡"],
            @[@"maskPhone",   @"\\+\\d{1,3}[\\s\\-]?\\d{6,14}",                          @"号码已遮挡"],
            @[@"maskAmount",  @"(?:[¥￥$€£]|RMB|CNY|USD|HKD|JPY)\\s*[+-]?\\d[\\d,]*(?:\\.\\d{1,2})?", @"金额已遮挡"],
            @[@"maskAmount",  @"[+-]?\\d[\\d,]*(?:\\.\\d{1,2})?\\s*(?:元|块|万元|万|美元|港币|日元)",  @"金额已遮挡"],
            @[@"maskAmount",  @"[+-]\\s*\\d{1,3}(?:,\\d{3})*(?:\\.\\d{1,2})?",           @"金额已遮挡"],
            @[@"maskAmount",  @"\\b\\d{1,3}(?:,\\d{3})+\\.\\d{2}\\b",                    @"金额已遮挡"],
            @[@"maskAmount",  @"(?<![\\d\\.])\\d{1,7}\\.\\d{2}(?![\\d\\.])",              @"金额已遮挡"],
            @[@"maskIdOrder", @"(?<!\\d)[1-9]\\d{16}[\\dXx](?!\\d)",                     @"证件已遮挡"],
            @[@"maskIdOrder", @"(?<!\\d)\\d{4}[\\s\\-]\\d{4}[\\s\\-]\\d{4}[\\s\\-]\\d{3,4}(?!\\d)", @"卡号已遮挡"],
            @[@"maskIdOrder", @"(?<!\\d)\\d{10,22}(?!\\d)",                              @"单号已遮挡"],
            @[@"maskIdOrder", @"(?i)\\b(?:SF|YT|ZT|JD|YD|EMS|TB|WX|DD|NO)[A-Z0-9\\-]{7,24}\\b", @"单号已遮挡"],
            @[@"maskEmailIP", @"[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}",    @"邮箱已遮挡"],
            @[@"maskEmailIP", @"\\b(?:\\d{1,3}\\.){3}\\d{1,3}(?::\\d{1,5})?\\b",         @"IP已遮挡"],
            @[@"maskEmailIP", @"(?i)wxid_[A-Za-z0-9_\\-]{4,24}",                         @"微信号已遮挡"],
            @[@"maskAddress", @"[\\u4e00-\\u9fa5]{2,8}(?:省|自治区|特别行政区|市)[\\s\\u4e00-\\u9fa5A-Za-z0-9\\-·#（）()]{1,48}(?:市|区|县|旗|镇|乡|街道|村|社区|路|街|道|巷|弄|号|栋|幢|单元|室|楼|小区|花园|广场|大厦|园区|店|组|队)[\\s\\u4e00-\\u9fa5A-Za-z0-9\\-·#（）()]{0,28}", @"地址已遮挡"],
            @[@"maskAddress", @"[\\u4e00-\\u9fa5]{2,8}(?:市|区|县|旗)[\\s\\u4e00-\\u9fa5A-Za-z0-9\\-·#（）()]{1,42}(?:镇|乡|街道|村|社区|路|街|道|巷|弄|号|栋|幢|单元|室|楼|小区|花园|广场|大厦|园区|店|组|队)[\\s\\u4e00-\\u9fa5A-Za-z0-9\\-·#（）()]{0,24}", @"地址已遮挡"],
            @[@"maskAddress", @"[\\u4e00-\\u9fa5]{1,14}(?:路|街|道|巷|弄|镇|乡|村|街道|小区|大厦|花园|广场|公寓|工业园)[\\s\\u4e00-\\u9fa5A-Za-z0-9\\-]{0,18}\\d{1,5}\\s*(?:号|栋|幢|单元|室|楼|层|座|弄)?", @"地址已遮挡"]
        ];
        NSMutableArray<VSRegRule *> *arr = [NSMutableArray arrayWithCapacity:defs.count];
        for (NSArray<NSString *> *item in defs) {
            NSError *err = nil;
            NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:item[1] options:0 error:&err];
            if (rx && !err) {
                VSRegRule *r = [VSRegRule new];
                r.prefKey = item[0];
                r.regex = rx;
                r.maskLabel = item[2];
                [arr addObject:r];
            }
        }
        rules = [arr copy];
    });
    return rules;
}

static BOOL VSEnsureVisionFrameworkLoaded(void) {
    static BOOL loaded = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (NSClassFromString(@"VNRecognizeTextRequest")) {
            loaded = YES;
            return;
        }
        void *handle = dlopen("/System/Library/Frameworks/Vision.framework/Vision", RTLD_LAZY | RTLD_LOCAL);
        loaded = (handle != NULL && NSClassFromString(@"VNRecognizeTextRequest") != Nil);
    });
    return loaded;
}

static UIImage *VSRenderScreenShotOriented(UIImage *rawShot) {
    if (!rawShot || !rawShot.CGImage) return nil;
    UIScreen *screen = [UIScreen mainScreen];
    CGSize screenSize = screen.bounds.size;
    if (screenSize.width < 10.0 || screenSize.height < 10.0) return nil;

    id<UICoordinateSpace> fixed = screen.fixedCoordinateSpace;
    id<UICoordinateSpace> current = screen.coordinateSpace;
    CGPoint o = [fixed convertPoint:CGPointZero toCoordinateSpace:current];
    CGPoint x = [fixed convertPoint:CGPointMake(1, 0) toCoordinateSpace:current];
    CGPoint y = [fixed convertPoint:CGPointMake(0, 1) toCoordinateSpace:current];
    CGAffineTransform transform = CGAffineTransformMake(x.x - o.x, x.y - o.y,
                                                        y.x - o.x, y.y - o.y,
                                                        o.x, o.y);

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.scale = screen.scale;
    fmt.opaque = YES;

    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:screenSize format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef cg = ctx.CGContext;
        CGContextSaveGState(cg);
        CGContextConcatCTM(cg, transform);
        [rawShot drawInRect:fixed.bounds];
        CGContextRestoreGState(cg);
    }];
}

static UIImage *VSCaptureCurrentScreenImage(void) {
    @try {
        typedef UIImage * NS_RETURNS_RETAINED (*VSCreateScreenUIImageFn)(void);
        VSCreateScreenUIImageFn fnUI = (VSCreateScreenUIImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
        if (fnUI) {
            UIImage *imgObj = fnUI();
            if ([imgObj isKindOfClass:[UIImage class]] && imgObj.CGImage) {
                UIImage *norm = VSRenderScreenShotOriented(imgObj);
                if (norm) return norm;
            }
        }

        typedef CGImageRef (*VSCreateScreenCGImageFn)(void);
        VSCreateScreenCGImageFn fnCG = (VSCreateScreenCGImageFn)dlsym(RTLD_DEFAULT, "UICreateScreenImage");
        if (fnCG) {
            CGImageRef cg = fnCG();
            if (cg) {
                UIImage *raw = [UIImage imageWithCGImage:cg scale:1.0 orientation:UIImageOrientationUp];
                CGImageRelease(cg);
                UIImage *norm = VSRenderScreenShotOriented(raw);
                if (norm) return norm;
            }
        }
    } @catch (NSException *e) {}
    return nil;
}

@interface VSOverlayWindow : UIWindow
@property (nonatomic, weak) UIView *passThroughContainer;
@end

@implementation VSOverlayWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || hit == self || hit == self.rootViewController.view || hit == self.passThroughContainer) {
        return nil;
    }
    return hit;
}

+ (BOOL)_isSecure {
    return YES;
}

- (BOOL)_isSecure {
    return YES;
}

- (BOOL)_shouldCreateContextAsSecure {
    return YES;
}

- (BOOL)_canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)_canAffectStatusBarAppearance {
    return NO;
}

@end

@interface VSOverlayViewController : UIViewController
@end

@implementation VSOverlayViewController

- (void)loadView {
    UIView *v = [[UIView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    v.backgroundColor = [UIColor clearColor];
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view = v;
}

- (BOOL)prefersStatusBarHidden {
    return NO;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

@end

@interface VSOverlayManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL isRefreshingVisibility;
@property (nonatomic, assign) BOOL isDeviceLocked;
@property (nonatomic, assign) BOOL hiddenForScreenshot;
@property (nonatomic, assign) BOOL isBusyScanning;
@property (nonatomic, assign) BOOL tweakEnabled;
@property (nonatomic, assign) BOOL showFloatingBall;
@property (nonatomic, assign) BOOL showMaskLabels;
@property (nonatomic, assign) BOOL maskPhone;
@property (nonatomic, assign) BOOL maskAmount;
@property (nonatomic, assign) BOOL maskIdOrder;
@property (nonatomic, assign) BOOL maskEmailIP;
@property (nonatomic, assign) BOOL maskAddress;
@property (nonatomic, assign) BOOL maskAvatars;
@property (nonatomic, assign) BOOL maskChatNicknames;
@property (nonatomic, assign) BOOL maskChatTitle;
@property (nonatomic, copy) NSString *customKeywords;
@property (nonatomic, strong) VSOverlayWindow *window;
@property (nonatomic, strong) VSOverlayViewController *rootVC;
@property (nonatomic, strong) UIView *maskContainer;
@property (nonatomic, strong) UIButton *floatingBall;
@property (nonatomic, strong) UIButton *edgeHandle;
@property (nonatomic, strong) UIView *panelBackdrop;
@property (nonatomic, strong) UITapGestureRecognizer *backdropTap;
@property (nonatomic, strong) UIView *drawOverlay;
@property (nonatomic, strong) UIView *drawBanner;
@property (nonatomic, strong) UIView *drawPreviewBox;
@property (nonatomic, strong) UIPanGestureRecognizer *drawPan;
@property (nonatomic, strong) UITapGestureRecognizer *drawTap;
@property (nonatomic, assign) CGPoint drawStartPoint;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, strong) NSMutableArray<VSMaskItem *> *masks;
@property (nonatomic, assign) CGPoint savedBallCenter;
@property (nonatomic, assign) int prefsNotifyToken;
@property (nonatomic, assign) int lockNotifyToken;
@end

@implementation VSOverlayManager

+ (instancetype)sharedManager {
    static VSOverlayManager *mgr = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        mgr = [[VSOverlayManager alloc] init];
    });
    return mgr;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _masks = [NSMutableArray array];
        _savedBallCenter = CGPointZero;
        _isDeviceLocked = YES;
        _tweakEnabled = YES;
        _showFloatingBall = YES;
        _showMaskLabels = YES;
        _maskPhone = YES;
        _maskAmount = YES;
        _maskIdOrder = YES;
        _maskEmailIP = YES;
        _maskAddress = YES;
        _maskAvatars = YES;
        _maskChatNicknames = YES;
        _maskChatTitle = YES;
        _customKeywords = @"";
        _prefsNotifyToken = -1;
        _lockNotifyToken = -1;
    }
    return self;
}

- (BOOL)querySystemLockState {
    @try {
        Class cls = NSClassFromString(@"SBLockScreenManager");
        if (cls && [cls respondsToSelector:@selector(sharedInstance)]) {
            id manager = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
            if (manager && [manager respondsToSelector:@selector(isUILocked)]) {
                return ((BOOL (*)(id, SEL))objc_msgSend)(manager, @selector(isUILocked));
            }
        }
    } @catch (NSException *e) {}

    if (self.lockNotifyToken >= 0) {
        uint64_t state = 1;
        if (notify_get_state(self.lockNotifyToken, &state) == NOTIFY_STATUS_OK) {
            return (state != 0);
        }
    }
    return YES;
}

- (void)start {
    if (self.started) return;
    if (![[NSBundle mainBundle].bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
    if (VSCrashGuardShouldAbortStartup()) return;
    self.started = YES;

    [self reloadPrefs];

    __weak typeof(self) weakSelf = self;
    notify_register_dispatch(kVSPrefsNotifyName, &_prefsNotifyToken, dispatch_get_main_queue(), ^(int token) {
        [weakSelf reloadPrefs];
        [weakSelf refreshVisibilityAndAppearance];
    });

    notify_register_dispatch("com.apple.springboard.lockstate", &_lockNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t state = 0;
        notify_get_state(token, &state);
        weakSelf.isDeviceLocked = (state != 0) || [weakSelf querySystemLockState];
        [weakSelf refreshVisibilityAndAppearance];
    });

    self.isDeviceLocked = [self querySystemLockState];
    [self refreshVisibilityAndAppearance];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == self.backdropTap) {
        return (touch.view == self.panelBackdrop);
    }
    if (gestureRecognizer == self.drawPan || gestureRecognizer == self.drawTap) {
        if (self.drawBanner && [touch.view isDescendantOfView:self.drawBanner]) {
            return NO;
        }
        if ([touch.view isKindOfClass:[UIControl class]]) {
            return NO;
        }
    }
    return YES;
}

- (BOOL)boolFromDict:(NSDictionary *)d key:(NSString *)key fallback:(BOOL)fallback {
    id v = d[key];
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    return fallback;
}

- (void)reloadPrefs {
    CFPreferencesAppSynchronize(kVSPrefsDomain);
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    CFArrayRef keys = CFPreferencesCopyKeyList(kVSPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (keys) {
        CFDictionaryRef vals = CFPreferencesCopyMultiple(keys, kVSPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (vals) {
            [d addEntriesFromDictionary:(__bridge NSDictionary *)vals];
            CFRelease(vals);
        }
        CFRelease(keys);
    }

    self.tweakEnabled     = [self boolFromDict:d key:@"enabled"          fallback:YES];
    self.showFloatingBall = [self boolFromDict:d key:@"showFloatingBall" fallback:YES];
    self.showMaskLabels   = [self boolFromDict:d key:@"showMaskLabels"   fallback:YES];
    self.maskPhone        = [self boolFromDict:d key:@"maskPhone"        fallback:YES];
    self.maskAmount       = [self boolFromDict:d key:@"maskAmount"       fallback:YES];
    self.maskIdOrder      = [self boolFromDict:d key:@"maskIdOrder"      fallback:YES];
    self.maskEmailIP      = [self boolFromDict:d key:@"maskEmailIP"      fallback:YES];
    self.maskAddress      = [self boolFromDict:d key:@"maskAddress"      fallback:YES];
    self.maskAvatars      = [self boolFromDict:d key:@"maskAvatars"      fallback:YES];
    self.maskChatNicknames = [self boolFromDict:d key:@"maskChatNicknames" fallback:YES];
    self.maskChatTitle    = [self boolFromDict:d key:@"maskChatTitle"    fallback:YES];

    id kw = d[@"customKeywords"];
    self.customKeywords = [kw isKindOfClass:[NSString class]] ? (NSString *)kw : @"";

    for (VSMaskItem *item in self.masks) {
        for (UIView *sub in item.view.subviews) {
            if ([sub isKindOfClass:[UILabel class]]) {
                sub.hidden = !self.showMaskLabels;
            }
        }
    }
}

- (UIWindowScene *)mainWindowScene {
    @try {
        id sbApp = [UIApplication sharedApplication];
        SEL wsmSel = NSSelectorFromString(@"windowSceneManager");
        if ([sbApp respondsToSelector:wsmSel]) {
            id wsm = ((id (*)(id, SEL))objc_msgSend)(sbApp, wsmSel);
            SEL embSel = NSSelectorFromString(@"embeddedDisplayWindowScene");
            if (wsm && [wsm respondsToSelector:embSel]) {
                id emb = ((id (*)(id, SEL))objc_msgSend)(wsm, embSel);
                if ([emb isKindOfClass:[UIWindowScene class]]) {
                    return (UIWindowScene *)emb;
                }
            }
        }
    } @catch (NSException *e) {}

    UIWindowScene *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        NSString *clsName = NSStringFromClass([ws class]);
        if ([clsName containsString:@"SystemAperture"] || [clsName containsString:@"Banner"]) {
            continue;
        }
        if (ws.screen == [UIScreen mainScreen]) return ws;
        if (!fallback) fallback = ws;
    }
    return fallback;
}

- (void)ensureWindowSetup {
    if (self.window) return;

    UIWindowScene *scene = [self mainWindowScene];
    CGRect bounds = [UIScreen mainScreen].bounds;

    VSOverlayWindow *win = scene
        ? [[VSOverlayWindow alloc] initWithWindowScene:scene]
        : [[VSOverlayWindow alloc] initWithFrame:bounds];
    win.frame = bounds;
    win.windowLevel = 10000.0;
    win.backgroundColor = [UIColor clearColor];
    win.opaque = NO;
    win.hidden = YES;

    VSOverlayViewController *vc = [[VSOverlayViewController alloc] init];
    win.rootViewController = vc;

    UIView *container = [[UIView alloc] initWithFrame:bounds];
    container.backgroundColor = [UIColor clearColor];
    container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    container.userInteractionEnabled = NO;
    [vc.view addSubview:container];
    win.passThroughContainer = container;

    UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
    ball.frame = CGRectMake(bounds.size.width - 54.0, bounds.size.height * 0.42, 44.0, 44.0);
    ball.layer.cornerRadius = 22.0;
    ball.backgroundColor = [UIColor colorWithRed:0.10 green:0.13 blue:0.18 alpha:0.86];
    ball.layer.borderWidth = 1.5;
    ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.30].CGColor;
    ball.layer.shadowColor = [UIColor blackColor].CGColor;
    ball.layer.shadowOpacity = 0.35;
    ball.layer.shadowRadius = 6.0;
    ball.layer.shadowOffset = CGSizeMake(0, 2);
    ball.titleLabel.font = [UIFont systemFontOfSize:20.0];
    [ball setTitle:@"🛡️" forState:UIControlStateNormal];
    [ball addTarget:self action:@selector(handleTriggerTap) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *ballPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleBallPan:)];
    [ball addGestureRecognizer:ballPan];
    [vc.view addSubview:ball];

    UIButton *handle = [UIButton buttonWithType:UIButtonTypeCustom];
    handle.frame = CGRectMake(bounds.size.width - 14.0, bounds.size.height * 0.36, 14.0, 96.0);
    handle.backgroundColor = [UIColor clearColor];
    handle.opaque = NO;
    [handle addTarget:self action:@selector(handleTriggerTap) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *handlePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleEdgePan:)];
    [handle addGestureRecognizer:handlePan];
    [vc.view addSubview:handle];

    self.window = win;
    self.rootVC = vc;
    self.maskContainer = container;
    self.floatingBall = ball;
    self.edgeHandle = handle;
    self.savedBallCenter = ball.center;
}

- (void)cleanupDrawModeViews {
    [self.drawOverlay removeFromSuperview];
    self.drawOverlay = nil;
    self.drawBanner = nil;
    self.drawPreviewBox = nil;
    self.drawPan = nil;
    self.drawTap = nil;
}

- (void)refreshVisibilityAndAppearance {
    if (self.isRefreshingVisibility) return;
    self.isRefreshingVisibility = YES;

    @try {
        if (!self.tweakEnabled || self.isDeviceLocked) {
            [self dismissControlPanel];
            [self cleanupDrawModeViews];
            if (self.window) {
                self.window.hidden = YES;
            }
            return;
        }

        [self ensureWindowSetup];
        if (!self.window) return;

        self.window.hidden = NO;

        BOOL showEntry = (!self.hiddenForScreenshot && !self.drawOverlay);
        self.floatingBall.hidden = !(showEntry && self.showFloatingBall);
        self.edgeHandle.hidden   = !(showEntry && !self.showFloatingBall);

        [self updateEntryStyle];
    } @finally {
        self.isRefreshingVisibility = NO;
    }
}

- (void)updateEntryStyle {
    BOOL hasMasks = (self.masks.count > 0);
    if (hasMasks) {
        [self.floatingBall setTitle:@"🔒" forState:UIControlStateNormal];
        self.floatingBall.backgroundColor = [UIColor colorWithRed:0.12 green:0.52 blue:0.92 alpha:0.92];
    } else {
        [self.floatingBall setTitle:@"🛡️" forState:UIControlStateNormal];
        self.floatingBall.backgroundColor = [UIColor colorWithRed:0.10 green:0.13 blue:0.18 alpha:0.86];
    }
    self.edgeHandle.backgroundColor = [UIColor clearColor];
}

- (void)triggerHaptic {
    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen impactOccurred];
    }
}

- (void)showToast:(NSString *)message duration:(NSTimeInterval)duration {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.rootVC.view) return;
        [self.toastLabel removeFromSuperview];

        CGRect bounds = self.rootVC.view.bounds;
        CGFloat maxW = bounds.size.width - 44.0;
        UILabel *lbl = [[UILabel alloc] init];
        lbl.text = [NSString stringWithFormat:@"  %@  ", message];
        lbl.textColor = [UIColor whiteColor];
        lbl.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.92];
        lbl.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.numberOfLines = 2;
        lbl.layer.cornerRadius = 16.0;
        lbl.layer.masksToBounds = YES;
        lbl.userInteractionEnabled = NO;

        CGSize fit = [lbl sizeThatFits:CGSizeMake(maxW - 24.0, 60.0)];
        CGFloat w = MIN(maxW, MAX(140.0, fit.width + 28.0));
        CGFloat h = MAX(34.0, fit.height + 14.0);
        CGFloat topY = MAX(self.window.safeAreaInsets.top + 10.0, 58.0);
        lbl.frame = CGRectMake((bounds.size.width - w) * 0.5, topY, w, h);

        [self.rootVC.view addSubview:lbl];
        self.toastLabel = lbl;

        if (duration > 0) {
            __weak UILabel *weakLbl = lbl;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (weakLbl && weakLbl == self.toastLabel) {
                    [UIView animateWithDuration:0.22 animations:^{
                        weakLbl.alpha = 0.0;
                    } completion:^(BOOL finished) {
                        [weakLbl removeFromSuperview];
                    }];
                }
            });
        }
    });
}

- (void)handleBallPan:(UIPanGestureRecognizer *)pan {
    UIView *parent = self.rootVC.view;
    if (!parent) return;
    CGPoint delta = [pan translationInView:parent];
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint c = self.floatingBall.center;
        c.x = MAX(26.0, MIN(parent.bounds.size.width - 26.0, c.x + delta.x));
        c.y = MAX(68.0, MIN(parent.bounds.size.height - 84.0, c.y + delta.y));
        self.floatingBall.center = c;
        [pan setTranslation:CGPointZero inView:parent];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat targetX = (self.floatingBall.center.x < parent.bounds.size.width * 0.5) ? 26.0 : (parent.bounds.size.width - 26.0);
        CGPoint snapped = CGPointMake(targetX, self.floatingBall.center.y);
        self.savedBallCenter = snapped;
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.floatingBall.center = snapped;
        } completion:nil];
    }
}

- (void)handleEdgePan:(UIPanGestureRecognizer *)pan {
    UIView *parent = self.rootVC.view;
    if (!parent) return;
    CGPoint delta = [pan translationInView:parent];
    if (pan.state == UIGestureRecognizerStateChanged) {
        if (delta.x < -16.0) {
            pan.enabled = NO;
            pan.enabled = YES;
            [self handleTriggerTap];
            return;
        }
        CGPoint c = self.edgeHandle.center;
        c.y = MAX(90.0, MIN(parent.bounds.size.height - 100.0, c.y + delta.y));
        self.edgeHandle.center = c;
        [pan setTranslation:CGPointZero inView:parent];
    }
}

- (void)handleTriggerTap {
    [self triggerHaptic];
    if (self.panelBackdrop) {
        [self dismissControlPanel];
    } else {
        [self showControlPanel];
    }
}

- (UIButton *)makePanelButton:(NSString *)title bgColor:(UIColor *)bg action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    btn.titleLabel.adjustsFontSizeToFitWidth = YES;
    btn.titleLabel.minimumScaleFactor = 0.80;
    btn.backgroundColor = bg;
    btn.layer.cornerRadius = 12.0;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [btn.heightAnchor constraintEqualToConstant:44.0].active = YES;
    return btn;
}

- (void)showControlPanel {
    [self dismissControlPanel];
    [self cleanupDrawModeViews];
    [self reloadPrefs];

    UIView *parent = self.rootVC.view;
    if (!parent) return;

    UIView *backdrop = [[UIView alloc] initWithFrame:parent.bounds];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.42];
    UITapGestureRecognizer *bgTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissControlPanel)];
    bgTap.delegate = self;
    [backdrop addGestureRecognizer:bgTap];
    self.backdropTap = bgTap;

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:0.97];
    card.layer.cornerRadius = 20.0;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.35;
    card.layer.shadowRadius = 18.0;
    card.layer.shadowOffset = CGSizeMake(0, 8);
    [backdrop addSubview:card];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10.0;
    [card addSubview:stack];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"🛡️ VeilShot v3.0.3 · 零注入防反推";
    title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
    title.textColor = [UIColor whiteColor];

    UILabel *subtitle = [[UILabel alloc] init];
    if (self.masks.count > 0) {
        subtitle.text = [NSString stringWithFormat:@"当前已遮挡 %lu 处 · 截屏与录屏均实时生效", (unsigned long)self.masks.count];
        subtitle.textColor = [UIColor colorWithRed:0.42 green:0.88 blue:0.62 alpha:1.0];
    } else {
        subtitle.text = @"系统桌面级运行 · 屏蔽越狱与任意 App 均可使用";
        subtitle.textColor = [UIColor colorWithWhite:0.74 alpha:1.0];
    }
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.font = [UIFont systemFontOfSize:12.5];
    subtitle.numberOfLines = 2;

    [stack addArrangedSubview:title];
    [stack addArrangedSubview:subtitle];

    UIButton *ocrBtn = [self makePanelButton:@"🔍 一键 OCR 智能脱敏（自动识字+头像）"
                                     bgColor:[UIColor colorWithRed:0.14 green:0.54 blue:0.95 alpha:1.0]
                                      action:@selector(actionAutoOCR)];
    [stack addArrangedSubview:ocrBtn];

    UIStackView *row1 = [[UIStackView alloc] init];
    row1.axis = UILayoutConstraintAxisHorizontal;
    row1.distribution = UIStackViewDistributionFillEqually;
    row1.spacing = 10.0;

    UIButton *drawBtn = [self makePanelButton:@"✏️ 框选 / 点选遮挡"
                                      bgColor:[UIColor colorWithRed:0.22 green:0.30 blue:0.42 alpha:1.0]
                                       action:@selector(actionEnterDrawMode)];
    UIButton *exportBtn = [self makePanelButton:@"📸 存无痕脱敏图"
                                        bgColor:[UIColor colorWithRed:0.13 green:0.62 blue:0.42 alpha:1.0]
                                         action:@selector(actionExportCleanScreenshot)];
    [row1 addArrangedSubview:drawBtn];
    [row1 addArrangedSubview:exportBtn];
    [stack addArrangedSubview:row1];

    UIStackView *row2 = [[UIStackView alloc] init];
    row2.axis = UILayoutConstraintAxisHorizontal;
    row2.distribution = UIStackViewDistributionFillEqually;
    row2.spacing = 10.0;

    UIButton *hide5sBtn = [self makePanelButton:@"⏱️ 隐身球 5 秒"
                                        bgColor:[UIColor colorWithRed:0.26 green:0.32 blue:0.40 alpha:1.0]
                                         action:@selector(actionHideEntryFor5s)];
    UIButton *clearBtn = [self makePanelButton:@"🧹 清空全部遮挡"
                                       bgColor:(self.masks.count > 0
                                                ? [UIColor colorWithRed:0.84 green:0.26 blue:0.24 alpha:1.0]
                                                : [UIColor colorWithWhite:0.25 alpha:1.0])
                                        action:@selector(actionClearAllMasks)];
    [row2 addArrangedSubview:hide5sBtn];
    [row2 addArrangedSubview:clearBtn];
    [stack addArrangedSubview:row2];

    UIButton *closeBtn = [self makePanelButton:@"收起面板"
                                       bgColor:[UIColor colorWithWhite:0.22 alpha:1.0]
                                        action:@selector(dismissControlPanel)];
    [stack addArrangedSubview:closeBtn];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:backdrop.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:backdrop.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:MIN(parent.bounds.size.width - 36.0, 344.0)],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:20.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-18.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0]
    ]];

    [parent addSubview:backdrop];
    self.panelBackdrop = backdrop;

    card.transform = CGAffineTransformMakeScale(0.92, 0.92);
    card.alpha = 0.0;
    [UIView animateWithDuration:0.18 animations:^{
        card.transform = CGAffineTransformIdentity;
        card.alpha = 1.0;
    }];
}

- (void)dismissControlPanel {
    [self.panelBackdrop removeFromSuperview];
    self.panelBackdrop = nil;
    self.backdropTap = nil;
}

- (UIView *)buildOpaqueMaskViewForRect:(CGRect)rect label:(NSString *)labelText {
    UIView *box = [[UIView alloc] initWithFrame:rect];
    box.backgroundColor = [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0];
    box.layer.cornerRadius = MIN(6.0, MIN(rect.size.width, rect.size.height) * 0.25);
    box.layer.borderWidth = 1.0;
    box.layer.borderColor = [UIColor colorWithRed:0.26 green:0.32 blue:0.42 alpha:1.0].CGColor;
    box.clipsToBounds = YES;

    if (labelText.length > 0 && rect.size.width >= 32.0 && rect.size.height >= 16.0) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectInset(box.bounds, 4.0, 1.0)];
        lbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        NSString *displayLabel = labelText;
        if (rect.size.width < 64.0) {
            if ([labelText isEqualToString:@"头像已遮挡"]) displayLabel = @"头像";
            else if ([labelText isEqualToString:@"昵称已遮挡"]) displayLabel = @"昵称";
            else if ([labelText isEqualToString:@"标题已遮挡"]) displayLabel = @"标题";
        }
        lbl.text = displayLabel;
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
        CGFloat fontSize = MIN(13.0, MAX(9.0, rect.size.height * 0.52));
        lbl.font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightMedium];
        lbl.adjustsFontSizeToFitWidth = YES;
        lbl.minimumScaleFactor = 0.65;
        lbl.hidden = !self.showMaskLabels;
        [box addSubview:lbl];
    }
    return box;
}

- (void)addMaskWithRect:(CGRect)rect label:(NSString *)labelText isAuto:(BOOL)isAuto {
    CGRect bounds = self.rootVC.view.bounds;
    CGRect clamped = CGRectIntersection(rect, bounds);
    if (CGRectIsNull(clamped) || clamped.size.width < 10.0 || clamped.size.height < 10.0) return;

    if (isAuto) {
        NSMutableArray<VSMaskItem *> *toReplace = [NSMutableArray array];
        for (VSMaskItem *existing in self.masks) {
            CGRect inter = CGRectIntersection(existing.rect, clamped);
            if (!CGRectIsNull(inter)) {
                CGFloat interArea = inter.size.width * inter.size.height;
                CGFloat newArea = clamped.size.width * clamped.size.height;
                CGFloat oldArea = existing.rect.size.width * existing.rect.size.height;
                if (newArea > 0 && (interArea / newArea) > 0.70) {
                    return;
                }
                if (existing.isAuto && oldArea > 0 && newArea > oldArea && (interArea / oldArea) > 0.70) {
                    [toReplace addObject:existing];
                }
            }
        }
        for (VSMaskItem *oldItem in toReplace) {
            [oldItem.view removeFromSuperview];
            [self.masks removeObject:oldItem];
        }
    }

    UIView *box = [self buildOpaqueMaskViewForRect:clamped label:labelText];
    [self.maskContainer addSubview:box];

    VSMaskItem *item = [VSMaskItem new];
    item.rect = clamped;
    item.label = labelText ?: @"已遮挡";
    item.isAuto = isAuto;
    item.view = box;
    [self.masks addObject:item];
    [self updateEntryStyle];
}

- (void)clearAutoMasksOnly {
    NSMutableArray<VSMaskItem *> *keep = [NSMutableArray array];
    for (VSMaskItem *item in self.masks) {
        if (item.isAuto) {
            [item.view removeFromSuperview];
        } else {
            [keep addObject:item];
        }
    }
    self.masks = keep;
    [self updateEntryStyle];
}

- (void)actionClearAllMasks {
    [self dismissControlPanel];
    [self cleanupDrawModeViews];
    for (VSMaskItem *item in self.masks) {
        [item.view removeFromSuperview];
    }
    [self.masks removeAllObjects];
    [self refreshVisibilityAndAppearance];
    [self triggerHaptic];
    [self showToast:@"已清空全部遮挡" duration:1.5];
}

- (void)actionHideEntryFor5s {
    [self dismissControlPanel];
    self.hiddenForScreenshot = YES;
    [self refreshVisibilityAndAppearance];
    [self triggerHaptic];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.hiddenForScreenshot = NO;
        [self refreshVisibilityAndAppearance];
    });
}

- (NSArray<VSRegRule *> *)activeTextRules {
    NSMutableArray<VSRegRule *> *out = [NSMutableArray array];
    for (VSRegRule *r in VSBuiltInRules()) {
        BOOL on = YES;
        if ([r.prefKey isEqualToString:@"maskPhone"])        on = self.maskPhone;
        else if ([r.prefKey isEqualToString:@"maskAmount"])  on = self.maskAmount;
        else if ([r.prefKey isEqualToString:@"maskIdOrder"]) on = self.maskIdOrder;
        else if ([r.prefKey isEqualToString:@"maskEmailIP"]) on = self.maskEmailIP;
        else if ([r.prefKey isEqualToString:@"maskAddress"]) on = self.maskAddress;
        if (on) [out addObject:r];
    }

    if (self.customKeywords.length > 0) {
        NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@",，;；、\n"];
        NSArray<NSString *> *parts = [self.customKeywords componentsSeparatedByCharactersInSet:seps];
        for (NSString *raw in parts) {
            NSString *kw = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (kw.length == 0) continue;
            NSString *escaped = [NSRegularExpression escapedPatternForString:kw];
            NSError *err = nil;
            NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:escaped
                                                                                options:NSRegularExpressionCaseInsensitive
                                                                                  error:&err];
            if (rx && !err) {
                VSRegRule *cr = [VSRegRule new];
                cr.prefKey = @"custom";
                cr.regex = rx;
                cr.maskLabel = @"关键词已遮挡";
                [out addObject:cr];
            }
        }
    }
    return out;
}

- (void)actionAutoOCR {
    [self dismissControlPanel];
    [self cleanupDrawModeViews];
    if (self.isBusyScanning) return;
    self.isBusyScanning = YES;

    [self reloadPrefs];
    NSArray<VSRegRule *> *rules = [self activeTextRules];
    BOOL wantFaces = self.maskAvatars;
    BOOL wantPhone = self.maskPhone;
    BOOL wantAddress = self.maskAddress;
    BOOL wantChatNicknames = self.maskChatNicknames;
    BOOL wantChatTitle = self.maskChatTitle;
    BOOL needTextOCR = (rules.count > 0 || wantChatNicknames || wantChatTitle);
    BOOL needAvatarDetect = (wantFaces || wantChatNicknames || wantChatTitle);

    if (!needTextOCR && !wantFaces) {
        self.isBusyScanning = NO;
        [self showToast:@"请先在「设置 → VeilShot」开启至少一项脱敏规则" duration:2.4];
        return;
    }

    if (self.window) self.window.hidden = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIImage *shot = VSCaptureCurrentScreenImage();
        [self refreshVisibilityAndAppearance];

        if (!shot || !shot.CGImage) {
            self.isBusyScanning = NO;
            [self showToast:@"当前画面暂不支持自动截帧，请用「框选遮挡」手动遮挡" duration:2.6];
            return;
        }

        [self showToast:@"🔍 正在离线识别屏幕敏感内容..." duration:0];
        CGImageRef cgImg = CGImageRetain(shot.CGImage);
        CGSize screenSize = self.rootVC.view.bounds.size;

        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
            NSArray<NSDictionary *> *chatAvatars = @[];
            if (needAvatarDetect) {
                @try {
                    chatAvatars = VSDetectChatAvatarsInImage(cgImg, screenSize) ?: @[];
                    if (wantFaces && chatAvatars.count > 0) {
                        [found addObjectsFromArray:chatAvatars];
                    }
                } @catch (NSException *e) {}
            }
            BOOL visionReady = VSEnsureVisionFrameworkLoaded();

            if (visionReady) {
                @try {
                    Class textReqCls = NSClassFromString(@"VNRecognizeTextRequest");
                    Class faceReqCls = NSClassFromString(@"VNDetectFaceRectanglesRequest");
                    Class handlerCls = NSClassFromString(@"VNImageRequestHandler");

                    NSMutableArray *requests = [NSMutableArray array];
                    id textReq = nil;
                    if (needTextOCR && textReqCls) {
                        textReq = [[textReqCls alloc] init];
                        ((void (*)(id, SEL, NSInteger))objc_msgSend)(textReq, NSSelectorFromString(@"setRecognitionLevel:"), 0);
                        ((void (*)(id, SEL, id))objc_msgSend)(textReq, NSSelectorFromString(@"setRecognitionLanguages:"), @[@"zh-Hans", @"zh-Hant", @"en-US"]);
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(textReq, NSSelectorFromString(@"setUsesLanguageCorrection:"), YES);
                        [requests addObject:textReq];
                    }

                    id faceReq = nil;
                    if (wantFaces && faceReqCls) {
                        faceReq = [[faceReqCls alloc] init];
                        [requests addObject:faceReq];
                    }

                    if (handlerCls && requests.count > 0) {
                        id handler = ((id (*)(id, SEL, CGImageRef, NSDictionary *))objc_msgSend)(
                            [handlerCls alloc],
                            NSSelectorFromString(@"initWithCGImage:options:"),
                            cgImg,
                            @{}
                        );
                        NSError *vnErr = nil;
                        ((BOOL (*)(id, SEL, NSArray *, NSError **))objc_msgSend)(
                            handler,
                            NSSelectorFromString(@"performRequests:error:"),
                            requests,
                            &vnErr
                        );

                        SEL resultsSel = NSSelectorFromString(@"results");
                        SEL bboxSel = NSSelectorFromString(@"boundingBox");

                        NSArray *textResults = textReq ? ((id (*)(id, SEL))objc_msgSend)(textReq, resultsSel) : nil;
                        NSArray<NSDictionary *> *textMasks = VSAnalyzeOCRTextResults(textResults, rules, screenSize, wantPhone, wantAddress, chatAvatars, wantChatNicknames, wantChatTitle);
                        [found addObjectsFromArray:textMasks];

                        NSArray *faceResults = faceReq ? ((id (*)(id, SEL))objc_msgSend)(faceReq, resultsSel) : nil;
                        for (id face in faceResults) {
                            CGRect norm = ((CGRect (*)(id, SEL))objc_msgSend)(face, bboxSel);
                            CGRect rect = CGRectMake(
                                norm.origin.x * screenSize.width,
                                (1.0 - norm.origin.y - norm.size.height) * screenSize.height,
                                norm.size.width * screenSize.width,
                                norm.size.height * screenSize.height
                            );
                            rect = CGRectInset(rect, -rect.size.width * 0.28, -rect.size.height * 0.32);
                            [found addObject:@{
                                @"rect": [NSValue valueWithCGRect:rect],
                                @"label": @"头像已遮挡"
                            }];
                        }
                    }
                } @catch (NSException *e) {}
            }

            CGImageRelease(cgImg);

            dispatch_async(dispatch_get_main_queue(), ^{
                self.isBusyScanning = NO;
                [self clearAutoMasksOnly];

                if (!visionReady) {
                    [self showToast:@"当前系统环境无法加载 Vision 引擎，请使用「框选遮挡」" duration:2.6];
                    return;
                }

                NSUInteger beforeCount = self.masks.count;
                for (NSDictionary *entry in found) {
                    CGRect r = [entry[@"rect"] CGRectValue];
                    NSString *lbl = entry[@"label"];
                    [self addMaskWithRect:r label:lbl isAuto:YES];
                }
                NSUInteger added = self.masks.count - beforeCount;
                [self triggerHaptic];

                if (added > 0) {
                    [self showToast:[NSString stringWithFormat:@"✅ 已自动遮挡 %lu 处敏感内容", (unsigned long)added] duration:2.4];
                } else {
                    [self showToast:@"未识别到匹配规则的内容，可用「框选遮挡」手动遮挡" duration:2.5];
                }
            });
        });
    });
}

- (void)actionEnterDrawMode {
    [self dismissControlPanel];
    [self cleanupDrawModeViews];

    UIView *parent = self.rootVC.view;
    if (!parent) return;

    UIView *overlay = [[UIView alloc] initWithFrame:parent.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor colorWithRed:0.12 green:0.50 blue:0.95 alpha:0.08];
    overlay.layer.borderWidth = 2.0;
    overlay.layer.borderColor = [UIColor colorWithRed:0.20 green:0.65 blue:1.0 alpha:0.85].CGColor;

    UIView *preview = [[UIView alloc] initWithFrame:CGRectZero];
    preview.backgroundColor = [UIColor colorWithRed:0.14 green:0.55 blue:0.98 alpha:0.35];
    preview.layer.borderWidth = 2.0;
    preview.layer.borderColor = [UIColor whiteColor].CGColor;
    preview.layer.cornerRadius = 6.0;
    preview.hidden = YES;
    [overlay addSubview:preview];
    self.drawPreviewBox = preview;

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrawPan:)];
    pan.delegate = self;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrawTap:)];
    tap.delegate = self;
    [tap requireGestureRecognizerToFail:pan];
    [overlay addGestureRecognizer:pan];
    [overlay addGestureRecognizer:tap];
    self.drawPan = pan;
    self.drawTap = tap;

    CGFloat topY = MAX(self.window.safeAreaInsets.top + 8.0, 56.0);
    UIView *banner = [[UIView alloc] initWithFrame:CGRectMake(14.0, topY, parent.bounds.size.width - 28.0, 42.0)];
    banner.backgroundColor = [UIColor colorWithRed:0.09 green:0.12 blue:0.17 alpha:0.95];
    banner.layer.cornerRadius = 21.0;
    banner.layer.borderWidth = 1.0;
    banner.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;

    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(14.0, 0, banner.bounds.size.width - 134.0, 42.0)];
    tip.text = @"✏️ 拖动框选 · 点色块删除";
    tip.textColor = [UIColor whiteColor];
    tip.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    tip.adjustsFontSizeToFitWidth = YES;

    UIButton *undoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    undoBtn.frame = CGRectMake(banner.bounds.size.width - 118.0, 7.0, 50.0, 28.0);
    [undoBtn setTitle:@"撤销" forState:UIControlStateNormal];
    [undoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    undoBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    undoBtn.backgroundColor = [UIColor colorWithWhite:0.28 alpha:1.0];
    undoBtn.layer.cornerRadius = 14.0;
    [undoBtn addTarget:self action:@selector(actionUndoLastMask) forControlEvents:UIControlEventTouchUpInside];

    UIButton *doneBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    doneBtn.frame = CGRectMake(banner.bounds.size.width - 62.0, 7.0, 52.0, 28.0);
    [doneBtn setTitle:@"完成" forState:UIControlStateNormal];
    [doneBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    doneBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
    doneBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.56 blue:0.96 alpha:1.0];
    doneBtn.layer.cornerRadius = 14.0;
    [doneBtn addTarget:self action:@selector(actionFinishDrawMode) forControlEvents:UIControlEventTouchUpInside];

    [banner addSubview:tip];
    [banner addSubview:undoBtn];
    [banner addSubview:doneBtn];
    [overlay addSubview:banner];
    self.drawBanner = banner;

    [parent addSubview:overlay];
    self.drawOverlay = overlay;
    [self refreshVisibilityAndAppearance];
}

- (void)actionFinishDrawMode {
    [self cleanupDrawModeViews];
    [self refreshVisibilityAndAppearance];
}

- (void)actionUndoLastMask {
    VSMaskItem *last = self.masks.lastObject;
    if (!last) return;
    [last.view removeFromSuperview];
    [self.masks removeLastObject];
    [self updateEntryStyle];
    [self triggerHaptic];
}

- (void)handleDrawPan:(UIPanGestureRecognizer *)pan {
    CGPoint pt = [pan locationInView:self.drawOverlay];
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.drawStartPoint = pt;
        self.drawPreviewBox.frame = CGRectMake(pt.x, pt.y, 1, 1);
        self.drawPreviewBox.hidden = NO;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGFloat x = MIN(self.drawStartPoint.x, pt.x);
        CGFloat y = MIN(self.drawStartPoint.y, pt.y);
        CGFloat w = fabs(pt.x - self.drawStartPoint.x);
        CGFloat h = fabs(pt.y - self.drawStartPoint.y);
        self.drawPreviewBox.frame = CGRectMake(x, y, w, h);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGRect rect = self.drawPreviewBox.frame;
        self.drawPreviewBox.hidden = YES;
        if (pan.state == UIGestureRecognizerStateEnded && rect.size.width >= 14.0 && rect.size.height >= 14.0) {
            [self addMaskWithRect:rect label:@"已遮挡" isAuto:NO];
            [self triggerHaptic];
        }
    }
}

- (void)handleDrawTap:(UITapGestureRecognizer *)tap {
    CGPoint pt = [tap locationInView:self.drawOverlay];
    CGFloat topGuard = MAX(self.window.safeAreaInsets.top + 56.0, 104.0);
    if (pt.y < topGuard) return;

    for (NSInteger i = (NSInteger)self.masks.count - 1; i >= 0; i--) {
        VSMaskItem *item = self.masks[i];
        if (CGRectContainsPoint(item.rect, pt)) {
            [item.view removeFromSuperview];
            [self.masks removeObjectAtIndex:i];
            [self updateEntryStyle];
            [self triggerHaptic];
            return;
        }
    }

    CGRect bar = CGRectMake(pt.x - 62.0, pt.y - 17.0, 124.0, 34.0);
    [self addMaskWithRect:bar label:@"已遮挡" isAuto:NO];
    [self triggerHaptic];
}

- (void)actionExportCleanScreenshot {
    [self dismissControlPanel];
    [self cleanupDrawModeViews];

    NSArray<VSMaskItem *> *snapshotMasks = [self.masks copy];
    BOOL drawLabels = self.showMaskLabels;

    if (self.window) self.window.hidden = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIImage *rawShot = VSCaptureCurrentScreenImage();
        [self refreshVisibilityAndAppearance];

        if (!rawShot) {
            [self showToast:@"截屏失败，请先点击「隐身球 5 秒」再用系统快捷键截屏" duration:2.8];
            return;
        }

        CGSize sz = rawShot.size;
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
        fmt.scale = rawShot.scale;
        fmt.opaque = YES;

        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
        UIImage *finalImg = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [rawShot drawInRect:CGRectMake(0, 0, sz.width, sz.height)];

            for (VSMaskItem *item in snapshotMasks) {
                CGRect r = item.rect;
                CGFloat radius = MIN(6.0, MIN(r.size.width, r.size.height) * 0.25);
                UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:radius];
                [[UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0] setFill];
                [path fill];

                if (drawLabels && item.label.length > 0 && r.size.width >= 32.0 && r.size.height >= 16.0) {
                    NSString *drawText = item.label;
                    if (r.size.width < 64.0) {
                        if ([drawText isEqualToString:@"头像已遮挡"]) drawText = @"头像";
                        else if ([drawText isEqualToString:@"昵称已遮挡"]) drawText = @"昵称";
                        else if ([drawText isEqualToString:@"标题已遮挡"]) drawText = @"标题";
                    }
                    CGFloat fontSize = MIN(13.0, MAX(9.0, r.size.height * 0.52));
                    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
                    ps.alignment = NSTextAlignmentCenter;
                    ps.lineBreakMode = NSLineBreakByTruncatingTail;
                    NSDictionary *attrs = @{
                        NSFontAttributeName: [UIFont systemFontOfSize:fontSize weight:UIFontWeightMedium],
                        NSForegroundColorAttributeName: [UIColor colorWithWhite:0.86 alpha:1.0],
                        NSParagraphStyleAttributeName: ps
                    };
                    CGSize textSz = [drawText sizeWithAttributes:attrs];
                    CGRect textRect = CGRectMake(r.origin.x + 3.0,
                                                 r.origin.y + (r.size.height - textSz.height) * 0.5,
                                                 r.size.width - 6.0,
                                                 textSz.height);
                    [drawText drawInRect:textRect withAttributes:attrs];
                }
            }
        }];

        NSData *pngData = UIImagePNGRepresentation(finalImg);
        UIImage *cleanImg = pngData ? [UIImage imageWithData:pngData] : finalImg;

        if (cleanImg) {
            [UIPasteboard generalPasteboard].image = cleanImg;
            UIImageWriteToSavedPhotosAlbum(cleanImg, self, @selector(vsImage:didFinishSavingWithError:contextInfo:), NULL);
        }
    });
}

- (void)vsImage:(UIImage *)image didFinishSavingWithError:(NSError *)error contextInfo:(void *)contextInfo {
    [self triggerHaptic];
    if (!error) {
        [self showToast:@"✅ 无痕脱敏图已保存到相册并复制到剪贴板" duration:2.5];
    } else {
        [self showToast:@"✅ 已复制到剪贴板（相册写入受限，可直接粘贴发送）" duration:2.8];
    }
}

@end

__attribute__((constructor))
static void VSBootstrapSpringBoard(void) {
    @autoreleasepool {
        NSString *bid = [NSBundle mainBundle].bundleIdentifier;
        if (![bid isEqualToString:@"com.apple.springboard"]) return;

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[VSOverlayManager sharedManager] start];
            });
        }];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[VSOverlayManager sharedManager] start];
        });
    }
}
