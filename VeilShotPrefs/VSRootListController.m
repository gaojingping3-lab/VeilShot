#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <notify.h>

static CFStringRef const kVSPrefsDomain = CFSTR("com.veilshot.privacy.prefs");
static const char *const kVSPrefsNotifyName = "com.veilshot.privacy.prefs/ReloadPrefs";

@interface VSRootListController : PSListController
@end

@implementation VSRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewWillDisappear:(BOOL)animated {
    [self.view endEditing:YES];
    [super viewWillDisappear:animated];
    CFPreferencesAppSynchronize(kVSPrefsDomain);
    notify_post(kVSPrefsNotifyName);
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) return [specifier propertyForKey:@"default"];
    CFPreferencesAppSynchronize(kVSPrefsDomain);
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
    notify_post(kVSPrefsNotifyName);
}

- (void)resetDefaults {
    NSArray<NSString *> *keys = @[
        @"enabled", @"showFloatingBall", @"showMaskLabels",
        @"maskPhone", @"maskAmount", @"maskIdOrder",
        @"maskEmailIP", @"maskAddress", @"maskAvatars",
        @"customKeywords"
    ];
    [self.view endEditing:YES];
    for (NSString *k in keys) {
        CFPreferencesSetAppValue((__bridge CFStringRef)k, NULL, kVSPrefsDomain);
    }
    CFPreferencesAppSynchronize(kVSPrefsDomain);
    notify_post(kVSPrefsNotifyName);
    _specifiers = nil;
    [self reloadSpecifiers];
}

@end
