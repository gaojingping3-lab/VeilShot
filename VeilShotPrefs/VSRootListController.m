#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

static CFStringRef const kVSPrefsDomain = CFSTR("com.veilshot.privacy.prefs");
static CFStringRef const kVSPrefsNotify = CFSTR("com.veilshot.privacy.prefs/ReloadPrefs");

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
@end

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)reloadSpecifiers;
@end

@interface VSRootListController : PSListController
@property (nonatomic, strong) NSArray *vsSpecifiers;
@end

@implementation VSRootListController

- (NSArray *)specifiers {
    if (!self.vsSpecifiers) {
        self.vsSpecifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return self.vsSpecifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return [specifier propertyForKey:@"default"];
    id val = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, kVSPrefsDomain);
    if (!val) {
        val = [specifier propertyForKey:@"default"];
    }
    return val;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, kVSPrefsDomain);
    CFPreferencesAppSynchronize(kVSPrefsDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         kVSPrefsNotify,
                                         NULL,
                                         NULL,
                                         true);
}

- (void)resetDefaults {
    NSArray<NSString *> *keys = @[
        @"enabled", @"showFloatingBall", @"tripleTapEnabled",
        @"maskPhone", @"maskAmount", @"maskIdOrder",
        @"maskEmailIP", @"maskAddress", @"maskAvatars",
        @"customKeywords"
    ];
    for (NSString *k in keys) {
        CFPreferencesSetAppValue((__bridge CFStringRef)k, NULL, kVSPrefsDomain);
    }
    CFPreferencesAppSynchronize(kVSPrefsDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         kVSPrefsNotify,
                                         NULL,
                                         NULL,
                                         true);
    self.vsSpecifiers = nil;
    [self reloadSpecifiers];
}

@end
