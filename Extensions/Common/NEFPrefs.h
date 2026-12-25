#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * Shared preference domain read by sandboxed .appex extensions via
 * com.apple.security.temporary-exception.shared-preference.read-only (app.nefquicklook)
 * and written by the non-sandboxed HostApp. Works identically on ad-hoc signed and
 * Developer ID builds on macOS 13-15/26 with zero TCC Group Container prompts.
 */
extern NSString * const kNEFSharedPrefsDomain;
extern NSString * const kNEFPrefThumbnailBadgeEnabled;
extern NSString * const kNEFPrefRemoteVolumeFastMode;

/** Returns YES if Finder thumbnail format micro-badges (HE* / HLG / NEFX / NEF) are enabled (default: NO). */
BOOL NEFPrefsThumbnailBadgeEnabled(void);
void NEFPrefsSetThumbnailBadgeEnabled(BOOL enabled);

/** Returns YES if high-latency volume (NAS / SMB / remote) low-bandwidth streaming is enabled (default: YES). */
BOOL NEFPrefsRemoteVolumeFastMode(void);
void NEFPrefsSetRemoteVolumeFastMode(BOOL enabled);

NS_ASSUME_NONNULL_END
