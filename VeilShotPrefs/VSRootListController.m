#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

static CFStringRef const kVSPrefsDomain = CFSTR("com.veilshot.privacy.prefs");
static CFStringRef const kVSPrefsNotify = CFSTR("com.veilshot.privacy.prefs/ReloadPrefs");

@interface VSRootListController : PSListController
@end

@implementation VSRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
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
    _specifiers = nil;
    [self reloadSpecifiers];
}

@end
