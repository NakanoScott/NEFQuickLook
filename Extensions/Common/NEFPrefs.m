#import "NEFPrefs.h"
#import <CoreFoundation/CoreFoundation.h>

NSString * const kNEFSharedPrefsDomain        = @"app.nefquicklook";
NSString * const kNEFPrefThumbnailBadgeEnabled = @"NEFThumbnailBadgeEnabled";
NSString * const kNEFPrefRemoteVolumeFastMode  = @"NEFRemoteVolumeFastMode";

static BOOL NEFPrefsReadBool(NSString *key, BOOL defaultValue) {
    CFStringRef domain = (__bridge CFStringRef)kNEFSharedPrefsDomain;
    CFStringRef cfKey = (__bridge CFStringRef)key;
    CFPreferencesAppSynchronize(domain);
    Boolean exists = false;
    Boolean val = CFPreferencesGetAppBooleanValue(cfKey, domain, &exists);
    return exists ? (val ? YES : NO) : defaultValue;
}

static void NEFPrefsWriteBool(NSString *key, BOOL value) {
    CFStringRef domain = (__bridge CFStringRef)kNEFSharedPrefsDomain;
    CFStringRef cfKey = (__bridge CFStringRef)key;
    CFPreferencesSetAppValue(cfKey, value ? kCFBooleanTrue : kCFBooleanFalse, domain);
    CFPreferencesAppSynchronize(domain);
}

BOOL NEFPrefsThumbnailBadgeEnabled(void) {
    return NEFPrefsReadBool(kNEFPrefThumbnailBadgeEnabled, NO);
}

void NEFPrefsSetThumbnailBadgeEnabled(BOOL enabled) {
    NEFPrefsWriteBool(kNEFPrefThumbnailBadgeEnabled, enabled);
}

BOOL NEFPrefsRemoteVolumeFastMode(void) {
    return NEFPrefsReadBool(kNEFPrefRemoteVolumeFastMode, YES);
}

void NEFPrefsSetRemoteVolumeFastMode(BOOL enabled) {
    NEFPrefsWriteBool(kNEFPrefRemoteVolumeFastMode, enabled);
}
