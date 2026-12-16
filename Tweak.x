#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static CFStringRef const kVSPrefsDomain = CFSTR("com.veilshot.privacy.prefs");
static CFStringRef const kVSPrefsNotify = CFSTR("com.veilshot.privacy.prefs/ReloadPrefs");

static const NSInteger kVSAvatarShieldTag  = 0x56532001;
static const NSInteger kVSAutoShieldTag    = 0x56532002;
static const NSInteger kVSManualShieldTag  = 0x56532003;
static const NSInteger kVSFloatingBallTag  = 0x56532010;
static const NSInteger kVSPanelBackdropTag = 0x56532011;
static const NSInteger kVSPickerOverlayTag = 0x56532012;

static const void *kVSOrigTextKey          = &kVSOrigTextKey;
static const void *kVSOrigAttrTextKey      = &kVSOrigAttrTextKey;
static const void *kVSUsedAttrKey          = &kVSUsedAttrKey;
static const void *kVSTapInstalledKey      = &kVSTapInstalledKey;

static NSString *const kVSLocalTempKeywordsKey = @"VeilShotTempKeywordsV2";

static BOOL VSShouldRunInCurrentProcess(void) {
    static BOOL checked = NO;
    static BOOL allowed = NO;
    if (!checked) {
        checked = YES;
        NSBundle *mainBundle = NSBundle.mainBundle;
        NSString *bundlePath = mainBundle.bundlePath ?: @"";
        NSString *bundleID = mainBundle.bundleIdentifier ?: @"";

        BOOL isApp = [bundlePath hasSuffix:@".app"];
        BOOL isCoreService = [bundlePath containsString:@"/System/Library/CoreServices/"];
        BOOL isPlugin = [bundlePath containsString:@"/PlugIns/"] || [bundlePath hasSuffix:@".appex"];
        BOOL isExcludedID = ([bundleID length] == 0 ||
                             [bundleID isEqualToString:@"com.apple.springboard"] ||
                             [bundleID isEqualToString:@"com.apple.Preferences"] ||
                             [bundleID hasPrefix:@"com.apple.WebKit"]);

        allowed = (isApp && !isCoreService && !isPlugin && !isExcludedID);
    }
    return allowed;
}

static BOOL VSReadPrefBool(NSString *key, BOOL fallback) {
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, kVSPrefsDomain);
    if ([val isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)val boolValue];
    }
    return fallback;
}

static NSString *VSReadPrefString(NSString *key) {
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, kVSPrefsDomain);
    if ([val isKindOfClass:[NSString class]]) {
        return (NSString *)val;
    }
    return @"";
}

@interface VSRegRule : NSObject
@property (nonatomic, strong) NSRegularExpression *regex;
@property (nonatomic, copy) NSString *replacement;
@property (nonatomic, copy) NSString *prefKey;
@end

@implementation VSRegRule
@end

static NSArray<VSRegRule *> *VSBuiltInRules(void) {
    static NSArray<VSRegRule *> *rules = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSArray<NSString *> *> *specs = @[
            @[@"maskEmailIP", @"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", @"「邮箱已隐藏」"],
            @[@"maskIdOrder", @"(?<![0-9])(?:\\d{17}[0-9Xx]|\\d{4}[\\s-]\\d{4}[\\s-]\\d{4}[\\s-]\\d{4}(?:[\\s-]\\d{1,4})?|\\d{12,24})(?![0-9])", @"「单号已隐藏」"],
            @[@"maskPhone",   @"(?:\\+?86[\\s-]?)?(?<![0-9])1[3-9]\\d[\\s-]?\\d{4}[\\s-]?\\d{4}(?![0-9])", @"「手机号已隐藏」"],
            @[@"maskAmount",  @"(?:[¥￥$€£]\\s*\\d[\\d,]*(?:\\.\\d{1,2})?|(?<![0-9])\\d[\\d,]*(?:\\.\\d{1,2})?\\s*(?:元|RMB|CNY|USD|JPY))", @"「金额已隐藏」"],
            @[@"maskAddress", @"(?:[\\u4e00-\\u9fa5]{2,6}(?:省|市|区|县|镇|街道)){1,3}[\\u4e00-\\u9fa5A-Za-z0-9\\-#]{2,24}(?:路|街|道|巷|弄|号|栋|幢|单元|室|层|楼|座)", @"「地址已隐藏」"],
            @[@"maskEmailIP", @"(?<![0-9])(?:(?:25[0-5]|2[0-4]\\d|[01]?\\d\\d?)\\.){3}(?:25[0-5]|2[0-4]\\d|[01]?\\d\\d?)(?![0-9])", @"「IP已隐藏」"]
        ];
        NSMutableArray<VSRegRule *> *compiled = [NSMutableArray array];
        for (NSArray<NSString *> *item in specs) {
            NSError *err = nil;
            NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:item[1] options:0 error:&err];
            if (rx && !err) {
                VSRegRule *r = [VSRegRule new];
                r.prefKey = item[0];
                r.regex = rx;
                r.replacement = item[2];
                [compiled addObject:r];
            }
        }
        rules = [compiled copy];
    });
    return rules;
}

static BOOL VSIsDarkMode(UIView *view) {
    if (@available(iOS 13.0, *)) {
        return view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    }
    return NO;
}

static UIColor *VSShieldBgColor(UIView *host) {
    return VSIsDarkMode(host)
        ? [UIColor colorWithRed:0.16 green:0.18 blue:0.22 alpha:1.0]
        : [UIColor colorWithRed:0.88 green:0.92 blue:0.96 alpha:1.0];
}

static UIColor *VSShieldFgColor(UIView *host) {
    return VSIsDarkMode(host)
        ? [UIColor colorWithRed:0.65 green:0.80 blue:0.96 alpha:1.0]
        : [UIColor colorWithRed:0.18 green:0.35 blue:0.55 alpha:1.0];
}

static BOOL VSIsOurUIView(UIView *v) {
    UIView *cur = v;
    while (cur) {
        if (cur.tag == kVSFloatingBallTag ||
            cur.tag == kVSPanelBackdropTag ||
            cur.tag == kVSPickerOverlayTag ||
            cur.tag == kVSAvatarShieldTag ||
            cur.tag == kVSAutoShieldTag ||
            cur.tag == kVSManualShieldTag) {
            return YES;
        }
        cur = cur.superview;
    }
    return NO;
}

static UIWindow *VSFindMainAppWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene.activationState != UISceneActivationStateForegroundActive) continue;
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            UIWindow *fallback = nil;
            for (UIWindow *w in ws.windows) {
                if (w.hidden || w.alpha < 0.05) continue;
                NSString *cls = NSStringFromClass([w class]);
                if ([cls containsString:@"Keyboard"] ||
                    [cls containsString:@"TextEffects"] ||
                    [cls containsString:@"Remote"] ||
                    [cls hasPrefix:@"_"]) {
                    continue;
                }
                if (w.isKeyWindow) return w;
                if (!fallback) fallback = w;
            }
            if (fallback) return fallback;
        }
    }
    return nil;
}

@interface VSManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL tweakEnabled;
@property (nonatomic, assign) BOOL showFloatingBall;
@property (nonatomic, assign) BOOL tripleTapEnabled;
@property (nonatomic, assign) BOOL maskPhone;
@property (nonatomic, assign) BOOL maskAmount;
@property (nonatomic, assign) BOOL maskIdOrder;
@property (nonatomic, assign) BOOL maskEmailIP;
@property (nonatomic, assign) BOOL maskAddress;
@property (nonatomic, assign) BOOL maskAvatars;
@property (nonatomic, copy)   NSString *prefsKeywordsRaw;

@property (nonatomic, assign) BOOL privacyActive;
@property (nonatomic, assign) BOOL hiddenForScreenshot;
@property (nonatomic, strong) NSMutableArray<NSString *> *tempKeywords;
@property (nonatomic, strong) NSHashTable<UIView *> *trackedTextViews;
@property (nonatomic, strong) NSHashTable<UIView *> *activeShields;

@property (nonatomic, strong) UIButton *floatingBall;
@property (nonatomic, strong) UIView *panelBackdrop;
@property (nonatomic, strong) UIView *pickerOverlay;
@property (nonatomic, assign) CGPoint savedBallCenter;
@property (nonatomic, assign) BOOL hasSavedBallCenter;

+ (instancetype)shared;
- (void)reloadPreferences;
- (void)attachToActiveWindowIfNeeded;
@end

static void VSHandlePrefsNotification(CFNotificationCenterRef center,
                                      void *observer,
                                      CFStringRef name,
                                      const void *object,
                                      CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[VSManager shared] reloadPreferences];
    });
}

@implementation VSManager

+ (instancetype)shared {
    static VSManager *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [VSManager new];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _trackedTextViews = [NSHashTable weakObjectsHashTable];
        _activeShields = [NSHashTable weakObjectsHashTable];
        NSArray *savedTemp = [NSUserDefaults.standardUserDefaults stringArrayForKey:kVSLocalTempKeywordsKey];
        _tempKeywords = savedTemp ? [savedTemp mutableCopy] : [NSMutableArray array];
        [self reloadPreferences];
        [self registerNotifications];
    }
    return self;
}

- (void)registerNotifications {
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(onAppActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(onKeyWindowChanged) name:UIWindowDidBecomeKeyNotification object:nil];
    [nc addObserver:self selector:@selector(onUserTookScreenshot) name:UIApplicationUserDidTakeScreenshotNotification object:nil];

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                    (__bridge const void *)self,
                                    VSHandlePrefsNotification,
                                    kVSPrefsNotify,
                                    NULL,
                                    CFNotificationSuspensionBehaviorCoalesce);
}

- (void)reloadPreferences {
    CFPreferencesAppSynchronize(kVSPrefsDomain);
    self.tweakEnabled     = VSReadPrefBool(@"enabled", YES);
    self.showFloatingBall = VSReadPrefBool(@"showFloatingBall", YES);
    self.tripleTapEnabled = VSReadPrefBool(@"tripleTapEnabled", YES);
    self.maskPhone        = VSReadPrefBool(@"maskPhone", YES);
    self.maskAmount       = VSReadPrefBool(@"maskAmount", YES);
    self.maskIdOrder      = VSReadPrefBool(@"maskIdOrder", YES);
    self.maskEmailIP      = VSReadPrefBool(@"maskEmailIP", YES);
    self.maskAddress      = VSReadPrefBool(@"maskAddress", YES);
    self.maskAvatars      = VSReadPrefBool(@"maskAvatars", YES);
    self.prefsKeywordsRaw = VSReadPrefString(@"customKeywords");

    if (!self.tweakEnabled) {
        [self dismissPanel];
        [self exitManualPicker];
        [self restoreAll];
        [self.floatingBall removeFromSuperview];
    } else {
        [self attachToActiveWindowIfNeeded];
        [self updateFloatingBallAppearance];
    }
}

- (void)onAppActive {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self reloadPreferences];
    });
}

- (void)onKeyWindowChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self attachToActiveWindowIfNeeded];
    });
}

- (void)onUserTookScreenshot {
    if (self.hiddenForScreenshot) {
        self.hiddenForScreenshot = NO;
        [self triggerHaptic];
        [self attachToActiveWindowIfNeeded];
        self.floatingBall.hidden = !self.showFloatingBall;
    }
}

- (void)triggerHaptic {
    @try {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen prepare];
        [gen impactOccurred];
    } @catch (NSException *e) {}
}

- (void)attachToActiveWindowIfNeeded {
    if (!self.tweakEnabled) return;
    UIWindow *win = VSFindMainAppWindow();
    if (!win) return;

    if (self.tripleTapEnabled && ![objc_getAssociatedObject(win, kVSTapInstalledKey) boolValue]) {
        objc_setAssociatedObject(win, kVSTapInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTripleDoubleTap:)];
        tap.numberOfTouchesRequired = 3;
        tap.numberOfTapsRequired = 2;
        tap.cancelsTouchesInView = NO;
        tap.delaysTouchesBegan = NO;
        tap.delegate = self;
        [win addGestureRecognizer:tap];
    }

    if (!self.showFloatingBall || self.hiddenForScreenshot) {
        self.floatingBall.hidden = YES;
        return;
    }

    if (!self.floatingBall) {
        UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
        ball.tag = kVSFloatingBallTag;
        ball.frame = CGRectMake(win.bounds.size.width - 54.0, win.bounds.size.height * 0.42, 46.0, 46.0);
        ball.layer.cornerRadius = 23.0;
        ball.layer.borderWidth = 1.0;
        ball.layer.shadowColor = [UIColor blackColor].CGColor;
        ball.layer.shadowOpacity = 0.25;
        ball.layer.shadowRadius = 6.0;
        ball.layer.shadowOffset = CGSizeMake(0, 3);
        ball.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
        [ball addTarget:self action:@selector(onFloatingBallTapped) forControlEvents:UIControlEventTouchUpInside];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleBallPan:)];
        [ball addGestureRecognizer:pan];

        self.floatingBall = ball;
    }

    if (self.floatingBall.superview != win) {
        [win addSubview:self.floatingBall];
        if (self.hasSavedBallCenter) {
            self.floatingBall.center = self.savedBallCenter;
        }
    }
    self.floatingBall.hidden = NO;
    [win bringSubviewToFront:self.floatingBall];
    [self updateFloatingBallAppearance];
}

- (void)updateFloatingBallAppearance {
    if (!self.floatingBall) return;
    if (self.privacyActive) {
        [self.floatingBall setTitle:@"🔒" forState:UIControlStateNormal];
        self.floatingBall.backgroundColor = [UIColor colorWithRed:0.14 green:0.56 blue:0.94 alpha:0.90];
        self.floatingBall.layer.borderColor = [UIColor colorWithRed:0.65 green:0.88 blue:1.0 alpha:0.85].CGColor;
        self.floatingBall.alpha = 0.92;
    } else {
        [self.floatingBall setTitle:@"🛡️" forState:UIControlStateNormal];
        self.floatingBall.backgroundColor = [UIColor colorWithRed:0.10 green:0.12 blue:0.16 alpha:0.55];
        self.floatingBall.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
        self.floatingBall.alpha = 0.65;
    }
}

- (void)handleBallPan:(UIPanGestureRecognizer *)pan {
    UIView *ball = pan.view;
    UIView *parent = ball.superview;
    if (!parent) return;

    if (pan.state == UIGestureRecognizerStateBegan) {
        ball.alpha = 0.95;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [pan translationInView:parent];
        CGPoint c = CGPointMake(ball.center.x + delta.x, ball.center.y + delta.y);
        c.x = MAX(28.0, MIN(parent.bounds.size.width - 28.0, c.x));
        c.y = MAX(72.0, MIN(parent.bounds.size.height - 64.0, c.y));
        ball.center = c;
        [pan setTranslation:CGPointZero inView:parent];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat targetX = (ball.center.x < parent.bounds.size.width * 0.5) ? 28.0 : (parent.bounds.size.width - 28.0);
        CGPoint snapped = CGPointMake(targetX, ball.center.y);
        self.savedBallCenter = snapped;
        self.hasSavedBallCenter = YES;
        [UIView animateWithDuration:0.22 animations:^{
            ball.center = snapped;
        } completion:^(BOOL finished) {
            [self updateFloatingBallAppearance];
        }];
    }
}

- (void)handleTripleDoubleTap:(UIGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateRecognized && self.tweakEnabled && self.tripleTapEnabled) {
        [self triggerHaptic];
        [self showControlPanel];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g1 shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)g2 {
    return YES;
}

- (void)onFloatingBallTapped {
    [self triggerHaptic];
    if (self.panelBackdrop) {
        [self dismissPanel];
    } else {
        [self showControlPanel];
    }
}

- (UIButton *)makePanelActionButton:(NSString *)title bgColor:(UIColor *)bg action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    btn.backgroundColor = bg;
    btn.layer.cornerRadius = 12.0;
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    [btn.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)showControlPanel {
    [self dismissPanel];
    [self exitManualPicker];

    UIWindow *win = VSFindMainAppWindow();
    if (!win) return;

    UIView *backdrop = [[UIView alloc] initWithFrame:win.bounds];
    backdrop.tag = kVSPanelBackdropTag;
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.42];

    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBackdropTapped:)];
    [backdrop addGestureRecognizer:dismissTap];

    CGFloat cardW = MIN(win.bounds.size.width - 36.0, 340.0);
    UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = VSIsDarkMode(win)
        ? [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:0.97]
        : [UIColor colorWithRed:0.97 green:0.98 blue:1.00 alpha:0.98];
    card.layer.cornerRadius = 20.0;
    card.layer.borderWidth = 0.8;
    card.layer.borderColor = [UIColor colorWithRed:0.35 green:0.68 blue:0.96 alpha:0.35].CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.25;
    card.layer.shadowRadius = 16.0;
    card.layer.shadowOffset = CGSizeMake(0, 6);
    [backdrop addSubview:card];

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:backdrop.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:backdrop.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:cardW]
    ]];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10.0;
    [card addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:18.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16.0]
    ]];

    UILabel *title = [UILabel new];
    title.text = self.privacyActive ? @"🔒 VeilShot · 隐私模式已开启" : @"🛡️ VeilShot · 截屏前防反推保护";
    title.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightBold];
    title.textColor = VSIsDarkMode(win) ? [UIColor whiteColor] : [UIColor colorWithRed:0.10 green:0.14 blue:0.20 alpha:1.0];
    title.textAlignment = NSTextAlignmentCenter;

    UILabel *subtitle = [UILabel new];
    subtitle.text = self.privacyActive
        ? @"当前屏幕已替换敏感词与头像，可隐藏浮球后直接截屏"
        : @"点击下方按钮对当前页面执行不可逆占位脱敏，可在系统设置里自定义规则";
    subtitle.font = [UIFont systemFontOfSize:12.0];
    subtitle.textColor = [UIColor secondaryLabelColor];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.numberOfLines = 0;

    [stack addArrangedSubview:title];
    [stack addArrangedSubview:subtitle];

    if (!self.privacyActive) {
        UIButton *startBtn = [self makePanelActionButton:@"🛡️ 一键脱敏当前页面"
                                                 bgColor:[UIColor colorWithRed:0.16 green:0.55 blue:0.94 alpha:1.0]
                                                  action:@selector(onPanelStartPrivacy)];
        [stack addArrangedSubview:startBtn];
    } else {
        UIButton *restoreBtn = [self makePanelActionButton:@"🔄 恢复原始页面"
                                                   bgColor:[UIColor colorWithRed:0.86 green:0.26 blue:0.28 alpha:1.0]
                                                    action:@selector(onPanelRestore)];
        [stack addArrangedSubview:restoreBtn];

        UIButton *rescanBtn = [self makePanelActionButton:@"🔍 重新扫描新滚出的内容"
                                                  bgColor:[UIColor colorWithRed:0.16 green:0.55 blue:0.94 alpha:1.0]
                                                   action:@selector(onPanelRescan)];
        [stack addArrangedSubview:rescanBtn];
    }

    UIStackView *row1 = [[UIStackView alloc] init];
    row1.axis = UILayoutConstraintAxisHorizontal;
    row1.distribution = UIStackViewDistributionFillEqually;
    row1.spacing = 8.0;

    UIColor *slateBg = VSIsDarkMode(win)
        ? [UIColor colorWithRed:0.22 green:0.25 blue:0.30 alpha:1.0]
        : [UIColor colorWithRed:0.30 green:0.38 blue:0.48 alpha:1.0];

    UIButton *pickBtn = [self makePanelActionButton:@"👆 点哪挡哪" bgColor:slateBg action:@selector(onPanelEnterPicker)];
    UIButton *shotBtn = [self makePanelActionButton:@"📸 隐身5秒截屏" bgColor:slateBg action:@selector(onPanelHideForShot)];
    [row1 addArrangedSubview:pickBtn];
    [row1 addArrangedSubview:shotBtn];
    [stack addArrangedSubview:row1];

    UIStackView *row2 = [[UIStackView alloc] init];
    row2.axis = UILayoutConstraintAxisHorizontal;
    row2.distribution = UIStackViewDistributionFillEqually;
    row2.spacing = 8.0;

    UIButton *kwBtn = [self makePanelActionButton:@"➕ 临时隐藏词" bgColor:slateBg action:@selector(onPanelKeywords)];
    UIButton *closeBtn = [self makePanelActionButton:@"收起面板"
                                             bgColor:[UIColor colorWithWhite:0.5 alpha:0.35]
                                              action:@selector(dismissPanel)];
    [row2 addArrangedSubview:kwBtn];
    [row2 addArrangedSubview:closeBtn];
    [stack addArrangedSubview:row2];

    [win addSubview:backdrop];
    self.panelBackdrop = backdrop;
}

- (void)onBackdropTapped:(UITapGestureRecognizer *)gr {
    UIView *card = self.panelBackdrop.subviews.firstObject;
    CGPoint pt = [gr locationInView:card];
    if (![card pointInside:pt withEvent:nil]) {
        [self dismissPanel];
    }
}

- (void)dismissPanel {
    [self.panelBackdrop removeFromSuperview];
    self.panelBackdrop = nil;
}

- (void)onPanelStartPrivacy {
    [self triggerHaptic];
    [self dismissPanel];
    self.privacyActive = YES;
    [self applyRedactionsToCurrentWindow];
    [self updateFloatingBallAppearance];
}

- (void)onPanelRescan {
    [self triggerHaptic];
    [self dismissPanel];
    [self applyRedactionsToCurrentWindow];
}

- (void)onPanelRestore {
    [self triggerHaptic];
    [self dismissPanel];
    [self exitManualPicker];
    [self restoreAll];
    [self updateFloatingBallAppearance];
}

- (void)onPanelHideForShot {
    [self triggerHaptic];
    [self dismissPanel];
    [self exitManualPicker];
    self.hiddenForScreenshot = YES;
    self.floatingBall.hidden = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.hiddenForScreenshot) {
            self.hiddenForScreenshot = NO;
            [self attachToActiveWindowIfNeeded];
        }
    });
}

- (void)onPanelEnterPicker {
    [self triggerHaptic];
    [self dismissPanel];
    self.privacyActive = YES;
    [self updateFloatingBallAppearance];
    [self enterManualPicker];
}

- (void)onPanelKeywords {
    [self dismissPanel];
    UIWindow *win = VSFindMainAppWindow();
    UIViewController *presenter = win.rootViewController;
    while (presenter.presentedViewController) {
        presenter = presenter.presentedViewController;
    }
    if (!presenter) return;

    NSString *cur = self.tempKeywords.count > 0 ? [self.tempKeywords componentsJoinedByString:@"、"] : @"暂无";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"临时隐藏关键词"
                                                                   message:[NSString stringWithFormat:@"本 App 临时词：%@\n（如需全手机通用词，可在系统设置 → VeilShot 中填写）", cur]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"多个词用逗号分隔，如：张三,wxid_xxx";
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"添加并立即遮挡" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *raw = alert.textFields.firstObject.text ?: @"";
        NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@",，、\n"];
        for (NSString *part in [raw componentsSeparatedByCharactersInSet:seps]) {
            NSString *t = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length > 0 && ![self.tempKeywords containsObject:t]) {
                [self.tempKeywords addObject:t];
            }
        }
        [NSUserDefaults.standardUserDefaults setObject:self.tempKeywords forKey:kVSLocalTempKeywordsKey];
        self.privacyActive = YES;
        [self applyRedactionsToCurrentWindow];
        [self updateFloatingBallAppearance];
    }]];
    if (self.tempKeywords.count > 0) {
        [alert addAction:[UIAlertAction actionWithTitle:@"清空临时词" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self.tempKeywords removeAllObjects];
            [NSUserDefaults.standardUserDefaults removeObjectForKey:kVSLocalTempKeywordsKey];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)enterManualPicker {
    [self exitManualPicker];
    UIWindow *win = VSFindMainAppWindow();
    if (!win) return;

    UIView *overlay = [[UIView alloc] initWithFrame:win.bounds];
    overlay.tag = kVSPickerOverlayTag;
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.backgroundColor = [UIColor colorWithRed:0.15 green:0.55 blue:0.95 alpha:0.08];
    overlay.layer.borderWidth = 2.0;
    overlay.layer.borderColor = [UIColor colorWithRed:0.20 green:0.65 blue:1.0 alpha:0.8].CGColor;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handlePickerTap:)];
    [overlay addGestureRecognizer:tap];

    CGFloat topY = MAX(win.safeAreaInsets.top + 8.0, 56.0);
    UIView *banner = [[UIView alloc] initWithFrame:CGRectMake(16.0, topY, win.bounds.size.width - 32.0, 40.0)];
    banner.backgroundColor = [UIColor colorWithRed:0.10 green:0.14 blue:0.20 alpha:0.94];
    banner.layer.cornerRadius = 20.0;

    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(14.0, 0, banner.bounds.size.width - 84.0, 40.0)];
    tip.text = @"👆 点选任意区域遮挡 · 点色块揭除";
    tip.textColor = [UIColor whiteColor];
    tip.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];

    UIButton *doneBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    doneBtn.frame = CGRectMake(banner.bounds.size.width - 66.0, 6.0, 56.0, 28.0);
    [doneBtn setTitle:@"完成" forState:UIControlStateNormal];
    [doneBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    doneBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
    doneBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.58 blue:0.96 alpha:1.0];
    doneBtn.layer.cornerRadius = 14.0;
    [doneBtn addTarget:self action:@selector(exitManualPicker) forControlEvents:UIControlEventTouchUpInside];

    [banner addSubview:tip];
    [banner addSubview:doneBtn];
    [overlay addSubview:banner];

    [win addSubview:overlay];
    self.pickerOverlay = overlay;
    self.floatingBall.hidden = YES;
}

- (void)exitManualPicker {
    [self.pickerOverlay removeFromSuperview];
    self.pickerOverlay = nil;
    if (self.showFloatingBall && !self.hiddenForScreenshot) {
        self.floatingBall.hidden = NO;
    }
}

- (void)handlePickerTap:(UITapGestureRecognizer *)gr {
    UIWindow *win = VSFindMainAppWindow();
    if (!win) return;

    CGPoint pt = [gr locationInView:win];
    self.pickerOverlay.hidden = YES;
    UIView *hit = [win hitTest:pt withEvent:nil];
    self.pickerOverlay.hidden = NO;

    if (!hit || hit == win || VSIsOurUIView(hit)) {
        if (hit && hit.tag == kVSManualShieldTag) {
            UIView *shield = [hit isKindOfClass:[UILabel class]] ? hit.superview : hit;
            [shield removeFromSuperview];
            [self.activeShields removeObject:shield];
            [self triggerHaptic];
        }
        return;
    }

    if (hit.bounds.size.width > win.bounds.size.width * 0.88 &&
        hit.bounds.size.height > win.bounds.size.height * 0.70) {
        return;
    }

    [self addOpaqueShieldToView:hit tag:kVSManualShieldTag title:@"已遮挡"];
    [self triggerHaptic];
}

- (NSArray<VSRegRule *> *)activeRules {
    NSMutableArray<VSRegRule *> *out = [NSMutableArray array];
    for (VSRegRule *r in VSBuiltInRules()) {
        BOOL on = YES;
        if ([r.prefKey isEqualToString:@"maskPhone"])   on = self.maskPhone;
        else if ([r.prefKey isEqualToString:@"maskAmount"])  on = self.maskAmount;
        else if ([r.prefKey isEqualToString:@"maskIdOrder"]) on = self.maskIdOrder;
        else if ([r.prefKey isEqualToString:@"maskEmailIP"]) on = self.maskEmailIP;
        else if ([r.prefKey isEqualToString:@"maskAddress"]) on = self.maskAddress;
        if (on) [out addObject:r];
    }

    NSMutableArray<NSString *> *allKws = [NSMutableArray arrayWithArray:self.tempKeywords];
    if (self.prefsKeywordsRaw.length > 0) {
        NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@",，、\n"];
        for (NSString *part in [self.prefsKeywordsRaw componentsSeparatedByCharactersInSet:seps]) {
            NSString *t = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length > 0) [allKws addObject:t];
        }
    }

    for (NSString *kw in allKws) {
        NSString *escaped = [NSRegularExpression escapedPatternForString:kw];
        NSError *err = nil;
        NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:escaped
                                                                            options:NSRegularExpressionCaseInsensitive
                                                                              error:&err];
        if (rx && !err) {
            VSRegRule *r = [VSRegRule new];
            r.regex = rx;
            r.replacement = @"「隐私已隐藏」";
            [out addObject:r];
        }
    }
    return out;
}

- (NSString *)redactString:(NSString *)input rules:(NSArray<VSRegRule *> *)rules changed:(BOOL *)changed {
    if (changed) *changed = NO;
    if (input.length == 0) return input;
    NSMutableString *work = [input mutableCopy];
    BOOL did = NO;
    for (VSRegRule *r in rules) {
        NSArray<NSTextCheckingResult *> *ms = [r.regex matchesInString:work options:0 range:NSMakeRange(0, work.length)];
        if (ms.count == 0) continue;
        did = YES;
        for (NSInteger i = (NSInteger)ms.count - 1; i >= 0; i--) {
            [work replaceCharactersInRange:ms[i].range withString:r.replacement];
        }
    }
    if (changed) *changed = did;
    return did ? [work copy] : input;
}

- (NSAttributedString *)redactAttributed:(NSAttributedString *)input rules:(NSArray<VSRegRule *> *)rules changed:(BOOL *)changed {
    if (changed) *changed = NO;
    if (input.length == 0) return input;
    NSMutableAttributedString *work = [input mutableCopy];
    BOOL did = NO;
    for (VSRegRule *r in rules) {
        NSString *plain = work.string;
        NSArray<NSTextCheckingResult *> *ms = [r.regex matchesInString:plain options:0 range:NSMakeRange(0, plain.length)];
        if (ms.count == 0) continue;
        did = YES;
        for (NSInteger i = (NSInteger)ms.count - 1; i >= 0; i--) {
            [work replaceCharactersInRange:ms[i].range withString:r.replacement];
        }
    }
    if (changed) *changed = did;
    return did ? [work copy] : input;
}

- (void)addOpaqueShieldToView:(UIView *)target tag:(NSInteger)tag title:(NSString *)title {
    if (!target || [target viewWithTag:tag]) return;
    CGRect b = target.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0) return;

    UIView *shield = [[UIView alloc] initWithFrame:b];
    shield.tag = tag;
    shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shield.backgroundColor = VSShieldBgColor(target);
    shield.layer.cornerRadius = MIN(10.0, MIN(b.size.width, b.size.height) * 0.25);
    shield.clipsToBounds = YES;
    shield.userInteractionEnabled = (tag == kVSManualShieldTag);

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectInset(shield.bounds, 4, 2)];
    lbl.tag = tag;
    lbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    lbl.text = title;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.font = [UIFont systemFontOfSize:MAX(10.0, MIN(13.0, b.size.height * 0.45)) weight:UIFontWeightMedium];
    lbl.textColor = VSShieldFgColor(target);
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.6;
    [shield addSubview:lbl];

    [target addSubview:shield];
    [self.activeShields addObject:shield];
}

- (BOOL)isLikelyAvatar:(UIImageView *)iv {
    if (!iv || iv.hidden || iv.alpha < 0.05 || !iv.image) return NO;
    CGRect b = iv.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    if (w < 26.0 || w > 96.0 || h < 26.0 || h > 96.0) return NO;
    if (fabs(w - h) > MAX(w, h) * 0.22) return NO;

    NSString *cls = NSStringFromClass([iv class]).lowercaseString;
    if ([cls containsString:@"avatar"] || [cls containsString:@"head"] || [cls containsString:@"portrait"] || [cls containsString:@"profile"]) {
        return YES;
    }
    if (iv.layer.cornerRadius >= 3.5 || iv.layer.mask != nil) return YES;
    if (iv.superview && (iv.superview.layer.cornerRadius >= 3.5 || iv.superview.layer.mask != nil)) {
        CGSize sb = iv.superview.bounds.size;
        if (fabs(sb.width - w) <= 6.0 && fabs(sb.height - h) <= 6.0) return YES;
    }
    return NO;
}

- (void)maskAvatarView:(UIImageView *)iv {
    if (!self.maskAvatars || ![self isLikelyAvatar:iv] || [iv viewWithTag:kVSAvatarShieldTag]) return;

    UIView *shield = [[UIView alloc] initWithFrame:iv.bounds];
    shield.tag = kVSAvatarShieldTag;
    shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shield.backgroundColor = VSShieldBgColor(iv);
    shield.userInteractionEnabled = NO;
    shield.clipsToBounds = YES;

    CGFloat cr = iv.layer.cornerRadius;
    if (cr <= 0.1 && iv.superview) cr = iv.superview.layer.cornerRadius;
    if (cr <= 0.1) cr = MIN(iv.bounds.size.width, iv.bounds.size.height) * 0.22;
    shield.layer.cornerRadius = cr;

    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:MIN(iv.bounds.size.width * 0.44, 24.0)
                                                                                          weight:UIImageSymbolWeightMedium];
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"person.fill" withConfiguration:cfg]];
        icon.tintColor = VSShieldFgColor(iv);
        icon.contentMode = UIViewContentModeCenter;
        icon.frame = shield.bounds;
        icon.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [shield addSubview:icon];
    }

    [iv addSubview:shield];
    [self.activeShields addObject:shield];
}

- (void)scanView:(UIView *)view rules:(NSArray<VSRegRule *> *)rules depth:(NSInteger)depth {
    if (!view || view.hidden || view.alpha < 0.02 || depth > 28 || VSIsOurUIView(view)) return;

    @try {
        if ([view isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)view;
            if (!objc_getAssociatedObject(lbl, kVSOrigAttrTextKey) && !objc_getAssociatedObject(lbl, kVSOrigTextKey)) {
                if (lbl.attributedText.length > 0) {
                    NSAttributedString *orig = [lbl.attributedText copy];
                    BOOL ch = NO;
                    NSAttributedString *red = [self redactAttributed:orig rules:rules changed:&ch];
                    if (ch) {
                        objc_setAssociatedObject(lbl, kVSOrigAttrTextKey, orig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                        objc_setAssociatedObject(lbl, kVSUsedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        lbl.attributedText = red;
                        [self.trackedTextViews addObject:lbl];
                    }
                } else if (lbl.text.length > 0) {
                    NSString *orig = [lbl.text copy];
                    BOOL ch = NO;
                    NSString *red = [self redactString:orig rules:rules changed:&ch];
                    if (ch) {
                        objc_setAssociatedObject(lbl, kVSOrigTextKey, orig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                        objc_setAssociatedObject(lbl, kVSUsedAttrKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        lbl.text = red;
                        [self.trackedTextViews addObject:lbl];
                    }
                }
            }
        } else if ([view isKindOfClass:[UITextView class]]) {
            UITextView *tv = (UITextView *)view;
            if (!tv.isFirstResponder && !objc_getAssociatedObject(tv, kVSOrigAttrTextKey) && !objc_getAssociatedObject(tv, kVSOrigTextKey)) {
                if (tv.attributedText.length > 0) {
                    NSAttributedString *orig = [tv.attributedText copy];
                    BOOL ch = NO;
                    NSAttributedString *red = [self redactAttributed:orig rules:rules changed:&ch];
                    if (ch) {
                        objc_setAssociatedObject(tv, kVSOrigAttrTextKey, orig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                        objc_setAssociatedObject(tv, kVSUsedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        tv.attributedText = red;
                        [self.trackedTextViews addObject:tv];
                    }
                } else if (tv.text.length > 0) {
                    NSString *orig = [tv.text copy];
                    BOOL ch = NO;
                    NSString *red = [self redactString:orig rules:rules changed:&ch];
                    if (ch) {
                        objc_setAssociatedObject(tv, kVSOrigTextKey, orig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                        objc_setAssociatedObject(tv, kVSUsedAttrKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        tv.text = red;
                        [self.trackedTextViews addObject:tv];
                    }
                }
            }
        } else if ([view isKindOfClass:[UIImageView class]]) {
            [self maskAvatarView:(UIImageView *)view];
        } else {
            CGRect b = view.bounds;
            if (b.size.width >= 20.0 && b.size.height >= 14.0 && b.size.height <= 240.0 && view.subviews.count <= 2) {
                NSString *a11y = view.accessibilityLabel;
                if (a11y.length > 0) {
                    BOOL ch = NO;
                    [self redactString:a11y rules:rules changed:&ch];
                    if (ch) {
                        [self addOpaqueShieldToView:view tag:kVSAutoShieldTag title:@"「隐私已遮挡」"];
                    }
                }
            }
        }
    } @catch (NSException *e) {}

    NSArray<UIView *> *subs = [view.subviews copy];
    for (UIView *sub in subs) {
        [self scanView:sub rules:rules depth:depth + 1];
    }
}

- (void)applyRedactionsToCurrentWindow {
    UIWindow *win = VSFindMainAppWindow();
    if (!win) return;
    NSArray<VSRegRule *> *rules = [self activeRules];
    [self scanView:win rules:rules depth:0];
    if (self.floatingBall.superview == win) {
        [win bringSubviewToFront:self.floatingBall];
    }
}

- (void)restoreAll {
    self.privacyActive = NO;
    for (UIView *v in [self.trackedTextViews allObjects]) {
        @try {
            NSAttributedString *origAttr = objc_getAssociatedObject(v, kVSOrigAttrTextKey);
            NSString *origText = objc_getAssociatedObject(v, kVSOrigTextKey);
            NSNumber *usedAttr = objc_getAssociatedObject(v, kVSUsedAttrKey);

            if ([v isKindOfClass:[UILabel class]]) {
                UILabel *lbl = (UILabel *)v;
                if (usedAttr.boolValue && origAttr) lbl.attributedText = origAttr;
                else if (origText) lbl.text = origText;
            } else if ([v isKindOfClass:[UITextView class]]) {
                UITextView *tv = (UITextView *)v;
                if (usedAttr.boolValue && origAttr) tv.attributedText = origAttr;
                else if (origText) tv.text = origText;
            }
            objc_setAssociatedObject(v, kVSOrigAttrTextKey, nil, OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(v, kVSOrigTextKey, nil, OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(v, kVSUsedAttrKey, nil, OBJC_ASSOCIATION_ASSIGN);
        } @catch (NSException *e) {}
    }
    [self.trackedTextViews removeAllObjects];

    for (UIView *s in [self.activeShields allObjects]) {
        [s removeFromSuperview];
    }
    [self.activeShields removeAllObjects];
}

@end

%ctor {
    if (!VSShouldRunInCurrentProcess()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [VSManager shared];
    });
}
