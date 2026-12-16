#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static const NSInteger kVSAvatarShieldTag  = 0x56530101;
static const NSInteger kVSAutoShieldTag    = 0x56530102;
static const NSInteger kVSManualShieldTag  = 0x56530103;

static const void *kVSOriginalTextKey      = &kVSOriginalTextKey;
static const void *kVSOriginalAttrTextKey  = &kVSOriginalAttrTextKey;
static const void *kVSUsedAttrKey          = &kVSUsedAttrKey;
static const void *kVSGesturesInstalledKey = &kVSGesturesInstalledKey;

static NSString *const kVSCustomKeywordsDefaultsKey = @"VeilShotCustomKeywordsV1";
static NSString *const kVSMaskAvatarsDefaultsKey    = @"VeilShotMaskAvatarsV1";

static BOOL sVSApplyingMutation = NO;

#pragma mark - Regex Engine

@interface VSRedactionRule : NSObject
@property (nonatomic, strong) NSRegularExpression *regex;
@property (nonatomic, copy) NSString *replacement;
@end

@implementation VSRedactionRule
@end

static NSArray<VSRedactionRule *> *VSBuiltInRules(void) {
    static NSArray<VSRedactionRule *> *rules = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSArray<NSString *> *> *specs = @[
            @[@"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", @"「邮箱已隐藏」"],
            @[@"(?<![0-9])(?:\\d{17}[0-9Xx]|\\d{4}[\\s-]\\d{4}[\\s-]\\d{4}[\\s-]\\d{4}(?:[\\s-]\\d{1,4})?|\\d{12,24})(?![0-9])", @"「单号已隐藏」"],
            @[@"(?:\\+?86[\\s-]?)?(?<![0-9])1[3-9]\\d[\\s-]?\\d{4}[\\s-]?\\d{4}(?![0-9])", @"「手机号已隐藏」"],
            @[@"(?:[¥￥$€£]\\s*\\d[\\d,]*(?:\\.\\d{1,2})?|(?<![0-9])\\d[\\d,]*(?:\\.\\d{1,2})?\\s*(?:元|RMB|CNY|USD|JPY))", @"「金额已隐藏」"],
            @[@"(?:[\\u4e00-\\u9fa5]{2,6}(?:省|市|区|县|镇|街道)){1,3}[\\u4e00-\\u9fa5A-Za-z0-9\\-#]{2,24}(?:路|街|道|巷|弄|号|栋|幢|单元|室|层|楼|座)", @"「地址已隐藏」"],
            @[@"(?<![0-9])(?:(?:25[0-5]|2[0-4]\\d|[01]?\\d\\d?)\\.){3}(?:25[0-5]|2[0-4]\\d|[01]?\\d\\d?)(?![0-9])", @"「IP已隐藏」"]
        ];

        NSMutableArray<VSRedactionRule *> *compiled = [NSMutableArray array];
        for (NSArray<NSString *> *pair in specs) {
            NSError *err = nil;
            NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pair[0]
                                                                                options:0
                                                                                  error:&err];
            if (rx && !err) {
                VSRedactionRule *r = [VSRedactionRule new];
                r.regex = rx;
                r.replacement = pair[1];
                [compiled addObject:r];
            }
        }
        rules = [compiled copy];
    });
    return rules;
}

#pragma mark - Overlay Window & HUD Declaration

@interface VSOverlayWindow : UIWindow
@property (nonatomic, weak) UIView *interactivePillView;
@property (nonatomic, weak) UIView *manualPickerView;
@end

@interface VSPrivacyManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, assign, readonly) BOOL enabled;
@property (nonatomic, assign) BOOL maskAvatars;
@property (nonatomic, assign) BOOL manualPickMode;
@property (nonatomic, strong) NSMutableArray<NSString *> *customKeywords;
@property (nonatomic, strong) NSHashTable<UIView *> *trackedTextViews;
@property (nonatomic, strong) NSHashTable<UIView *> *activeShieldViews;
@property (nonatomic, strong) VSOverlayWindow *overlayWindow;
@property (nonatomic, strong) UIView *hudPill;
@property (nonatomic, strong) UIButton *avatarBtn;
@property (nonatomic, strong) UIButton *pickBtn;
@property (nonatomic, strong) UIView *manualPickerOverlay;

+ (instancetype)shared;
- (void)togglePrivacyMode;
- (void)setPrivacyEnabled:(BOOL)enabled;
- (void)redactLabelIfNeeded:(UILabel *)label;
- (void)redactTextViewIfNeeded:(UITextView *)textView;
- (void)redactTextFieldIfNeeded:(UITextField *)textField;
- (void)redactAvatarIfNeeded:(UIImageView *)imageView;
- (void)installGesturesOnWindow:(UIWindow *)window;
- (NSString *)redactedStringFromString:(NSString *)input didChange:(BOOL *)didChange;
- (NSAttributedString *)redactedAttributedStringFrom:(NSAttributedString *)input didChange:(BOOL *)didChange;
@end

#pragma mark - VSOverlayWindow Implementation

@implementation VSOverlayWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.manualPickerView && !self.manualPickerView.hidden) {
        if (self.interactivePillView && !self.interactivePillView.hidden) {
            CGPoint pillPt = [self convertPoint:point toView:self.interactivePillView];
            if ([self.interactivePillView pointInside:pillPt withEvent:event]) {
                return [self.interactivePillView hitTest:pillPt withEvent:event];
            }
        }
        return self.manualPickerView;
    }

    if (self.interactivePillView && !self.interactivePillView.hidden) {
        CGPoint pillPt = [self convertPoint:point toView:self.interactivePillView];
        if ([self.interactivePillView pointInside:pillPt withEvent:event]) {
            return [self.interactivePillView hitTest:pillPt withEvent:event];
        }
    }
    return nil;
}

@end

#pragma mark - Helper Functions

static BOOL VSShouldSkipProcess(void) {
    static BOOL checked = NO;
    static BOOL skip = NO;
    if (!checked) {
        checked = YES;
        NSString *bundlePath = NSBundle.mainBundle.bundlePath ?: @"";
        NSString *bundleID = NSBundle.mainBundle.bundleIdentifier ?: @"";
        if ([bundlePath hasSuffix:@".appex"] ||
            [bundlePath containsString:@"/PlugIns/"] ||
            [bundleID isEqualToString:@"com.apple.springboard"] ||
            [bundleID length] == 0) {
            skip = YES;
        }
    }
    return skip;
}

static BOOL VSIsDarkAppearance(UIView *view) {
    if (@available(iOS 13.0, *)) {
        return view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    }
    return NO;
}

static UIColor *VSSolidShieldColor(UIView *hostView) {
    if (VSIsDarkAppearance(hostView)) {
        return [UIColor colorWithRed:0.16 green:0.18 blue:0.22 alpha:1.0];
    }
    return [UIColor colorWithRed:0.88 green:0.92 blue:0.96 alpha:1.0];
}

static UIColor *VSSolidShieldTextColor(UIView *hostView) {
    if (VSIsDarkAppearance(hostView)) {
        return [UIColor colorWithRed:0.65 green:0.78 blue:0.92 alpha:1.0];
    }
    return [UIColor colorWithRed:0.20 green:0.35 blue:0.52 alpha:1.0];
}

static BOOL VSViewBelongsToHUD(UIView *view) {
    if (!view) return NO;
    if ([view.window isKindOfClass:[VSOverlayWindow class]]) return YES;
    return NO;
}

static UIWindow *VSActiveAppWindow(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene.activationState != UISceneActivationStateForegroundActive) continue;
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (![w isKindOfClass:[VSOverlayWindow class]] && !w.hidden && w.isKeyWindow) {
                    return w;
                }
            }
            for (UIWindow *w in ws.windows) {
                if (![w isKindOfClass:[VSOverlayWindow class]] && !w.hidden && w.alpha > 0.01) {
                    return w;
                }
            }
        }
    }
    return nil;
}

static UIWindowScene *VSActiveWindowScene(void) {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive &&
                [scene isKindOfClass:[UIWindowScene class]]) {
                return (UIWindowScene *)scene;
            }
        }
    }
    return nil;
}

static UIView *VSFindSecureContainerInTextField(UITextField *tf) {
    for (UIView *sub in tf.subviews) {
        NSString *clsName = NSStringFromClass([sub class]);
        if ([clsName containsString:@"Canvas"] || [clsName containsString:@"Layout"]) {
            return sub;
        }
    }
    return tf.subviews.firstObject;
}

#pragma mark - VSPrivacyManager Implementation

@implementation VSPrivacyManager

+ (instancetype)shared {
    static VSPrivacyManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [VSPrivacyManager new];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _enabled = NO;
        _manualPickMode = NO;
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        if ([ud objectForKey:kVSMaskAvatarsDefaultsKey] == nil) {
            _maskAvatars = YES;
        } else {
            _maskAvatars = [ud boolForKey:kVSMaskAvatarsDefaultsKey];
        }
        NSArray *savedKws = [ud stringArrayForKey:kVSCustomKeywordsDefaultsKey];
        _customKeywords = savedKws ? [savedKws mutableCopy] : [NSMutableArray array];
        _trackedTextViews = [NSHashTable weakObjectsHashTable];
        _activeShieldViews = [NSHashTable weakObjectsHashTable];
    }
    return self;
}

- (NSArray<VSRedactionRule *> *)allRules {
    NSMutableArray<VSRedactionRule *> *all = [VSBuiltInRules() mutableCopy];
    for (NSString *kw in self.customKeywords) {
        NSString *trimmed = [kw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length == 0) continue;
        NSString *escaped = [NSRegularExpression escapedPatternForString:trimmed];
        NSError *err = nil;
        NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:escaped
                                                                            options:NSRegularExpressionCaseInsensitive
                                                                              error:&err];
        if (rx && !err) {
            VSRedactionRule *r = [VSRedactionRule new];
            r.regex = rx;
            r.replacement = @"「隐私已隐藏」";
            [all addObject:r];
        }
    }
    return all;
}

- (NSString *)redactedStringFromString:(NSString *)input didChange:(BOOL *)didChange {
    if (didChange) *didChange = NO;
    if (!input || input.length == 0) return input;

    NSMutableString *working = [input mutableCopy];
    BOOL changed = NO;

    for (VSRedactionRule *rule in [self allRules]) {
        NSArray<NSTextCheckingResult *> *matches = [rule.regex matchesInString:working
                                                                       options:0
                                                                         range:NSMakeRange(0, working.length)];
        if (matches.count == 0) continue;
        changed = YES;
        for (NSInteger i = (NSInteger)matches.count - 1; i >= 0; i--) {
            [working replaceCharactersInRange:matches[i].range withString:rule.replacement];
        }
    }

    if (didChange) *didChange = changed;
    return changed ? [working copy] : input;
}

- (NSAttributedString *)redactedAttributedStringFrom:(NSAttributedString *)input didChange:(BOOL *)didChange {
    if (didChange) *didChange = NO;
    if (!input || input.length == 0) return input;

    NSMutableAttributedString *working = [input mutableCopy];
    BOOL changed = NO;

    for (VSRedactionRule *rule in [self allRules]) {
        NSString *plain = working.string;
        NSArray<NSTextCheckingResult *> *matches = [rule.regex matchesInString:plain
                                                                       options:0
                                                                         range:NSMakeRange(0, plain.length)];
        if (matches.count == 0) continue;
        changed = YES;
        for (NSInteger i = (NSInteger)matches.count - 1; i >= 0; i--) {
            [working replaceCharactersInRange:matches[i].range withString:rule.replacement];
        }
    }

    if (didChange) *didChange = changed;
    return changed ? [working copy] : input;
}

#pragma mark - Text Redaction & Restore

- (void)redactLabelIfNeeded:(UILabel *)label {
    if (!_enabled || !label || VSViewBelongsToHUD(label) || sVSApplyingMutation) return;
    if (label.tag == kVSAvatarShieldTag || label.tag == kVSAutoShieldTag || label.tag == kVSManualShieldTag) return;

    NSAttributedString *origAttr = objc_getAssociatedObject(label, kVSOriginalAttrTextKey);
    NSString *origText = objc_getAssociatedObject(label, kVSOriginalTextKey);
    NSNumber *usedAttrNum = objc_getAssociatedObject(label, kVSUsedAttrKey);

    if (!origAttr && !origText) {
        if (label.attributedText.length > 0) {
            origAttr = [label.attributedText copy];
            objc_setAssociatedObject(label, kVSOriginalAttrTextKey, origAttr, OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(label, kVSUsedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            usedAttrNum = @YES;
        } else if (label.text.length > 0) {
            origText = [label.text copy];
            objc_setAssociatedObject(label, kVSOriginalTextKey, origText, OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(label, kVSUsedAttrKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            usedAttrNum = @NO;
        }
    }

    BOOL changed = NO;
    sVSApplyingMutation = YES;
    if (usedAttrNum.boolValue && origAttr) {
        NSAttributedString *redacted = [self redactedAttributedStringFrom:origAttr didChange:&changed];
        if (changed) {
            label.attributedText = redacted;
            [self.trackedTextViews addObject:label];
        }
    } else if (origText) {
        NSString *redacted = [self redactedStringFromString:origText didChange:&changed];
        if (changed) {
            label.text = redacted;
            [self.trackedTextViews addObject:label];
        }
    }
    sVSApplyingMutation = NO;
}

- (void)redactTextViewIfNeeded:(UITextView *)textView {
    if (!_enabled || !textView || VSViewBelongsToHUD(textView) || sVSApplyingMutation) return;
    if (textView.isFirstResponder) return;

    NSAttributedString *origAttr = objc_getAssociatedObject(textView, kVSOriginalAttrTextKey);
    NSString *origText = objc_getAssociatedObject(textView, kVSOriginalTextKey);
    NSNumber *usedAttrNum = objc_getAssociatedObject(textView, kVSUsedAttrKey);

    if (!origAttr && !origText) {
        if (textView.attributedText.length > 0) {
            origAttr = [textView.attributedText copy];
            objc_setAssociatedObject(textView, kVSOriginalAttrTextKey, origAttr, OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(textView, kVSUsedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            usedAttrNum = @YES;
        } else if (textView.text.length > 0) {
            origText = [textView.text copy];
            objc_setAssociatedObject(textView, kVSOriginalTextKey, origText, OBJC_ASSOCIATION_COPY_NONATOMIC);
            objc_setAssociatedObject(textView, kVSUsedAttrKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            usedAttrNum = @NO;
        }
    }

    BOOL changed = NO;
    sVSApplyingMutation = YES;
    if (usedAttrNum.boolValue && origAttr) {
        NSAttributedString *redacted = [self redactedAttributedStringFrom:origAttr didChange:&changed];
        if (changed) {
            textView.attributedText = redacted;
            [self.trackedTextViews addObject:textView];
        }
    } else if (origText) {
        NSString *redacted = [self redactedStringFromString:origText didChange:&changed];
        if (changed) {
            textView.text = redacted;
            [self.trackedTextViews addObject:textView];
        }
    }
    sVSApplyingMutation = NO;
}

- (void)redactTextFieldIfNeeded:(UITextField *)textField {
    if (!_enabled || !textField || VSViewBelongsToHUD(textField) || sVSApplyingMutation) return;
    if (textField.isFirstResponder || textField.secureTextEntry) return;

    NSString *origText = objc_getAssociatedObject(textField, kVSOriginalTextKey);
    if (!origText && textField.text.length > 0) {
        origText = [textField.text copy];
        objc_setAssociatedObject(textField, kVSOriginalTextKey, origText, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }

    if (origText.length > 0) {
        BOOL changed = NO;
        NSString *redacted = [self redactedStringFromString:origText didChange:&changed];
        if (changed) {
            sVSApplyingMutation = YES;
            textField.text = redacted;
            sVSApplyingMutation = NO;
            [self.trackedTextViews addObject:textField];
        }
    }
}

#pragma mark - Avatar & Custom View Shielding

- (BOOL)looksLikeAvatarImageView:(UIImageView *)iv {
    if (!iv || iv.hidden || iv.alpha < 0.05 || !iv.image || VSViewBelongsToHUD(iv)) return NO;
    CGRect b = iv.bounds;
    CGFloat w = b.size.width;
    CGFloat h = b.size.height;
    if (w < 26.0 || w > 96.0 || h < 26.0 || h > 96.0) return NO;
    if (fabs(w - h) > MAX(w, h) * 0.22) return NO;

    NSString *clsName = NSStringFromClass([iv class]).lowercaseString;
    if ([clsName containsString:@"avatar"] ||
        [clsName containsString:@"head"] ||
        [clsName containsString:@"portrait"] ||
        [clsName containsString:@"profile"]) {
        return YES;
    }

    if (iv.layer.cornerRadius >= 3.5 || iv.layer.mask != nil) {
        return YES;
    }
    if (iv.superview && (iv.superview.layer.cornerRadius >= 3.5 || iv.superview.layer.mask != nil)) {
        CGSize sb = iv.superview.bounds.size;
        if (fabs(sb.width - w) <= 6.0 && fabs(sb.height - h) <= 6.0) {
            return YES;
        }
    }
    return NO;
}

- (void)redactAvatarIfNeeded:(UIImageView *)imageView {
    if (!_enabled || !_maskAvatars || !imageView) return;
    if (![self looksLikeAvatarImageView:imageView]) return;
    if ([imageView viewWithTag:kVSAvatarShieldTag]) return;

    UIView *shield = [[UIView alloc] initWithFrame:imageView.bounds];
    shield.tag = kVSAvatarShieldTag;
    shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shield.backgroundColor = VSSolidShieldColor(imageView);
    shield.userInteractionEnabled = NO;
    shield.clipsToBounds = YES;

    CGFloat cr = imageView.layer.cornerRadius;
    if (cr <= 0.1 && imageView.superview) {
        cr = imageView.superview.layer.cornerRadius;
    }
    if (cr <= 0.1) {
        cr = MIN(imageView.bounds.size.width, imageView.bounds.size.height) * 0.22;
    }
    shield.layer.cornerRadius = cr;

    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:MIN(imageView.bounds.size.width * 0.44, 24.0)
                                                                                          weight:UIImageSymbolWeightMedium];
        UIImage *personImg = [UIImage systemImageNamed:@"person.fill" withConfiguration:cfg];
        UIImageView *icon = [[UIImageView alloc] initWithImage:personImg];
        icon.tintColor = VSSolidShieldTextColor(imageView);
        icon.contentMode = UIViewContentModeCenter;
        icon.frame = shield.bounds;
        icon.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [shield addSubview:icon];
    }

    [imageView addSubview:shield];
    [self.activeShieldViews addObject:shield];
}

- (void)addOpaqueCapsuleShieldToView:(UIView *)target tag:(NSInteger)tag labelText:(NSString *)title {
    if (!target || [target viewWithTag:tag]) return;
    CGRect b = target.bounds;
    if (b.size.width < 12.0 || b.size.height < 12.0) return;

    UIView *shield = [[UIView alloc] initWithFrame:b];
    shield.tag = tag;
    shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shield.backgroundColor = VSSolidShieldColor(target);
    shield.layer.cornerRadius = MIN(10.0, MIN(b.size.width, b.size.height) * 0.25);
    shield.clipsToBounds = YES;
    shield.userInteractionEnabled = (tag == kVSManualShieldTag);

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectInset(shield.bounds, 4, 2)];
    lbl.tag = tag;
    lbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    lbl.text = title;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.font = [UIFont systemFontOfSize:MAX(10.0, MIN(13.0, b.size.height * 0.45)) weight:UIFontWeightMedium];
    lbl.textColor = VSSolidShieldTextColor(target);
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.6;
    [shield addSubview:lbl];

    if (tag == kVSManualShieldTag) {
        UITapGestureRecognizer *unmaskTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleManualShieldTap:)];
        [shield addGestureRecognizer:unmaskTap];
    }

    [target addSubview:shield];
    [self.activeShieldViews addObject:shield];
}

- (void)handleManualShieldTap:(UITapGestureRecognizer *)gr {
    if (!self.manualPickMode) return;
    UIView *shield = gr.view;
    [shield removeFromSuperview];
    [self.activeShieldViews removeObject:shield];
    [self triggerLightHaptic];
}

- (void)redactCustomViewIfNeeded:(UIView *)view {
    if (!_enabled || !view || view.hidden || view.alpha < 0.05 || VSViewBelongsToHUD(view)) return;
    if ([view isKindOfClass:[UILabel class]] ||
        [view isKindOfClass:[UITextView class]] ||
        [view isKindOfClass:[UITextField class]] ||
        [view isKindOfClass:[UIImageView class]]) {
        return;
    }
    if (view.tag == kVSAvatarShieldTag || view.tag == kVSAutoShieldTag || view.tag == kVSManualShieldTag) return;

    CGRect b = view.bounds;
    if (b.size.width < 20.0 || b.size.height < 14.0 || b.size.height > 260.0) return;
    if (view.subviews.count > 2) return;

    NSString *candidate = nil;
    SEL textSel = @selector(text);
    if ([view respondsToSelector:textSel]) {
        IMP imp = [view methodForSelector:textSel];
        if (imp) {
            id (*getter)(id, SEL) = (id (*)(id, SEL))imp;
            id val = getter(view, textSel);
            if ([val isKindOfClass:[NSString class]]) {
                candidate = (NSString *)val;
            }
        }
    }
    if (candidate.length == 0 && view.accessibilityLabel.length > 0) {
        candidate = view.accessibilityLabel;
    }
    if (candidate.length == 0) return;

    BOOL matched = NO;
    [self redactedStringFromString:candidate didChange:&matched];
    if (matched) {
        [self addOpaqueCapsuleShieldToView:view tag:kVSAutoShieldTag labelText:@"「隐私已遮挡」"];
    }
}

#pragma mark - Full Hierarchy Scan & Restore

- (void)scanViewHierarchy:(UIView *)root {
    if (!root || VSViewBelongsToHUD(root)) return;
    if (root.tag == kVSAvatarShieldTag || root.tag == kVSAutoShieldTag || root.tag == kVSManualShieldTag) return;

    if ([root isKindOfClass:[UILabel class]]) {
        [self redactLabelIfNeeded:(UILabel *)root];
    } else if ([root isKindOfClass:[UITextView class]]) {
        [self redactTextViewIfNeeded:(UITextView *)root];
    } else if ([root isKindOfClass:[UITextField class]]) {
        [self redactTextFieldIfNeeded:(UITextField *)root];
    } else if ([root isKindOfClass:[UIImageView class]]) {
        [self redactAvatarIfNeeded:(UIImageView *)root];
    } else {
        [self redactCustomViewIfNeeded:root];
    }

    NSArray<UIView *> *children = [root.subviews copy];
    for (UIView *sub in children) {
        [self scanViewHierarchy:sub];
    }
}

- (void)rescanAllAppWindows {
    if (!_enabled) return;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (![w isKindOfClass:[VSOverlayWindow class]] && !w.hidden) {
                    [self scanViewHierarchy:w];
                }
            }
        }
    }
}

- (void)removeShieldsWithTag:(NSInteger)tagFilter {
    NSArray<UIView *> *shields = [self.activeShieldViews allObjects];
    for (UIView *shield in shields) {
        if (tagFilter == 0 || shield.tag == tagFilter) {
            [shield removeFromSuperview];
            [self.activeShieldViews removeObject:shield];
        }
    }
}

- (void)restoreAllRedactions {
    sVSApplyingMutation = YES;
    NSArray<UIView *> *views = [self.trackedTextViews allObjects];
    for (UIView *v in views) {
        NSAttributedString *origAttr = objc_getAssociatedObject(v, kVSOriginalAttrTextKey);
        NSString *origText = objc_getAssociatedObject(v, kVSOriginalTextKey);
        NSNumber *usedAttrNum = objc_getAssociatedObject(v, kVSUsedAttrKey);

        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)v;
            if (usedAttrNum.boolValue && origAttr) {
                lbl.attributedText = origAttr;
            } else if (origText) {
                lbl.text = origText;
            }
        } else if ([v isKindOfClass:[UITextView class]]) {
            UITextView *tv = (UITextView *)v;
            if (usedAttrNum.boolValue && origAttr) {
                tv.attributedText = origAttr;
            } else if (origText) {
                tv.text = origText;
            }
        } else if ([v isKindOfClass:[UITextField class]]) {
            UITextField *tf = (UITextField *)v;
            if (origText) {
                tf.text = origText;
            }
        }

        objc_setAssociatedObject(v, kVSOriginalAttrTextKey, nil, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(v, kVSOriginalTextKey, nil, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(v, kVSUsedAttrKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    [self.trackedTextViews removeAllObjects];
    sVSApplyingMutation = NO;

    [self removeShieldsWithTag:0];
}

#pragma mark - Mode Toggle & Haptics

- (void)triggerLightHaptic {
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen prepare];
    [gen impactOccurred];
}

- (void)togglePrivacyMode {
    [self setPrivacyEnabled:!_enabled];
}

- (void)setPrivacyEnabled:(BOOL)enabled {
    if (_enabled == enabled) return;
    _enabled = enabled;
    [self triggerLightHaptic];

    if (_enabled) {
        [self showHUD];
        [self rescanAllAppWindows];
    } else {
        self.manualPickMode = NO;
        [self hideHUD];
        [self restoreAllRedactions];
    }
}

#pragma mark - Floating Screenshot-Invisible HUD

- (UIButton *)makePillButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    btn.layer.cornerRadius = 12.0;
    btn.contentEdgeInsets = UIEdgeInsetsMake(5, 9, 5, 9);
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)updateHUDButtonStates {
    UIColor *activeBlue = [UIColor colorWithRed:0.22 green:0.66 blue:0.98 alpha:0.95];
    UIColor *inactiveBg = [UIColor colorWithWhite:1.0 alpha:0.12];

    self.avatarBtn.backgroundColor = self.maskAvatars ? activeBlue : inactiveBg;
    self.pickBtn.backgroundColor   = self.manualPickMode ? activeBlue : inactiveBg;
    [self.pickBtn setTitle:(self.manualPickMode ? @"点选✓" : @"补遮") forState:UIControlStateNormal];

    self.manualPickerOverlay.hidden = !self.manualPickMode;
}

- (void)ensureOverlayWindow {
    if (self.overlayWindow) return;
    UIWindowScene *scene = VSActiveWindowScene();
    if (!scene) return;

    VSOverlayWindow *win = [[VSOverlayWindow alloc] initWithWindowScene:scene];
    win.windowLevel = UIWindowLevelAlert + 50.0;
    win.backgroundColor = [UIColor clearColor];
    win.hidden = YES;

    UIViewController *rootVC = [UIViewController new];
    rootVC.view.backgroundColor = [UIColor clearColor];
    win.rootViewController = rootVC;

    UIView *picker = [[UIView alloc] initWithFrame:win.bounds];
    picker.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    picker.backgroundColor = [UIColor colorWithRed:0.15 green:0.55 blue:0.95 alpha:0.06];
    picker.hidden = YES;
    UITapGestureRecognizer *pickTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleManualPickTap:)];
    [picker addGestureRecognizer:pickTap];
    [rootVC.view addSubview:picker];
    self.manualPickerOverlay = picker;
    win.manualPickerView = picker;

    UITextField *secureHost = [[UITextField alloc] initWithFrame:win.bounds];
    secureHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    secureHost.secureTextEntry = YES;
    secureHost.userInteractionEnabled = YES;
    secureHost.backgroundColor = [UIColor clearColor];
    [rootVC.view addSubview:secureHost];
    [secureHost layoutIfNeeded];

    UIView *secureCanvas = VSFindSecureContainerInTextField(secureHost);
    UIView *hudParent = secureCanvas ?: rootVC.view;
    hudParent.userInteractionEnabled = YES;

    CGFloat pillW = 286.0;
    CGFloat pillH = 38.0;
    CGFloat topY = 62.0;
    if (win.safeAreaInsets.top > 20.0) {
        topY = win.safeAreaInsets.top + 8.0;
    }

    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake((win.bounds.size.width - pillW) * 0.5, topY, pillW, pillH)];
    pill.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.88];
    pill.layer.cornerRadius = pillH * 0.5;
    pill.layer.borderWidth = 0.8;
    pill.layer.borderColor = [UIColor colorWithRed:0.45 green:0.78 blue:1.0 alpha:0.35].CGColor;
    pill.layer.shadowColor = [UIColor blackColor].CGColor;
    pill.layer.shadowOpacity = 0.28;
    pill.layer.shadowRadius = 10.0;
    pill.layer.shadowOffset = CGSizeMake(0, 4);

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleHUDPan:)];
    [pill addGestureRecognizer:pan];

    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectInset(pill.bounds, 10, 4)];
    stack.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.distribution = UIStackViewDistributionEqualSpacing;
    stack.spacing = 6.0;

    UILabel *badge = [UILabel new];
    badge.text = @"🔒隐私";
    badge.textColor = [UIColor colorWithRed:0.65 green:0.86 blue:1.0 alpha:1.0];
    badge.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightBold];

    self.avatarBtn = [self makePillButtonWithTitle:@"头像" action:@selector(onTapAvatarToggle)];
    self.pickBtn   = [self makePillButtonWithTitle:@"补遮" action:@selector(onTapPickToggle)];
    UIButton *kwBtn   = [self makePillButtonWithTitle:@"+词" action:@selector(onTapKeywords)];
    UIButton *exitBtn = [self makePillButtonWithTitle:@"还原" action:@selector(onTapRestore)];
    exitBtn.backgroundColor = [UIColor colorWithRed:0.86 green:0.26 blue:0.28 alpha:0.9];

    [stack addArrangedSubview:badge];
    [stack addArrangedSubview:self.avatarBtn];
    [stack addArrangedSubview:self.pickBtn];
    [stack addArrangedSubview:kwBtn];
    [stack addArrangedSubview:exitBtn];
    [pill addSubview:stack];

    [hudParent addSubview:pill];
    self.hudPill = pill;
    win.interactivePillView = pill;
    self.overlayWindow = win;
    [self updateHUDButtonStates];
}

- (void)showHUD {
    [self ensureOverlayWindow];
    self.overlayWindow.hidden = NO;
    self.hudPill.hidden = NO;
    [self updateHUDButtonStates];
}

- (void)hideHUD {
    self.manualPickerOverlay.hidden = YES;
    self.hudPill.hidden = YES;
    self.overlayWindow.hidden = YES;
}

- (void)handleHUDPan:(UIPanGestureRecognizer *)pan {
    UIView *pill = pan.view;
    CGPoint delta = [pan translationInView:pill.superview];
    CGPoint next = CGPointMake(pill.center.x + delta.x, pill.center.y + delta.y);
    CGRect bounds = self.overlayWindow.bounds;
    CGFloat halfW = pill.bounds.size.width * 0.5 + 8.0;
    CGFloat halfH = pill.bounds.size.height * 0.5 + 8.0;
    next.x = MAX(halfW, MIN(bounds.size.width - halfW, next.x));
    next.y = MAX(halfH + 24.0, MIN(bounds.size.height - halfH - 20.0, next.y));
    pill.center = next;
    [pan setTranslation:CGPointZero inView:pill.superview];
}

- (void)onTapAvatarToggle {
    self.maskAvatars = !self.maskAvatars;
    [NSUserDefaults.standardUserDefaults setBool:self.maskAvatars forKey:kVSMaskAvatarsDefaultsKey];
    [self triggerLightHaptic];
    [self updateHUDButtonStates];

    if (self.maskAvatars) {
        [self rescanAllAppWindows];
    } else {
        [self removeShieldsWithTag:kVSAvatarShieldTag];
    }
}

- (void)onTapPickToggle {
    self.manualPickMode = !self.manualPickMode;
    [self triggerLightHaptic];
    [self updateHUDButtonStates];
}

- (void)onTapRestore {
    [self setPrivacyEnabled:NO];
}

- (void)onTapKeywords {
    UIWindow *appWin = VSActiveAppWindow();
    UIViewController *presenter = appWin.rootViewController;
    while (presenter.presentedViewController) {
        presenter = presenter.presentedViewController;
    }
    if (!presenter) return;

    NSString *current = self.customKeywords.count > 0
        ? [self.customKeywords componentsJoinedByString:@"、"]
        : @"暂无";

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"自定义隐藏关键词"
                                                                   message:[NSString stringWithFormat:@"当前已添加：%@\n输入要隐藏的姓名、微信号或词条（可用逗号分隔）", current]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"例如：张三, wxid_xxx";
    }];

    [alert addAction:[UIAlertAction actionWithTitle:@"添加并立即遮挡" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *raw = alert.textFields.firstObject.text ?: @"";
        NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@",，、\n"];
        for (NSString *part in [raw componentsSeparatedByCharactersInSet:seps]) {
            NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length > 0 && ![self.customKeywords containsObject:trimmed]) {
                [self.customKeywords addObject:trimmed];
            }
        }
        [NSUserDefaults.standardUserDefaults setObject:self.customKeywords forKey:kVSCustomKeywordsDefaultsKey];
        [self rescanAllAppWindows];
    }]];

    if (self.customKeywords.count > 0) {
        [alert addAction:[UIAlertAction actionWithTitle:@"清空自定义词" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [self.customKeywords removeAllObjects];
            [NSUserDefaults.standardUserDefaults removeObjectForKey:kVSCustomKeywordsDefaultsKey];
            [self restoreAllRedactions];
            [self rescanAllAppWindows];
        }]];
    }

    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)handleManualPickTap:(UITapGestureRecognizer *)gr {
    UIWindow *appWin = VSActiveAppWindow();
    if (!appWin) return;

    CGPoint ptInOverlay = [gr locationInView:self.overlayWindow];
    CGPoint ptInApp = [self.overlayWindow convertPoint:ptInOverlay toView:appWin];

    UIView *hit = [appWin hitTest:ptInApp withEvent:nil];
    if (!hit || hit == appWin) return;

    if (hit.tag == kVSManualShieldTag) {
        UIView *shield = [hit isKindOfClass:[UILabel class]] ? hit.superview : hit;
        [shield removeFromSuperview];
        [self.activeShieldViews removeObject:shield];
        [self triggerLightHaptic];
        return;
    }

    CGRect screenBounds = appWin.bounds;
    if (hit.bounds.size.height > screenBounds.size.height * 0.72 &&
        hit.bounds.size.width  > screenBounds.size.width  * 0.85) {
        return;
    }

    [self addOpaqueCapsuleShieldToView:hit tag:kVSManualShieldTag labelText:@"已遮挡"];
    [self triggerLightHaptic];
}

#pragma mark - Trigger Gestures

- (void)installGesturesOnWindow:(UIWindow *)window {
    if (!window || [window isKindOfClass:[VSOverlayWindow class]]) return;
    if ([objc_getAssociatedObject(window, kVSGesturesInstalledKey) boolValue]) return;
    objc_setAssociatedObject(window, kVSGesturesInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UITapGestureRecognizer *tripleDoubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTriggerGesture:)];
    tripleDoubleTap.numberOfTouchesRequired = 3;
    tripleDoubleTap.numberOfTapsRequired = 2;
    tripleDoubleTap.cancelsTouchesInView = NO;
    tripleDoubleTap.delaysTouchesBegan = NO;
    tripleDoubleTap.delegate = self;
    [window addGestureRecognizer:tripleDoubleTap];

    UILongPressGestureRecognizer *topHold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleTopHoldGesture:)];
    topHold.minimumPressDuration = 0.55;
    topHold.cancelsTouchesInView = NO;
    topHold.delaysTouchesBegan = NO;
    topHold.delegate = self;
    topHold.name = @"VeilShotTopHold";
    [window addGestureRecognizer:topHold];
}

- (void)handleTriggerGesture:(UIGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateRecognized) {
        [self togglePrivacyMode];
    }
}

- (void)handleTopHoldGesture:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        [self togglePrivacyMode];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gr {
    if ([gr.name isEqualToString:@"VeilShotTopHold"]) {
        CGPoint loc = [gr locationInView:gr.view];
        return loc.y <= 64.0;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g1 shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)g2 {
    return YES;
}

@end

#pragma mark - Logos Hooks

%hook UIWindow

- (void)makeKeyAndVisible {
    %orig;
    if (!VSShouldSkipProcess()) {
        [[VSPrivacyManager shared] installGesturesOnWindow:self];
    }
}

- (void)becomeKeyWindow {
    %orig;
    if (!VSShouldSkipProcess()) {
        [[VSPrivacyManager shared] installGesturesOnWindow:self];
    }
}

%end

%hook UILabel

- (void)setText:(NSString *)text {
    if (VSShouldSkipProcess() || sVSApplyingMutation || ![VSPrivacyManager shared].enabled || VSViewBelongsToHUD(self)) {
        %orig;
        return;
    }
    objc_setAssociatedObject(self, kVSOriginalTextKey, [text copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self, kVSOriginalAttrTextKey, nil, OBJC_ASSOCIATION_ASSIGN);
    objc_setAssociatedObject(self, kVSUsedAttrKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL changed = NO;
    NSString *redacted = [[VSPrivacyManager shared] redactedStringFromString:text didChange:&changed];
    if (changed) {
        [[VSPrivacyManager shared].trackedTextViews addObject:self];
        %orig(redacted);
    } else {
        %orig(text);
    }
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
    if (VSShouldSkipProcess() || sVSApplyingMutation || ![VSPrivacyManager shared].enabled || VSViewBelongsToHUD(self)) {
        %orig;
        return;
    }
    objc_setAssociatedObject(self, kVSOriginalAttrTextKey, [attributedText copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self, kVSOriginalTextKey, nil, OBJC_ASSOCIATION_ASSIGN);
    objc_setAssociatedObject(self, kVSUsedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL changed = NO;
    NSAttributedString *redacted = [[VSPrivacyManager shared] redactedAttributedStringFrom:attributedText didChange:&changed];
    if (changed) {
        [[VSPrivacyManager shared].trackedTextViews addObject:self];
        %orig(redacted);
    } else {
        %orig(attributedText);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (!VSShouldSkipProcess() && self.window && [VSPrivacyManager shared].enabled) {
        [[VSPrivacyManager shared] redactLabelIfNeeded:self];
    }
}

%end

%hook UITextView

- (void)setText:(NSString *)text {
    if (VSShouldSkipProcess() || sVSApplyingMutation || ![VSPrivacyManager shared].enabled || self.isFirstResponder || VSViewBelongsToHUD(self)) {
        %orig;
        return;
    }
    objc_setAssociatedObject(self, kVSOriginalTextKey, [text copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self, kVSUsedAttrKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL changed = NO;
    NSString *redacted = [[VSPrivacyManager shared] redactedStringFromString:text didChange:&changed];
    if (changed) {
        [[VSPrivacyManager shared].trackedTextViews addObject:self];
        %orig(redacted);
    } else {
        %orig(text);
    }
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
    if (VSShouldSkipProcess() || sVSApplyingMutation || ![VSPrivacyManager shared].enabled || self.isFirstResponder || VSViewBelongsToHUD(self)) {
        %orig;
        return;
    }
    objc_setAssociatedObject(self, kVSOriginalAttrTextKey, [attributedText copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(self, kVSUsedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    BOOL changed = NO;
    NSAttributedString *redacted = [[VSPrivacyManager shared] redactedAttributedStringFrom:attributedText didChange:&changed];
    if (changed) {
        [[VSPrivacyManager shared].trackedTextViews addObject:self];
        %orig(redacted);
    } else {
        %orig(attributedText);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (!VSShouldSkipProcess() && self.window && [VSPrivacyManager shared].enabled) {
        [[VSPrivacyManager shared] redactTextViewIfNeeded:self];
    }
}

%end

%hook UIImageView

- (void)setImage:(UIImage *)image {
    %orig;
    if (!VSShouldSkipProcess() && image && self.window && [VSPrivacyManager shared].enabled && [VSPrivacyManager shared].maskAvatars) {
        __weak UIImageView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf) {
                [[VSPrivacyManager shared] redactAvatarIfNeeded:weakSelf];
            }
        });
    }
}

- (void)didMoveToWindow {
    %orig;
    if (!VSShouldSkipProcess() && self.window && [VSPrivacyManager shared].enabled && [VSPrivacyManager shared].maskAvatars) {
        __weak UIImageView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf) {
                [[VSPrivacyManager shared] redactAvatarIfNeeded:weakSelf];
            }
        });
    }
}

%end
