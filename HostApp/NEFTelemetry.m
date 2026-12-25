#import "NEFTelemetry.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <libproc.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <sys/sysctl.h>
#import <unistd.h>

NSString * const kNEFThumbnailBundleID = @"app.nefquicklook.thumbnail";
NSString * const kNEFPreviewBundleID   = @"app.nefquicklook.preview";

@implementation NEFCompetingExtension
@end

@implementation NEFExtensionSnapshot

- (BOOL)hasCompetitors {
    return self.competitors.count > 0;
}

- (BOOL)anyCompetitorEnabled {
    for (NEFCompetingExtension *c in self.competitors) {
        if (c.enabled) return YES;
    }
    return NO;
}

- (BOOL)anyCompetitorPreviewEnabled {
    for (NEFCompetingExtension *c in self.competitors) {
        if (c.isPreview && c.enabled) return YES;
    }
    return NO;
}

- (NSString *)competitorDisplayTitle {
    if (self.competitors.count == 0) return @"竞争扩展";
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    for (NEFCompetingExtension *c in self.competitors) {
        if (c.appName.length > 0) [names addObject:c.appName];
    }
    if (names.count == 1) return names.firstObject;
    if (names.count > 1) return [NSString stringWithFormat:@"%lu 个竞争插件", (unsigned long)names.count];
    return @"第三方 RAW 插件";
}

@end

double NEFNowMilliseconds(void) {
    static mach_timebase_info_data_t info;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ mach_timebase_info(&info); });
    return ((double)mach_absolute_time() * (double)info.numer / (double)info.denom) / 1e6;
}

NSString *NEFRunCommand(NSString *launchPath, NSArray<NSString *> *args, int * _Nullable outStatus) {
    @autoreleasepool {
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:launchPath];
        task.arguments = args;

        NSPipe *pipe = [NSPipe pipe];
        task.standardOutput = pipe;
        task.standardError = pipe;

        NSError *err = nil;
        if (![task launchAndReturnError:&err]) {
            [pipe.fileHandleForWriting closeFile];
            [pipe.fileHandleForReading closeFile];
            if (outStatus) *outStatus = -1;
            return err.localizedDescription ?: @"";
        }

        [pipe.fileHandleForWriting closeFile];
        NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
        [pipe.fileHandleForReading closeFile];
        [task waitUntilExit];
        if (outStatus) *outStatus = task.terminationStatus;

        if (data.length == 0) return @"";
        return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    }
}

#pragma mark - Dynamic Competing Quick Look Extension Discovery

@interface NEFAppexPlistInfo : NSObject
@property (nonatomic, assign) BOOL claimsNikonRAW;
@property (nonatomic, assign) BOOL isPreview;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *executableName;
@end

@implementation NEFAppexPlistInfo
@end

static BOOL NEFUTISupportsNikonRAW(NSString *utiStr) {
    if (utiStr.length == 0) return NO;
    if ([utiStr isEqualToString:@"com.nikon.raw-image"] ||
        [utiStr isEqualToString:@"com.nikon.nrw-raw-image"] ||
        [utiStr isEqualToString:@"com.nikon.nefx-raw-image"] ||
        [utiStr isEqualToString:@"public.camera-raw-image"]) {
        return YES;
    }
    UTType *declared = [UTType typeWithIdentifier:utiStr];
    UTType *nikonNEF = [UTType typeWithIdentifier:@"com.nikon.raw-image"];
    if (declared && nikonNEF && [nikonNEF conformsToType:declared]) {
        /* Exclude overly broad supertypes like public.image / public.data */
        if ([declared conformsToType:UTTypeRAWImage]) {
            return YES;
        }
    }
    return NO;
}

static NSString *NEFExtractParentAppName(NSString *appexPath) {
    NSArray<NSString *> *parts = [appexPath pathComponents];
    for (NSInteger i = (NSInteger)parts.count - 1; i >= 0; i--) {
        NSString *comp = parts[(NSUInteger)i];
        if ([comp.lowercaseString hasSuffix:@".app"]) {
            return [comp stringByDeletingPathExtension];
        }
    }
    return [[appexPath lastPathComponent] stringByDeletingPathExtension];
}

static NEFAppexPlistInfo *NEFInspectAppexPlistCached(NSString *appexPath) {
    static NSMutableDictionary<NSString *, NEFAppexPlistInfo *> *sCache = nil;
    static NSLock *sLock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sCache = [NSMutableDictionary dictionary];
        sLock = [[NSLock alloc] init];
    });

    [sLock lock];
    NEFAppexPlistInfo *cached = sCache[appexPath];
    [sLock unlock];
    if (cached) return cached;

    NEFAppexPlistInfo *info = [[NEFAppexPlistInfo alloc] init];
    info.claimsNikonRAW = NO;
    info.appName = NEFExtractParentAppName(appexPath);
    info.executableName = [[appexPath lastPathComponent] stringByDeletingPathExtension];

    NSString *plistPath = [appexPath stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:plistPath];
    if ([plist isKindOfClass:[NSDictionary class]]) {
        NSString *execName = plist[@"CFBundleExecutable"];
        if ([execName isKindOfClass:[NSString class]] && execName.length > 0) {
            info.executableName = execName;
        }
        NSDictionary *ext = plist[@"NSExtension"];
        if ([ext isKindOfClass:[NSDictionary class]]) {
            NSString *point = ext[@"NSExtensionPointIdentifier"];
            BOOL isThumb = [point isEqualToString:@"com.apple.quicklook.thumbnail"];
            BOOL isPrev  = [point isEqualToString:@"com.apple.quicklook.preview"];
            if (isThumb || isPrev) {
                info.isPreview = isPrev;
                NSDictionary *attrs = ext[@"NSExtensionAttributes"];
                NSArray *types = [attrs isKindOfClass:[NSDictionary class]] ? attrs[@"QLSupportedContentTypes"] : nil;
                if ([types isKindOfClass:[NSArray class]]) {
                    for (id item in types) {
                        if ([item isKindOfClass:[NSString class]] && NEFUTISupportsNikonRAW((NSString *)item)) {
                            info.claimsNikonRAW = YES;
                            break;
                        }
                    }
                }
            }
        }
    }

    [sLock lock];
    if (sCache.count > 512) [sCache removeAllObjects];
    sCache[appexPath] = info;
    [sLock unlock];
    return info;
}

NEFExtensionSnapshot *NEFInspectExtensions(void) {
    NEFExtensionSnapshot *snap = [[NEFExtensionSnapshot alloc] init];
    snap.thumbState = NEFExtStateNotInstalled;
    snap.previewState = NEFExtStateNotInstalled;
    NSMutableArray<NEFCompetingExtension *> *found = [NSMutableArray array];
    NSMutableSet<NSString *> *seenCompIDs = [NSMutableSet set];

    int st = 0;
    NSString *out = NEFRunCommand(@"/usr/bin/pluginkit", @[@"-m", @"-A", @"-D", @"-v"], &st);
    if (st != 0 || out.length == 0) {
        snap.competitors = @[];
        return snap;
    }

    NSArray<NSString *> *lines = [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *line in lines) {
        if (line.length < 10) continue;
        NSArray<NSString *> *cols = [line componentsSeparatedByString:@"\t"];
        if (cols.count < 4) continue;

        NSString *firstCol = cols[0];
        NSString *appexPath = [cols.lastObject stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![appexPath hasSuffix:@".appex"]) continue;

        NSString *trimmedFirst = [firstCol stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        BOOL isDisabled = NO;
        if ([trimmedFirst hasPrefix:@"+"]) {
            trimmedFirst = [[trimmedFirst substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        } else if ([trimmedFirst hasPrefix:@"-"]) {
            isDisabled = YES;
            trimmedFirst = [[trimmedFirst substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        } else if ([trimmedFirst hasPrefix:@"!"]) {
            trimmedFirst = [[trimmedFirst substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }

        NSRange paren = [trimmedFirst rangeOfString:@"("];
        NSString *bundleID = (paren.location != NSNotFound) ? [trimmedFirst substringToIndex:paren.location] : trimmedFirst;
        if (bundleID.length == 0) continue;

        /* Track our own extensions */
        if ([bundleID isEqualToString:kNEFThumbnailBundleID]) {
            snap.thumbState = isDisabled ? NEFExtStateDisabled : NEFExtStateEnabled;
            continue;
        }
        if ([bundleID isEqualToString:kNEFPreviewBundleID]) {
            snap.previewState = isDisabled ? NEFExtStateDisabled : NEFExtStateEnabled;
            continue;
        }

        /* Skip Apple built-in system extensions and our legacy IDs */
        if ([appexPath hasPrefix:@"/System/"] || [bundleID hasPrefix:@"com.apple."] ||
            [bundleID hasPrefix:@"app.nefquicklook."] || [bundleID hasPrefix:@"com.nefquicklook."]) {
            continue;
        }

        NEFAppexPlistInfo *pinfo = NEFInspectAppexPlistCached(appexPath);
        if (pinfo.claimsNikonRAW && ![seenCompIDs containsObject:bundleID]) {
            [seenCompIDs addObject:bundleID];
            NEFCompetingExtension *comp = [[NEFCompetingExtension alloc] init];
            comp.bundleID = bundleID;
            comp.appName = pinfo.appName;
            comp.executableName = pinfo.executableName;
            comp.appexPath = appexPath;
            comp.isPreview = pinfo.isPreview;
            comp.enabled = !isDisabled;
            [found addObject:comp];
        }
    }

    snap.competitors = found;
    return snap;
}

#pragma mark - Pure-C libproc & Mach Telemetry

BOOL NEFIsProcessRunningByPathSubstring(const char *needle) {
    if (!needle || !needle[0]) return NO;
    int numPids = proc_listallpids(NULL, 0);
    if (numPids <= 0) return NO;
    int cap = numPids + 64;
    pid_t *pids = (pid_t *)calloc((size_t)cap, sizeof(pid_t));
    if (!pids) return NO;
    int actual = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    char pathBuf[PROC_PIDPATHINFO_MAXSIZE];
    BOOL found = NO;
    for (int i = 0; i < actual; i++) {
        if (pids[i] <= 0) continue;
        if (proc_pidpath(pids[i], pathBuf, sizeof(pathBuf)) > 0 && strstr(pathBuf, needle) != NULL) {
            found = YES;
            break;
        }
    }
    free(pids);
    return found;
}

static double NEFHostMemoryMB(void) {
    task_vm_info_data_t vmInfo;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vmInfo, &count) == KERN_SUCCESS) {
        return (double)vmInfo.phys_footprint / (1024.0 * 1024.0);
    }
    return 0.0;
}

static double NEFDirectorySizeMB(NSString *dirPath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:dirPath isDirectory:&isDir] || !isDir) return 0.0;

    unsigned long long totalBytes = 0;
    NSDirectoryEnumerator *en = [fm enumeratorAtURL:[NSURL fileURLWithPath:dirPath]
                         includingPropertiesForKeys:@[NSURLFileSizeKey, NSURLIsRegularFileKey]
                                            options:0
                                       errorHandler:^BOOL(NSURL *u, NSError *e) { (void)u; (void)e; return YES; }];
    for (NSURL *fileURL in en) {
        NSNumber *isReg = nil;
        [fileURL getResourceValue:&isReg forKey:NSURLIsRegularFileKey error:nil];
        if (!isReg.boolValue) continue;
        NSNumber *fsize = nil;
        [fileURL getResourceValue:&fsize forKey:NSURLFileSizeKey error:nil];
        totalBytes += fsize.unsignedLongLongValue;
    }
    return (double)totalBytes / (1024.0 * 1024.0);
}

NEFTelemetryData NEFCollectTelemetry(NSArray<NEFCompetingExtension *> * _Nullable competitors) {
    NEFTelemetryData t;
    memset(&t, 0, sizeof(t));
    t.hostMemMB = NEFHostMemoryMB();

    /* Collect competitor appex path substrings for exact process matching */
    NSMutableArray<NSString *> *compNeedles = [NSMutableArray array];
    for (NEFCompetingExtension *c in competitors) {
        if (c.appexPath.length > 0) [compNeedles addObject:c.appexPath];
        else if (c.executableName.length > 0) [compNeedles addObject:c.executableName];
    }

    int numPids = proc_listallpids(NULL, 0);
    if (numPids > 0) {
        int cap = numPids + 64;
        pid_t *pids = (pid_t *)calloc((size_t)cap, sizeof(pid_t));
        if (pids) {
            int actual = proc_listallpids(pids, cap * (int)sizeof(pid_t));
            char pathBuf[PROC_PIDPATHINFO_MAXSIZE];
            for (int i = 0; i < actual; i++) {
                pid_t pid = pids[i];
                if (pid <= 0) continue;
                int plen = proc_pidpath(pid, pathBuf, sizeof(pathBuf));
                if (plen <= 0) continue;

                BOOL isNefThumb = (strstr(pathBuf, "NEFThumbnailExtension") != NULL);
                BOOL isNefPrev  = (strstr(pathBuf, "NEFPreviewExtension") != NULL);
                BOOL isQLAgent  = (strstr(pathBuf, "ThumbnailsAgent") != NULL);
                BOOL isQLUI     = (strstr(pathBuf, "QuickLookUIService") != NULL);
                BOOL isComp     = NO;
                if (!isNefThumb && !isNefPrev && !isQLAgent && !isQLUI && compNeedles.count > 0) {
                    for (NSString *needle in compNeedles) {
                        if (strstr(pathBuf, needle.UTF8String) != NULL) {
                            isComp = YES;
                            break;
                        }
                    }
                }
                if (!isNefThumb && !isNefPrev && !isQLAgent && !isQLUI && !isComp) continue;

                struct proc_taskinfo pti;
                int sz = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &pti, (int)sizeof(pti));
                double mb = (sz == (int)sizeof(pti)) ? ((double)pti.pti_resident_size / (1024.0 * 1024.0)) : 0.0;

                if (isNefThumb) { t.nefExtMemMB += mb; t.nefThumbAlive = YES; }
                else if (isNefPrev) { t.nefExtMemMB += mb; t.nefPrevAlive = YES; }
                else if (isQLAgent || isQLUI) { t.qlServiceMemMB += mb; }
                else if (isComp) { t.competitorMemMB += mb; t.competitorAlive = YES; }
            }
            free(pids);
        }
    }

    uint64_t totalMem = 0;
    size_t memSz = sizeof(totalMem);
    if (sysctlbyname("hw.memsize", &totalMem, &memSz, NULL, 0) == 0 && totalMem > 0) {
        t.sysMemTotalGB = (double)totalMem / (1024.0 * 1024.0 * 1024.0);
        vm_size_t pageSize = 0;
        host_page_size(mach_host_self(), &pageSize);
        vm_statistics64_data_t vm;
        mach_msg_type_number_t cnt = HOST_VM_INFO64_COUNT;
        if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &cnt) == KERN_SUCCESS) {
            uint64_t usedBytes = ((uint64_t)vm.active_count +
                                  (uint64_t)vm.wire_count +
                                  (uint64_t)vm.compressor_page_count) * (uint64_t)pageSize;
            t.sysMemUsedGB = (double)usedBytes / (1024.0 * 1024.0 * 1024.0);
        }
    }

    NSURL *rootURL = [NSURL fileURLWithPath:@"/"];
    NSDictionary *volVals = [rootURL resourceValuesForKeys:@[
        NSURLVolumeTotalCapacityKey,
        NSURLVolumeAvailableCapacityForImportantUsageKey
    ] error:nil];
    t.diskTotalGB = [volVals[NSURLVolumeTotalCapacityKey] doubleValue] / 1e9;
    t.diskAvailGB = [volVals[NSURLVolumeAvailableCapacityForImportantUsageKey] doubleValue] / 1e9;

    char cbuf[PATH_MAX];
    size_t clen = confstr(_CS_DARWIN_USER_CACHE_DIR, cbuf, sizeof(cbuf));
    if (clen > 0 && clen < sizeof(cbuf)) {
        NSString *base = [NSString stringWithUTF8String:cbuf];
        t.qlCacheMB += NEFDirectorySizeMB([base stringByAppendingPathComponent:
            @"com.apple.quicklook.ThumbnailsAgent/com.apple.QuickLook.thumbnailcache"]);
        t.qlCacheMB += NEFDirectorySizeMB([base stringByAppendingPathComponent:
            @"com.apple.QuickLook.thumbnailcache"]);
        t.qlCacheMB += NEFDirectorySizeMB([base stringByAppendingPathComponent:
            @"com.apple.quicklook.QuickLookUIService"]);
        t.qlCacheMB += NEFDirectorySizeMB([base stringByAppendingPathComponent:
            @"com.apple.quicklook.satellite.general"]);
        t.qlCacheMB += NEFDirectorySizeMB([base stringByAppendingPathComponent:
            @"app.nefquicklook.preview"]);
    }
    return t;
}

void NEFRestartQuickLookDaemons(BOOL alsoRestartFinder,
                                NSArray<NEFCompetingExtension *> * _Nullable competitors) {
    int st = 0;
    /* Kill any residual competing extension processes dynamically by their exact .appex path */
    for (NEFCompetingExtension *c in competitors) {
        if (c.appexPath.length > 0) {
            NEFRunCommand(@"/usr/bin/pkill", @[@"-9", @"-f", c.appexPath], &st);
        }
    }
    NEFRunCommand(@"/usr/bin/pkill", @[@"-9", @"-f", @"NEFThumbnailExtension.appex"], &st);
    NEFRunCommand(@"/usr/bin/pkill", @[@"-9", @"-f", @"NEFPreviewExtension.appex"], &st);
    NEFRunCommand(@"/usr/bin/pkill", @[@"-9", @"-f", @"com.apple.quicklook.ThumbnailsAgent"], &st);
    NEFRunCommand(@"/usr/bin/pkill", @[@"-9", @"-f", @"QuickLookUIService"], &st);
    NEFRunCommand(@"/usr/bin/qlmanage", @[@"-r"], &st);
    NEFRunCommand(@"/usr/bin/qlmanage", @[@"-r", @"cache"], &st);
    if (alsoRestartFinder) {
        NEFRunCommand(@"/usr/bin/killall", @[@"Finder"], &st);
    }
}
