#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const kNEFThumbnailBundleID;
extern NSString * const kNEFPreviewBundleID;

typedef NS_ENUM(NSInteger, NEFExtState) {
    NEFExtStateNotInstalled = 0,
    NEFExtStateDisabled,
    NEFExtStateEnabled
};

@interface NEFCompetingExtension : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *appName;        /* Parent app display name, e.g. "Camera RawX" */
@property (nonatomic, copy) NSString *executableName; /* Binary name for libproc & pkill */
@property (nonatomic, copy) NSString *appexPath;
@property (nonatomic, assign) BOOL isPreview;         /* YES = preview, NO = thumbnail */
@property (nonatomic, assign) BOOL enabled;
@end

@interface NEFExtensionSnapshot : NSObject
@property (nonatomic, assign) NEFExtState thumbState;
@property (nonatomic, assign) NEFExtState previewState;
@property (nonatomic, copy) NSArray<NEFCompetingExtension *> *competitors;
@property (nonatomic, readonly) BOOL hasCompetitors;
@property (nonatomic, readonly) BOOL anyCompetitorEnabled;
@property (nonatomic, readonly) BOOL anyCompetitorPreviewEnabled;
@property (nonatomic, readonly) NSString *competitorDisplayTitle;
@end

typedef struct {
    double nefExtMemMB;
    double qlServiceMemMB;
    double hostMemMB;
    double competitorMemMB;
    BOOL   nefThumbAlive;
    BOOL   nefPrevAlive;
    BOOL   competitorAlive;
    double sysMemUsedGB;
    double sysMemTotalGB;
    double diskAvailGB;
    double diskTotalGB;
    double qlCacheMB;
} NEFTelemetryData;

double NEFNowMilliseconds(void);

NSString *NEFRunCommand(NSString *launchPath, NSArray<NSString *> *args, int * _Nullable outStatus);

/**
 * Single-pass PlugInKit scan + cached Info.plist inspection.
 * Discovers NEFQuickLook's own extensions AND any third-party Quick Look
 * thumbnail/preview extensions claiming Nikon RAW UTIs (no hardcoded competitor IDs).
 */
NEFExtensionSnapshot *NEFInspectExtensions(void);

/**
 * Pure-C libproc + Mach kernel telemetry (< 0.5 ms, zero subprocess spawn).
 */
NEFTelemetryData NEFCollectTelemetry(NSArray<NEFCompetingExtension *> * _Nullable competitors);

BOOL NEFIsProcessRunningByPathSubstring(const char *needle);

/**
 * Cleanly kills residual extension workers + Quick Look daemons and clears caches.
 */
void NEFRestartQuickLookDaemons(BOOL alsoRestartFinder,
                                NSArray<NEFCompetingExtension *> * _Nullable competitors);

NS_ASSUME_NONNULL_END
