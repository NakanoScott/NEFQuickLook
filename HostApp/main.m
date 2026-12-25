#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <stdatomic.h>

#import "NEFBridge.h"
#import "NEFControls.h"
#import "NEFPrefs.h"
#import "NEFTelemetry.h"
#import "NEFTheme.h"
#import "nef_parser.h"

@interface NEFAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NEFDropZoneDelegate> {
    atomic_bool _refreshInFlight;
    NSUInteger _menuAnimToken;
}
@property (nonatomic, strong, nullable) NSWindow *window;
@property (nonatomic, strong) NEFCanvasView *canvasView;
@property (nonatomic, strong) NEFTheme *currentTheme;
@property (nonatomic, assign) NEFThemeMode themeMode;
@property (nonatomic, strong, nullable) id escKeyMonitor;

/* Menu Bar */
@property (nonatomic, strong) NSStatusItem *statusItem;
@property (nonatomic, strong) NSMenuItem *menuTelemetryItem;
@property (nonatomic, strong) NSMenuItem *menuStatusItem;
@property (nonatomic, strong) NSMenuItem *menuBadgeToggle;
@property (nonatomic, strong) NSMenuItem *menuRemoteFastToggle;
@property (nonatomic, strong) NSMenuItem *menuLoginItemToggle;
@property (nonatomic, strong) NSArray<NSMenuItem *> *menuThemeItems;
@property (nonatomic, strong, nullable) NSTimer *telemetryTimer;

/* Themeable collections */
@property (nonatomic, strong) NSMutableArray<NEFBentoCardView *> *cards;
@property (nonatomic, strong) NSMutableArray<NSView *> *dividers;
@property (nonatomic, strong) NSMutableArray<NSTextField *> *kickerLabels;
@property (nonatomic, strong) NSMutableArray<NSTextField *> *primaryLabels;
@property (nonatomic, strong) NSMutableArray<NSTextField *> *secondaryLabels;
@property (nonatomic, strong) NSMutableArray<NSTextField *> *mutedLabels;
@property (nonatomic, strong) NSMutableArray<NEFChipView *> *chips;
@property (nonatomic, strong) NSMutableArray<NEFStatusDotView *> *dots;
@property (nonatomic, strong) NSMutableArray<NEFActionButton *> *actionButtons;
@property (nonatomic, strong) NSMutableArray<NEFMenuActionRow *> *menuRows;

/* Toolbar */
@property (nonatomic, strong) NSTextField *brandTagLabel;
@property (nonatomic, strong) NEFSettingsIconButton *settingsBtn;

/* Row 1 */
@property (nonatomic, strong) NEFChipView *memChip;
@property (nonatomic, strong) NSTextField *memPctLabel;
@property (nonatomic, strong) NSTextField *memDetailLabel;
@property (nonatomic, strong) NEFSegmentedMeterView *memMeter;
@property (nonatomic, strong) NSTextField *memFootLeft;
@property (nonatomic, strong) NSTextField *memFootRight;

@property (nonatomic, strong) NSTextField *diskPctLabel;
@property (nonatomic, strong) NSTextField *diskAvailLabel;
@property (nonatomic, strong) NEFSegmentedMeterView *diskMeter;
@property (nonatomic, strong) NSTextField *diskFootLeft;

@property (nonatomic, strong) NSTextField *extStateTag;
@property (nonatomic, assign) NEFSemanticTone extTagTone;
@property (nonatomic, strong) NEFStatusDotView *thumbDot;
@property (nonatomic, strong) NSTextField *thumbStateLabel;
@property (nonatomic, strong) NEFStatusDotView *prevDot;
@property (nonatomic, strong) NSTextField *prevStateLabel;
@property (nonatomic, strong) NEFStatusDotView *compDot;
@property (nonatomic, strong) NSTextField *compNameLabel;
@property (nonatomic, strong) NSTextField *compStateLabel;
@property (nonatomic, strong) NEFActionButton *toggleCompBtn;

/* Row 2 */
@property (nonatomic, strong) NEFStatusDotView *consoleDot;
@property (nonatomic, strong) NSTextField *consoleLabel;

@property (nonatomic, strong) NEFDropZoneCardView *inspectorCard;
@property (nonatomic, strong) NEFChipView *routeChip;
@property (nonatomic, strong) NEFViewfinderView *viewfinderView;
@property (nonatomic, strong) NSTextField *kpiParseVal;
@property (nonatomic, strong) NSTextField *kpiThumbVal;
@property (nonatomic, strong) NSTextField *kpiPrevVal;
@property (nonatomic, strong) NSArray<NSTextField *> *specValLabels;
@property (nonatomic, assign) BOOL hasInspectedFile;
@property (nonatomic, strong, nullable) NSURL *lastInspectedURL;

/* Floating Settings Overlay */
@property (nonatomic, strong) NEFSettingsOverlayView *settingsOverlay;
@property (nonatomic, strong) NEFThemeSegmentedView *themeSegmented;
@property (nonatomic, strong) NEFToggleSwitch *badgeToggleSwitch;
@property (nonatomic, strong) NEFToggleSwitch *remoteFastToggleSwitch;
@property (nonatomic, strong) NEFToggleSwitch *loginToggleSwitch;
@property (nonatomic, assign) BOOL settingsMenuOpen;

/* Runtime state */
@property (nonatomic, copy) NSArray<NEFCompetingExtension *> *competitors;
@property (nonatomic, assign) BOOL anyCompetitorActive;
@end

@implementation NEFAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    atomic_init(&_refreshInFlight, false);
    _menuAnimToken = 0;
    _competitors = @[];
    _extTagTone = NEFSemanticToneIdle;

    NSInteger savedMode = [[NSUserDefaults standardUserDefaults] integerForKey:kNEFThemeModeDefaultsKey];
    if (savedMode < NEFThemeModeSystem || savedMode > NEFThemeModeTitanium) {
        savedMode = NEFThemeModeSystem;
    }
    self.themeMode = (NEFThemeMode)savedMode;
    self.currentTheme = [self resolvedTheme];

    [self buildMenuBar];
    [self setupStatusBarItem];
    [self refreshAllTelemetryAndStatus];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    if (self.window && self.window.isVisible) {
        [self refreshAllTelemetryAndStatus];
    }
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    if (!flag) [self showMainWindow:nil];
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return NO;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    if (self.escKeyMonitor) {
        [NSEvent removeMonitor:self.escKeyMonitor];
        self.escKeyMonitor = nil;
    }
}

#pragma mark - Instant Zero-Lag Theme Switching

- (NEFTheme *)resolvedTheme {
    if (self.themeMode == NEFThemeModeObsidian) return [NEFTheme obsidianTheme];
    if (self.themeMode == NEFThemeModeTitanium) return [NEFTheme titaniumTheme];
    NSAppearance *eff = self.canvasView ? self.canvasView.effectiveAppearance : NSApp.effectiveAppearance;
    NSAppearanceName best = [eff bestMatchFromAppearancesWithNames:@[
        NSAppearanceNameDarkAqua,
        NSAppearanceNameAqua
    ]];
    return [best isEqualToString:NSAppearanceNameDarkAqua]
        ? [NEFTheme obsidianTheme]
        : [NEFTheme titaniumTheme];
}

- (void)setThemeModeAndPersist:(NEFThemeMode)mode {
    self.themeMode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:kNEFThemeModeDefaultsKey];
    [self updateWindowAppearanceOverride];
    [self applyCurrentTheme];
    [self syncThemeMenuChecks];
}

- (void)updateWindowAppearanceOverride {
    if (!self.window) return;
    if (self.themeMode == NEFThemeModeObsidian) {
        self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    } else if (self.themeMode == NEFThemeModeTitanium) {
        self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    } else {
        self.window.appearance = nil;
    }
}

- (void)applyCurrentTheme {
    NEFTheme *t = [self resolvedTheme];
    self.currentTheme = t;
    if (!self.window) return;

    self.window.backgroundColor = t.canvasBg;
    /* Keep contentView background transparent so CUIWindowFrameLayer paints behind NSTitlebarContainerView */
    if (self.canvasView.layer) {
        self.canvasView.layer.backgroundColor = [NSColor clearColor].CGColor;
    }

    for (NEFBentoCardView *c in self.cards) c.theme = t;
    for (NSView *d in self.dividers) d.layer.backgroundColor = t.dividerColor.CGColor;

    /* Update BOTH textColor AND attributedStringValue foreground color in the same frame! */
    for (NSTextField *l in self.kickerLabels)    NEFUpdateAttributedColor(l, t.inkMuted);
    for (NSTextField *l in self.primaryLabels)   NEFUpdateAttributedColor(l, t.inkPrimary);
    for (NSTextField *l in self.secondaryLabels) NEFUpdateAttributedColor(l, t.inkSecondary);
    for (NSTextField *l in self.mutedLabels)     NEFUpdateAttributedColor(l, t.inkMuted);

    NEFUpdateAttributedColor(self.extStateTag, [t colorForTone:self.extTagTone]);

    for (NEFChipView *ch in self.chips) ch.theme = t;
    for (NEFStatusDotView *dt in self.dots) dt.theme = t;
    for (NEFActionButton *b in self.actionButtons) b.theme = t;
    for (NEFMenuActionRow *r in self.menuRows) r.theme = t;

    self.settingsBtn.theme = t;
    self.memMeter.theme = t;
    self.diskMeter.theme = t;
    self.viewfinderView.theme = t;
    self.settingsOverlay.theme = t;
    self.themeSegmented.theme = t;
    self.themeSegmented.selectedMode = self.themeMode;
    self.badgeToggleSwitch.theme = t;
    self.remoteFastToggleSwitch.theme = t;
    self.loginToggleSwitch.theme = t;

    NSMutableAttributedString *tag = [[NSMutableAttributedString alloc] init];
    NSDictionary *baseAttr = @{
        NSFontAttributeName: NEFMonoFont(10.0, NSFontWeightSemibold),
        NSForegroundColorAttributeName: t.inkSecondary,
        NSKernAttributeName: @(0.6)
    };
    NSDictionary *goldAttr = @{
        NSFontAttributeName: NEFMonoFont(10.0, NSFontWeightBold),
        NSForegroundColorAttributeName: t.nikonGold,
        NSKernAttributeName: @(0.6)
    };
    [tag appendAttributedString:[[NSAttributedString alloc] initWithString:@"NIKON " attributes:baseAttr]];
    [tag appendAttributedString:[[NSAttributedString alloc] initWithString:@"HE★" attributes:goldAttr]];
    [tag appendAttributedString:[[NSAttributedString alloc] initWithString:@" · v1.6" attributes:baseAttr]];
    self.brandTagLabel.attributedStringValue = tag;

    if (self.hasInspectedFile) {
        NEFUpdateAttributedColor(self.kpiParseVal, t.accentBright);
    }
}

- (void)setConsoleStatus:(NSString *)text tone:(NEFSemanticTone)tone {
    if (!self.consoleLabel || !self.consoleDot) return;
    self.consoleLabel.stringValue = text;
    self.consoleDot.tone = tone;
}

#pragma mark - Timer & Window Lifecycle

- (void)startTelemetryTimerIfNeeded {
    if (!self.telemetryTimer) {
        self.telemetryTimer = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                               target:self
                                                             selector:@selector(onTimerTick:)
                                                             userInfo:nil
                                                              repeats:YES];
        self.telemetryTimer.tolerance = 0.5;
    }
}

- (void)stopTelemetryTimer {
    if (self.telemetryTimer) {
        [self.telemetryTimer invalidate];
        self.telemetryTimer = nil;
    }
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    [self setSettingsMenuOpen:NO animated:NO];
    [self stopTelemetryTimer];
    if (self.viewfinderView) {
        self.viewfinderView.photoImage = nil;
        self.viewfinderView.cameraTag = @"";
        self.viewfinderView.dimTag = @"";
        self.hasInspectedFile = NO;
        self.lastInspectedURL = nil;
    }
    [sender orderOut:nil];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    return NO;
}

- (void)onTimerTick:(NSTimer *)timer {
    (void)timer;
    if (self.window && self.window.isVisible) {
        [self refreshAllTelemetryAndStatus];
    } else {
        [self stopTelemetryTimer];
    }
}

#pragma mark - Menu Bar

- (void)setupStatusBarItem {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    if (self.statusItem.button) {
        self.statusItem.button.image = NEFCreateStatusBarIcon();
        self.statusItem.button.toolTip = @"NEFQuickLook · 尼康 HE★ RAW 极速预览";
    }

    NSMenu *menu = [[NSMenu alloc] init];
    menu.delegate = self;

    self.menuStatusItem = [[NSMenuItem alloc] initWithTitle:@"NEFQuickLook · 检测中…" action:nil keyEquivalent:@""];
    self.menuStatusItem.enabled = NO;
    [menu addItem:self.menuStatusItem];

    self.menuTelemetryItem = [[NSMenuItem alloc] initWithTitle:@"内存 --% · 剩余 -- GB" action:nil keyEquivalent:@""];
    self.menuTelemetryItem.enabled = NO;
    [menu addItem:self.menuTelemetryItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"打开主仪表盘" action:@selector(showMainWindow:) keyEquivalent:@"o"];
    openItem.target = self;
    [menu addItem:openItem];

    NSMenuItem *takeoverItem = [[NSMenuItem alloc] initWithTitle:@"一键接管 .NEF" action:@selector(onTakeoverClicked:) keyEquivalent:@""];
    takeoverItem.target = self;
    [menu addItem:takeoverItem];

    NSMenuItem *cacheItem = [[NSMenuItem alloc] initWithTitle:@"清空缓存并刷新访达" action:@selector(onRefreshFinderClicked:) keyEquivalent:@""];
    cacheItem.target = self;
    [menu addItem:cacheItem];

    NSMenuItem *themeRoot = [[NSMenuItem alloc] initWithTitle:@"外观主题" action:nil keyEquivalent:@""];
    NSMenu *themeSub = [[NSMenu alloc] init];
    NSMenuItem *tSys = [[NSMenuItem alloc] initWithTitle:@"跟随系统" action:@selector(onMenuSelectTheme:) keyEquivalent:@""];
    tSys.tag = NEFThemeModeSystem; tSys.target = self;
    NSMenuItem *tObs = [[NSMenuItem alloc] initWithTitle:@"暗夜光学 (Obsidian)" action:@selector(onMenuSelectTheme:) keyEquivalent:@""];
    tObs.tag = NEFThemeModeObsidian; tObs.target = self;
    NSMenuItem *tTit = [[NSMenuItem alloc] initWithTitle:@"阳极浅灰 (Titanium)" action:@selector(onMenuSelectTheme:) keyEquivalent:@""];
    tTit.tag = NEFThemeModeTitanium; tTit.target = self;
    [themeSub addItem:tSys];
    [themeSub addItem:tObs];
    [themeSub addItem:tTit];
    themeRoot.submenu = themeSub;
    self.menuThemeItems = @[ tSys, tObs, tTit ];
    [menu addItem:themeRoot];

    NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"系统设置 → 快速查看" action:@selector(onOpenSettingsClicked:) keyEquivalent:@""];
    settingsItem.target = self;
    [menu addItem:settingsItem];

    self.menuBadgeToggle = [[NSMenuItem alloc] initWithTitle:@"缩略图格式微角标 (HE★/HLG/NEFX)" action:@selector(onToggleThumbnailBadgeClicked:) keyEquivalent:@""];
    self.menuBadgeToggle.target = self;
    [menu addItem:self.menuBadgeToggle];

    self.menuRemoteFastToggle = [[NSMenuItem alloc] initWithTitle:@"高延迟卷省流加速 (NAS/SMB)" action:@selector(onToggleRemoteFastModeClicked:) keyEquivalent:@""];
    self.menuRemoteFastToggle.target = self;
    [menu addItem:self.menuRemoteFastToggle];

    self.menuLoginItemToggle = [[NSMenuItem alloc] initWithTitle:@"开机静默自动启动" action:@selector(onToggleLaunchAtLoginClicked:) keyEquivalent:@""];
    self.menuLoginItemToggle.target = self;
    [menu addItem:self.menuLoginItemToggle];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"退出 NEFQuickLook" action:@selector(onQuitClicked:) keyEquivalent:@"q"];
    quitItem.target = self;
    [menu addItem:quitItem];

    self.statusItem.menu = menu;
    [self syncThemeMenuChecks];
}

- (void)syncThemeMenuChecks {
    for (NSMenuItem *it in self.menuThemeItems) {
        it.state = ((NEFThemeMode)it.tag == self.themeMode) ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)onMenuSelectTheme:(NSMenuItem *)sender {
    [self setThemeModeAndPersist:(NEFThemeMode)sender.tag];
}

- (void)menuWillOpen:(NSMenu *)menu {
    (void)menu;
    SMAppServiceStatus ls = [SMAppService mainAppService].status;
    self.menuLoginItemToggle.state = (ls == SMAppServiceStatusEnabled) ? NSControlStateValueOn : NSControlStateValueOff;
    self.menuBadgeToggle.state = NEFPrefsThumbnailBadgeEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.menuRemoteFastToggle.state = NEFPrefsRemoteVolumeFastMode() ? NSControlStateValueOn : NSControlStateValueOff;
    [self syncThemeMenuChecks];
    [self refreshAllTelemetryAndStatus];
}

- (void)showMainWindow:(id)sender {
    (void)sender;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    if (!self.window) [self buildWindow];
    [self updateWindowAppearanceOverride];
    [self applyCurrentTheme];
    [self.window makeKeyAndOrderFront:nil];
    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
        [NSApp activateIgnoringOtherApps:YES];
    }
    [self startTelemetryTimerIfNeeded];
    [self refreshAllTelemetryAndStatus];
}

- (void)onQuitClicked:(id)sender {
    (void)sender;
    [self stopTelemetryTimer];
    [NSApp terminate:nil];
}

- (void)buildMenuBar {
    NSMenu *mainMenu = [[NSMenu alloc] init];
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appMenuItem];

    NSMenu *appMenu = [[NSMenu alloc] init];
    NSMenuItem *showItem = [[NSMenuItem alloc] initWithTitle:@"显示主窗口" action:@selector(showMainWindow:) keyEquivalent:@"1"];
    showItem.target = self;
    [appMenu addItem:showItem];
    NSMenuItem *closeWinItem = [[NSMenuItem alloc] initWithTitle:@"关闭主窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    [appMenu addItem:closeWinItem];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"退出 NEFQuickLook" action:@selector(onQuitClicked:) keyEquivalent:@"q"];
    quitItem.target = self;
    [appMenu addItem:quitItem];
    appMenuItem.submenu = appMenu;
    [NSApp setMainMenu:mainMenu];
}

#pragma mark - UI Factory Helpers

- (NSTextField *)makeLabel:(NSString *)text font:(NSFont *)font frame:(NSRect)frame bucket:(NSMutableArray *)bucket {
    NSTextField *tf = [NSTextField labelWithString:text];
    tf.frame = frame;
    tf.font = font;
    tf.lineBreakMode = NSLineBreakByTruncatingTail;
    [bucket addObject:tf];
    return tf;
}

- (NSTextField *)makeKicker:(NSString *)text frame:(NSRect)frame {
    NSTextField *tf = [NSTextField labelWithString:@""];
    tf.frame = frame;
    tf.attributedStringValue = NEFTrackedString(text, NEFMonoFont(10.0, NSFontWeightBold),
                                                self.currentTheme.inkMuted, 1.0, NSTextAlignmentLeft);
    [self.kickerLabels addObject:tf];
    return tf;
}

- (NSView *)makeDivider:(NSRect)frame {
    NSView *v = [[NSView alloc] initWithFrame:frame];
    v.wantsLayer = YES;
    [self.dividers addObject:v];
    return v;
}

- (NEFBentoCardView *)makeCard:(NSRect)frame radius:(CGFloat)radius recessed:(BOOL)recessed {
    NEFBentoCardView *c = [[NEFBentoCardView alloc] initWithFrame:frame];
    c.cornerRadius = radius;
    c.recessed = recessed;
    [self.cards addObject:c];
    return c;
}

- (NEFStatusDotView *)makeDot:(NSRect)frame tone:(NEFSemanticTone)tone {
    NEFStatusDotView *d = [[NEFStatusDotView alloc] initWithFrame:frame];
    d.tone = tone;
    [self.dots addObject:d];
    return d;
}

#pragma mark - Build Dashboard Window (760 × 556)

- (void)buildWindow {
    self.cards           = [NSMutableArray array];
    self.dividers        = [NSMutableArray array];
    self.kickerLabels    = [NSMutableArray array];
    self.primaryLabels   = [NSMutableArray array];
    self.secondaryLabels = [NSMutableArray array];
    self.mutedLabels     = [NSMutableArray array];
    self.chips           = [NSMutableArray array];
    self.dots            = [NSMutableArray array];
    self.actionButtons   = [NSMutableArray array];
    self.menuRows        = [NSMutableArray array];

    NSRect rect = NSMakeRect(0, 0, 760, 556);
    NSWindowStyleMask mask = NSWindowStyleMaskTitled |
                             NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable |
                             NSWindowStyleMaskFullSizeContentView;
    self.window = [[NSWindow alloc] initWithContentRect:rect
                                              styleMask:mask
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.delegate = self;
    self.window.title = @"NEFQuickLook";

    /*
     * Install contentView BEFORE configuring titleVisibility / titlebarAppearsTransparent /
     * center(), otherwise AppKit creates NSTitlebarContainerView first and appends the new
     * contentView ABOVE the traffic light buttons (covering them completely!).
     */
    __weak typeof(self) weakSelf = self;
    self.canvasView = [[NEFCanvasView alloc] initWithFrame:rect];
    self.canvasView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.canvasView.onEffectiveAppearanceChanged = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && strongSelf.themeMode == NEFThemeModeSystem) {
            [strongSelf applyCurrentTheme];
        }
    };
    self.window.contentView = self.canvasView;
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.movableByWindowBackground = YES;
    [self.window center];
    NSView *canvas = self.canvasView;

    /* --- Unified Minimal Toolbar (y: 498..556) --- */
    NSImageView *iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(78, 518, 26, 26)];
    iconView.image = [NSImage imageNamed:NSImageNameApplicationIcon];
    iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    [canvas addSubview:iconView];

    [canvas addSubview:[self makeLabel:@"NEFQuickLook"
                                  font:NEFProFont(15.0, NSFontWeightBold)
                                 frame:NSMakeRect(112, 521, 120, 20)
                                bucket:self.primaryLabels]];

    NEFBentoCardView *tagBox = [self makeCard:NSMakeRect(234, 521, 126, 20) radius:6.0 recessed:YES];
    [canvas addSubview:tagBox];
    self.brandTagLabel = [NSTextField labelWithString:@""];
    self.brandTagLabel.frame = NSMakeRect(0, 2, 126, 15);
    self.brandTagLabel.alignment = NSTextAlignmentCenter;
    [tagBox addSubview:self.brandTagLabel];

    NEFActionButton *takeoverBtn = [NEFActionButton buttonWithTitle:@"接管 .NEF"
                                                              style:NEFButtonStylePrimary
                                                             target:self
                                                             action:@selector(onTakeoverClicked:)
                                                              frame:NSMakeRect(614, 517, 92, 28)];
    [self.actionButtons addObject:takeoverBtn];
    [canvas addSubview:takeoverBtn];

    self.settingsBtn = [[NEFSettingsIconButton alloc] initWithFrame:NSMakeRect(714, 517, 28, 28)];
    self.settingsBtn.target = self;
    self.settingsBtn.action = @selector(onToggleSettingsMenuClicked:);
    self.settingsBtn.toolTip = @"设置（主题 · 开机自启 · 扩展设置 · 刷新访达）";
    [canvas addSubview:self.settingsBtn];

    [canvas addSubview:[self makeDivider:NSMakeRect(18, 498, 724, 1)]];

    /* --- Bento Row 1: MEMORY / STORAGE / EXTENSIONS --- */
    NEFBentoCardView *memCard = [self makeCard:NSMakeRect(18, 322, 233, 162) radius:14.0 recessed:NO];
    [canvas addSubview:memCard];
    [memCard addSubview:[self makeKicker:@"MEMORY" frame:NSMakeRect(14, 130, 86, 16)]];
    self.memChip = [[NEFChipView alloc] initWithFrame:NSMakeRect(123, 127, 96, 22)];
    [self.memChip setText:@"NEF 检测中" hasDot:YES tone:NEFSemanticToneIdle];
    [self.chips addObject:self.memChip];
    [memCard addSubview:self.memChip];

    self.memPctLabel = [self makeLabel:@"--%" font:NEFMonoFont(28.0, NSFontWeightBold)
                                 frame:NSMakeRect(14, 78, 102, 34) bucket:self.primaryLabels];
    [memCard addSubview:self.memPctLabel];
    self.memDetailLabel = [self makeLabel:@"-- / -- GB" font:NEFMonoFont(10.5, NSFontWeightRegular)
                                    frame:NSMakeRect(112, 85, 107, 16) bucket:self.secondaryLabels];
    self.memDetailLabel.alignment = NSTextAlignmentRight;
    [memCard addSubview:self.memDetailLabel];

    self.memMeter = [[NEFSegmentedMeterView alloc] initWithFrame:NSMakeRect(14, 52, 205, 14)];
    self.memMeter.useAccentColor = YES;
    [memCard addSubview:self.memMeter];
    [memCard addSubview:[self makeDivider:NSMakeRect(14, 37, 205, 1)]];

    self.memFootLeft = [self makeLabel:@"QL 服务 -- MB" font:NEFMonoFont(10.0, NSFontWeightRegular)
                                 frame:NSMakeRect(14, 13, 110, 15) bucket:self.mutedLabels];
    [memCard addSubview:self.memFootLeft];
    self.memFootRight = [self makeLabel:@"宿主 -- MB" font:NEFMonoFont(10.0, NSFontWeightRegular)
                                  frame:NSMakeRect(128, 13, 91, 15) bucket:self.mutedLabels];
    self.memFootRight.alignment = NSTextAlignmentRight;
    [memCard addSubview:self.memFootRight];

    NEFBentoCardView *diskCard = [self makeCard:NSMakeRect(263, 322, 234, 162) radius:14.0 recessed:NO];
    [canvas addSubview:diskCard];
    [diskCard addSubview:[self makeKicker:@"STORAGE" frame:NSMakeRect(14, 130, 96, 16)]];
    NEFActionButton *clearBtn = [NEFActionButton buttonWithTitle:@"清空缓存" style:NEFButtonStyleMicro
                                                          target:self action:@selector(onClearCacheOnlyClicked:)
                                                           frame:NSMakeRect(160, 127, 60, 22)];
    [self.actionButtons addObject:clearBtn];
    [diskCard addSubview:clearBtn];

    self.diskPctLabel = [self makeLabel:@"--%" font:NEFMonoFont(28.0, NSFontWeightBold)
                                  frame:NSMakeRect(14, 78, 102, 34) bucket:self.primaryLabels];
    [diskCard addSubview:self.diskPctLabel];
    self.diskAvailLabel = [self makeLabel:@"剩 -- GB" font:NEFMonoFont(10.5, NSFontWeightRegular)
                                    frame:NSMakeRect(114, 85, 106, 16) bucket:self.secondaryLabels];
    self.diskAvailLabel.alignment = NSTextAlignmentRight;
    [diskCard addSubview:self.diskAvailLabel];

    self.diskMeter = [[NEFSegmentedMeterView alloc] initWithFrame:NSMakeRect(14, 52, 206, 14)];
    self.diskMeter.useAccentColor = NO;
    [diskCard addSubview:self.diskMeter];
    [diskCard addSubview:[self makeDivider:NSMakeRect(14, 37, 206, 1)]];

    self.diskFootLeft = [self makeLabel:@"QL 缓存 -- MB" font:NEFMonoFont(10.0, NSFontWeightRegular)
                                  frame:NSMakeRect(14, 13, 126, 15) bucket:self.mutedLabels];
    [diskCard addSubview:self.diskFootLeft];
    NSTextField *diskFootRight = [self makeLabel:@"磁盘残留 0" font:NEFMonoFont(10.0, NSFontWeightRegular)
                                           frame:NSMakeRect(140, 13, 80, 15) bucket:self.mutedLabels];
    diskFootRight.alignment = NSTextAlignmentRight;
    [diskCard addSubview:diskFootRight];

    NEFBentoCardView *extCard = [self makeCard:NSMakeRect(509, 322, 233, 162) radius:14.0 recessed:NO];
    [canvas addSubview:extCard];
    [extCard addSubview:[self makeKicker:@"EXTENSIONS" frame:NSMakeRect(14, 130, 110, 16)]];
    self.extStateTag = [NSTextField labelWithString:@"CHECK"];
    self.extStateTag.frame = NSMakeRect(138, 130, 81, 16);
    self.extStateTag.font = NEFMonoFont(10.0, NSFontWeightBold);
    self.extStateTag.alignment = NSTextAlignmentRight;
    [extCard addSubview:self.extStateTag];

    self.thumbDot = [self makeDot:NSMakeRect(14, 97, 7, 7) tone:NEFSemanticToneIdle];
    [extCard addSubview:self.thumbDot];
    [extCard addSubview:[self makeLabel:@"访达缩略图" font:NEFProFont(11.5, NSFontWeightMedium)
                                  frame:NSMakeRect(27, 92, 100, 17) bucket:self.primaryLabels]];
    self.thumbStateLabel = [self makeLabel:@"检测中" font:NEFMonoFont(10.5, NSFontWeightRegular)
                                     frame:NSMakeRect(128, 92, 91, 17) bucket:self.secondaryLabels];
    self.thumbStateLabel.alignment = NSTextAlignmentRight;
    [extCard addSubview:self.thumbStateLabel];
    [extCard addSubview:[self makeDivider:NSMakeRect(14, 82, 205, 1)]];

    self.prevDot = [self makeDot:NSMakeRect(14, 61, 7, 7) tone:NEFSemanticToneIdle];
    [extCard addSubview:self.prevDot];
    [extCard addSubview:[self makeLabel:@"空格大图预览" font:NEFProFont(11.5, NSFontWeightMedium)
                                  frame:NSMakeRect(27, 56, 100, 17) bucket:self.primaryLabels]];
    self.prevStateLabel = [self makeLabel:@"检测中" font:NEFMonoFont(10.5, NSFontWeightRegular)
                                    frame:NSMakeRect(128, 56, 91, 17) bucket:self.secondaryLabels];
    self.prevStateLabel.alignment = NSTextAlignmentRight;
    [extCard addSubview:self.prevStateLabel];
    [extCard addSubview:[self makeDivider:NSMakeRect(14, 46, 205, 1)]];

    self.compDot = [self makeDot:NSMakeRect(14, 24, 7, 7) tone:NEFSemanticToneIdle];
    [extCard addSubview:self.compDot];
    self.compNameLabel = [self makeLabel:@"竞争扩展" font:NEFProFont(11.5, NSFontWeightMedium)
                                   frame:NSMakeRect(27, 19, 94, 17) bucket:self.primaryLabels];
    [extCard addSubview:self.compNameLabel];
    self.compStateLabel = [self makeLabel:@"检测中" font:NEFMonoFont(10.5, NSFontWeightRegular)
                                    frame:NSMakeRect(120, 19, 52, 17) bucket:self.secondaryLabels];
    self.compStateLabel.alignment = NSTextAlignmentRight;
    [extCard addSubview:self.compStateLabel];

    self.toggleCompBtn = [NEFActionButton buttonWithTitle:@"恢复" style:NEFButtonStyleMicro
                                                   target:self action:@selector(onToggleCompetitorsClicked:)
                                                    frame:NSMakeRect(177, 16, 42, 22)];
    self.toggleCompBtn.hidden = YES;
    [self.actionButtons addObject:self.toggleCompBtn];
    [extCard addSubview:self.toggleCompBtn];

    /* --- Bento Row 2: WORKFLOW + DARKROOM INSPECTOR --- */
    NEFBentoCardView *wfCard = [self makeCard:NSMakeRect(18, 18, 228, 292) radius:14.0 recessed:NO];
    [canvas addSubview:wfCard];
    [wfCard addSubview:[self makeKicker:@"WORKFLOW" frame:NSMakeRect(14, 260, 100, 16)]];
    NEFChipView *cpuChip = [[NEFChipView alloc] initWithFrame:NSMakeRect(140, 257, 74, 22)];
    [cpuChip setText:@"0.0% CPU" hasDot:NO tone:NEFSemanticToneIdle];
    [self.chips addObject:cpuChip];
    [wfCard addSubview:cpuChip];

    struct { NSString *idx; NSString *title; NSString *desc; CGFloat y; } steps[3] = {
        { @"01", @"一键接管 .NEF",  @"注册扩展并暂停冲突插件",     202 },
        { @"02", @"系统设置复核",    @"设置菜单 → 快速查看勾选启用", 148 },
        { @"03", @"刷新访达生效",    @"清理旧缓存并热重载预览服务",   94 }
    };
    for (int i = 0; i < 3; i++) {
        NEFBentoCardView *idxBox = [self makeCard:NSMakeRect(14, steps[i].y + 18, 24, 18) radius:5.0 recessed:YES];
        [wfCard addSubview:idxBox];
        NSTextField *idxLbl = [self makeLabel:steps[i].idx font:NEFMonoFont(9.5, NSFontWeightBold)
                                        frame:NSMakeRect(0, 2, 24, 14) bucket:self.secondaryLabels];
        idxLbl.alignment = NSTextAlignmentCenter;
        [idxBox addSubview:idxLbl];
        [wfCard addSubview:[self makeLabel:steps[i].title font:NEFProFont(11.8, NSFontWeightSemibold)
                                     frame:NSMakeRect(46, steps[i].y + 18, 168, 17) bucket:self.primaryLabels]];
        [wfCard addSubview:[self makeLabel:steps[i].desc font:NEFProFont(10.2, NSFontWeightRegular)
                                     frame:NSMakeRect(46, steps[i].y - 1, 168, 16) bucket:self.mutedLabels]];
    }

    [wfCard addSubview:[self makeDivider:NSMakeRect(14, 78, 200, 1)]];
    [wfCard addSubview:[self makeLabel:@"主题 / 自启 / 刷新已收敛至右上角设置"
                                  font:NEFProFont(9.8, NSFontWeightRegular)
                                 frame:NSMakeRect(14, 56, 200, 14) bucket:self.mutedLabels]];

    NEFBentoCardView *consoleBox = [self makeCard:NSMakeRect(14, 14, 200, 34) radius:8.0 recessed:YES];
    [wfCard addSubview:consoleBox];
    self.consoleDot = [self makeDot:NSMakeRect(10, 13.5, 6.5, 6.5) tone:NEFSemanticToneOK];
    [consoleBox addSubview:self.consoleDot];
    self.consoleLabel = [self makeLabel:@"READY · 菜单栏常驻" font:NEFMonoFont(10.0, NSFontWeightRegular)
                                  frame:NSMakeRect(22, 9, 170, 15) bucket:self.secondaryLabels];
    [consoleBox addSubview:self.consoleLabel];

    self.inspectorCard = [[NEFDropZoneCardView alloc] initWithFrame:NSMakeRect(258, 18, 484, 292)];
    self.inspectorCard.cornerRadius = 14.0;
    self.inspectorCard.delegate = self;
    [self.cards addObject:self.inspectorCard];
    [canvas addSubview:self.inspectorCard];

    [self.inspectorCard addSubview:[self makeKicker:@"INSPECTOR" frame:NSMakeRect(14, 260, 78, 16)]];
    self.routeChip = [[NEFChipView alloc] initWithFrame:NSMakeRect(98, 257, 176, 22)];
    [self.routeChip setText:@"拖入 .NEF 即可验证" hasDot:YES tone:NEFSemanticToneIdle];
    [self.chips addObject:self.routeChip];
    [self.inspectorCard addSubview:self.routeChip];

    NEFActionButton *chooseBtn = [NEFActionButton buttonWithTitle:@"选择文件…" style:NEFButtonStyleMicro
                                                           target:self action:@selector(onChooseNEFClicked:)
                                                            frame:NSMakeRect(398, 257, 72, 22)];
    [self.actionButtons addObject:chooseBtn];
    [self.inspectorCard addSubview:chooseBtn];

    self.viewfinderView = [[NEFViewfinderView alloc] initWithFrame:NSMakeRect(14, 14, 176, 230)];
    [self.inspectorCard addSubview:self.viewfinderView];

    NSArray<NSString *> *kpiTitles = @[ @"PARSE", @"THUMB", @"DIRECT" ];
    NSMutableArray<NSTextField *> *kpiVals = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        CGFloat kx = 202.0 + (CGFloat)i * 92.0;
        NEFBentoCardView *kBox = [self makeCard:NSMakeRect(kx, 192, 84, 52) radius:9.0 recessed:YES];
        [self.inspectorCard addSubview:kBox];
        [kBox addSubview:[self makeKicker:kpiTitles[(NSUInteger)i] frame:NSMakeRect(8, 31, 68, 13)]];
        NSTextField *kv = [self makeLabel:@"-- ms" font:NEFMonoFont(13.5, NSFontWeightBold)
                                    frame:NSMakeRect(8, 8, 68, 19) bucket:self.primaryLabels];
        [kBox addSubview:kv];
        [kpiVals addObject:kv];
    }
    self.kpiParseVal = kpiVals[0];
    self.kpiThumbVal = kpiVals[1];
    self.kpiPrevVal  = kpiVals[2];

    NEFBentoCardView *specBox = [self makeCard:NSMakeRect(202, 14, 268, 168) radius:10.0 recessed:YES];
    [self.inspectorCard addSubview:specBox];
    NSArray<NSString *> *specKeys = @[ @"FILE", @"BODY", @"FORMAT", @"COLOR", @"ORIENT", @"STREAMS" ];
    NSArray<NSString *> *specDefaults = @[
        @"等待拖入 .NEF / .NEFX",
        @"Z9 / Z8 / Z6III / Zf",
        @"HE★ · HLG · NEFX · NX 编辑",
        @"sRGB / Adobe RGB ICC",
        @"1–8 / HEIF irot+clap 修正",
        @"64KB 预读合并 · 零解码直通"
    ];
    NSMutableArray<NSTextField *> *sVals = [NSMutableArray array];
    for (int i = 0; i < 6; i++) {
        CGFloat rowY = 168.0 - 6.0 - (CGFloat)(i + 1) * 26.0;
        [specBox addSubview:[self makeKicker:specKeys[(NSUInteger)i] frame:NSMakeRect(10, rowY + 6, 58, 14)]];
        NSTextField *vl = [self makeLabel:specDefaults[(NSUInteger)i] font:NEFMonoFont(10.2, NSFontWeightRegular)
                                    frame:NSMakeRect(70, rowY + 5, 188, 16) bucket:self.secondaryLabels];
        vl.alignment = NSTextAlignmentRight;
        [specBox addSubview:vl];
        [sVals addObject:vl];
        if (i < 5) [specBox addSubview:[self makeDivider:NSMakeRect(10, rowY, 248, 1)]];
    }
    self.specValLabels = sVals;

    [self buildFloatingSettingsOverlayInCanvas:canvas];

    self.escKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                               handler:^NSEvent * _Nullable(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && strongSelf.settingsMenuOpen && event.keyCode == 53) {
            [strongSelf setSettingsMenuOpen:NO animated:YES];
            return nil;
        }
        return event;
    }];

    [self updateWindowAppearanceOverride];
    [self applyCurrentTheme];
}

- (void)buildFloatingSettingsOverlayInCanvas:(NSView *)canvas {
    __weak typeof(self) weakSelf = self;
    self.settingsOverlay = [[NEFSettingsOverlayView alloc] initWithFrame:canvas.bounds];
    self.settingsOverlay.hidden = YES;
    self.settingsOverlay.onRequestDismiss = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf setSettingsMenuOpen:NO animated:YES];
    };
    [canvas addSubview:self.settingsOverlay];

    NEFFloatingMenuCard *card = [[NEFFloatingMenuCard alloc] initWithFrame:NSMakeRect(474, 100, 268, 406)];
    self.settingsOverlay.menuCard = card;
    [self.settingsOverlay addSubview:card];

    [card addSubview:[self makeKicker:@"APPEARANCE · 外观主题" frame:NSMakeRect(14, 378, 240, 15)]];
    self.themeSegmented = [[NEFThemeSegmentedView alloc] initWithFrame:NSMakeRect(14, 340, 240, 30)];
    self.themeSegmented.selectedMode = self.themeMode;
    self.themeSegmented.onModeChanged = ^(NEFThemeMode mode) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf setThemeModeAndPersist:mode];
    };
    [card addSubview:self.themeSegmented];

    [card addSubview:[self makeDivider:NSMakeRect(14, 328, 240, 1)]];

    [card addSubview:[self makeLabel:@"缩略图格式微角标" font:NEFProFont(12.0, NSFontWeightMedium)
                               frame:NSMakeRect(14, 303, 180, 17) bucket:self.primaryLabels]];
    [card addSubview:[self makeLabel:@"右下角极简标注 HE★ · HLG · NEFX" font:NEFProFont(9.8, NSFontWeightRegular)
                               frame:NSMakeRect(14, 287, 198, 14) bucket:self.mutedLabels]];
    self.badgeToggleSwitch = [[NEFToggleSwitch alloc] initWithFrame:NSMakeRect(220, 295, 34, 19)];
    self.badgeToggleSwitch.target = self;
    self.badgeToggleSwitch.action = @selector(onToggleThumbnailBadgeClicked:);
    [card addSubview:self.badgeToggleSwitch];

    [card addSubview:[self makeLabel:@"高延迟卷省流加速" font:NEFProFont(12.0, NSFontWeightMedium)
                               frame:NSMakeRect(14, 257, 180, 17) bucket:self.primaryLabels]];
    [card addSubview:[self makeLabel:@"NAS / SMB 优先读取轻量预览流" font:NEFProFont(9.8, NSFontWeightRegular)
                               frame:NSMakeRect(14, 241, 198, 14) bucket:self.mutedLabels]];
    self.remoteFastToggleSwitch = [[NEFToggleSwitch alloc] initWithFrame:NSMakeRect(220, 249, 34, 19)];
    self.remoteFastToggleSwitch.target = self;
    self.remoteFastToggleSwitch.action = @selector(onToggleRemoteFastModeClicked:);
    [card addSubview:self.remoteFastToggleSwitch];

    [card addSubview:[self makeLabel:@"开机静默自启" font:NEFProFont(12.0, NSFontWeightMedium)
                               frame:NSMakeRect(14, 211, 160, 17) bucket:self.primaryLabels]];
    [card addSubview:[self makeLabel:@"仅驻留右上角菜单栏，不弹主窗" font:NEFProFont(9.8, NSFontWeightRegular)
                               frame:NSMakeRect(14, 195, 194, 14) bucket:self.mutedLabels]];
    self.loginToggleSwitch = [[NEFToggleSwitch alloc] initWithFrame:NSMakeRect(220, 203, 34, 19)];
    self.loginToggleSwitch.target = self;
    self.loginToggleSwitch.action = @selector(onToggleLaunchAtLoginClicked:);
    [card addSubview:self.loginToggleSwitch];

    [card addSubview:[self makeDivider:NSMakeRect(14, 185, 240, 1)]];
    [card addSubview:[self makeKicker:@"SYSTEM · 维护与设置" frame:NSMakeRect(14, 162, 240, 14)]];

    NEFMenuActionRow *rExt  = [NEFMenuActionRow rowWithTitle:@"系统设置 → 快速查看扩展" icon:NEFMenuIconExtensions
                                                 destructive:NO target:self action:@selector(onMenuOpenSettingsClicked:)
                                                       frame:NSMakeRect(10, 126, 248, 30)];
    NEFMenuActionRow *rRef  = [NEFMenuActionRow rowWithTitle:@"清空缓存并刷新访达" icon:NEFMenuIconRefresh
                                                 destructive:NO target:self action:@selector(onMenuRefreshFinderClicked:)
                                                       frame:NSMakeRect(10, 94, 248, 30)];
    NEFMenuActionRow *rLog  = [NEFMenuActionRow rowWithTitle:@"系统开机启动项设置…" icon:NEFMenuIconLoginItems
                                                 destructive:NO target:self action:@selector(onMenuOpenLoginItemsClicked:)
                                                       frame:NSMakeRect(10, 62, 248, 30)];
    NEFMenuActionRow *rQuit = [NEFMenuActionRow rowWithTitle:@"退出 NEFQuickLook" icon:NEFMenuIconQuit
                                                 destructive:YES target:self action:@selector(onQuitClicked:)
                                                       frame:NSMakeRect(10, 14, 248, 30)];
    [card addSubview:rExt];
    [card addSubview:rRef];
    [card addSubview:rLog];
    [card addSubview:[self makeDivider:NSMakeRect(14, 52, 240, 1)]];
    [card addSubview:rQuit];
    [self.menuRows addObjectsFromArray:@[ rExt, rRef, rLog, rQuit ]];
}

#pragma mark - Floating Settings Menu Animation

- (void)onToggleSettingsMenuClicked:(id)sender {
    (void)sender;
    [self setSettingsMenuOpen:!self.settingsMenuOpen animated:YES];
}

- (void)setSettingsMenuOpen:(BOOL)open animated:(BOOL)animated {
    if (!self.settingsOverlay) return;
    self.settingsMenuOpen = open;
    self.settingsBtn.menuActive = open;
    NSUInteger token = ++_menuAnimToken;

    CALayer *scrimLayer = self.settingsOverlay.layer;
    CALayer *cardLayer  = self.settingsOverlay.menuCard.layer;

    if (open) {
        SMAppServiceStatus ls = [SMAppService mainAppService].status;
        [self.badgeToggleSwitch setOn:NEFPrefsThumbnailBadgeEnabled() animated:NO];
        [self.remoteFastToggleSwitch setOn:NEFPrefsRemoteVolumeFastMode() animated:NO];
        [self.loginToggleSwitch setOn:(ls == SMAppServiceStatusEnabled) animated:NO];
        self.themeSegmented.selectedMode = self.themeMode;

        self.settingsOverlay.hidden = NO;
        [scrimLayer removeAllAnimations];
        [cardLayer removeAllAnimations];

        if (!animated) {
            scrimLayer.opacity = 1.0f;
            cardLayer.opacity = 1.0f;
            cardLayer.transform = CATransform3DIdentity;
            return;
        }

        CGRect f = cardLayer.frame;
        CGFloat cx = f.size.width * 0.5, cy = f.size.height * 0.5;
        CATransform3D startT = CATransform3DIdentity;
        startT = CATransform3DTranslate(startT, cx, cy, 0);
        startT = CATransform3DTranslate(startT, 0, 8.0, 0);
        startT = CATransform3DScale(startT, 0.96, 0.96, 1.0);
        startT = CATransform3DTranslate(startT, -cx, -cy, 0);

        CAMediaTimingFunction *easeOut = [CAMediaTimingFunction functionWithControlPoints:0.16f :1.0f :0.3f :1.0f];

        CABasicAnimation *scrimAnim = [CABasicAnimation animationWithKeyPath:@"opacity"];
        scrimAnim.fromValue = @(0.0); scrimAnim.toValue = @(1.0);
        scrimAnim.duration = 0.16; scrimAnim.timingFunction = easeOut;

        CABasicAnimation *opAnim = [CABasicAnimation animationWithKeyPath:@"opacity"];
        opAnim.fromValue = @(0.0); opAnim.toValue = @(1.0);
        opAnim.duration = 0.18; opAnim.timingFunction = easeOut;

        CABasicAnimation *trAnim = [CABasicAnimation animationWithKeyPath:@"transform"];
        trAnim.fromValue = [NSValue valueWithCATransform3D:startT];
        trAnim.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
        trAnim.duration = 0.19; trAnim.timingFunction = easeOut;

        scrimLayer.opacity = 1.0f;
        cardLayer.opacity = 1.0f;
        cardLayer.transform = CATransform3DIdentity;
        [scrimLayer addAnimation:scrimAnim forKey:@"fadeIn"];
        [cardLayer addAnimation:opAnim forKey:@"cardFadeIn"];
        [cardLayer addAnimation:trAnim forKey:@"cardDropIn"];
    } else {
        if (self.settingsOverlay.hidden) return;
        [scrimLayer removeAllAnimations];
        [cardLayer removeAllAnimations];

        if (!animated) {
            self.settingsOverlay.hidden = YES;
            scrimLayer.opacity = 0.0f;
            cardLayer.opacity = 0.0f;
            cardLayer.transform = CATransform3DIdentity;
            return;
        }

        CGRect f = cardLayer.frame;
        CGFloat cx = f.size.width * 0.5, cy = f.size.height * 0.5;
        CATransform3D endT = CATransform3DIdentity;
        endT = CATransform3DTranslate(endT, cx, cy, 0);
        endT = CATransform3DTranslate(endT, 0, 6.0, 0);
        endT = CATransform3DScale(endT, 0.97, 0.97, 1.0);
        endT = CATransform3DTranslate(endT, -cx, -cy, 0);

        CAMediaTimingFunction *easeIn = [CAMediaTimingFunction functionWithControlPoints:0.4f :0.0f :1.0f :1.0f];

        [CATransaction begin];
        [CATransaction setCompletionBlock:^{
            if (self->_menuAnimToken == token && !self.settingsMenuOpen) {
                self.settingsOverlay.hidden = YES;
                cardLayer.transform = CATransform3DIdentity;
            }
        }];
        CABasicAnimation *scrimAnim = [CABasicAnimation animationWithKeyPath:@"opacity"];
        scrimAnim.fromValue = @(1.0); scrimAnim.toValue = @(0.0);
        scrimAnim.duration = 0.13; scrimAnim.timingFunction = easeIn;

        CABasicAnimation *opAnim = [CABasicAnimation animationWithKeyPath:@"opacity"];
        opAnim.fromValue = @(1.0); opAnim.toValue = @(0.0);
        opAnim.duration = 0.13; opAnim.timingFunction = easeIn;

        CABasicAnimation *trAnim = [CABasicAnimation animationWithKeyPath:@"transform"];
        trAnim.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
        trAnim.toValue = [NSValue valueWithCATransform3D:endT];
        trAnim.duration = 0.13; trAnim.timingFunction = easeIn;

        scrimLayer.opacity = 0.0f;
        cardLayer.opacity = 0.0f;
        cardLayer.transform = endT;
        [scrimLayer addAnimation:scrimAnim forKey:@"fadeOut"];
        [cardLayer addAnimation:opAnim forKey:@"cardFadeOut"];
        [cardLayer addAnimation:trAnim forKey:@"cardDropOut"];
        [CATransaction commit];
    }
}

#pragma mark - Live Telemetry & Dynamic Extension Refresh

- (void)refreshAllTelemetryAndStatus {
    bool expected = false;
    if (!atomic_compare_exchange_strong(&_refreshInFlight, &expected, true)) return;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NEFExtensionSnapshot *extSnap = NEFInspectExtensions();
            NEFTelemetryData tel = NEFCollectTelemetry(extSnap.competitors);

            dispatch_async(dispatch_get_main_queue(), ^{
                self.competitors = extSnap.competitors;
                self.anyCompetitorActive = extSnap.anyCompetitorEnabled;

                double memRatio = (tel.sysMemTotalGB > 0.1) ? (tel.sysMemUsedGB / tel.sysMemTotalGB) : 0.0;
                double diskUsedRatio = (tel.diskTotalGB > 1.0)
                    ? ((tel.diskTotalGB - tel.diskAvailGB) / tel.diskTotalGB) : 0.0;

                BOOL healthy = (!extSnap.anyCompetitorEnabled &&
                                extSnap.thumbState == NEFExtStateEnabled &&
                                extSnap.previewState == NEFExtStateEnabled);
                self.menuStatusItem.title = healthy ? @"NEFQuickLook · 已接管 .NEF"
                                                    : @"NEFQuickLook · 待启用或存在冲突";
                self.menuTelemetryItem.title = [NSString stringWithFormat:@"内存 %.0f%% (NEF %.0fM) · 剩 %.0f GB",
                                                memRatio * 100.0, tel.nefExtMemMB, tel.diskAvailGB];

                if (self.window) {
                    NEFTheme *t = self.currentTheme;

                    self.memPctLabel.attributedStringValue =
                        NEFTrackedString([NSString stringWithFormat:@"%.0f%%", memRatio * 100.0],
                                         NEFMonoFont(28.0, NSFontWeightBold), t.inkPrimary, -0.8, NSTextAlignmentLeft);
                    self.memDetailLabel.stringValue = [NSString stringWithFormat:@"%.1f / %.0f GB",
                                                       tel.sysMemUsedGB, tel.sysMemTotalGB];
                    self.memMeter.progress = (CGFloat)memRatio;
                    if (tel.nefExtMemMB > 0.1) {
                        [self.memChip setText:[NSString stringWithFormat:@"NEF %.0f MB", tel.nefExtMemMB]
                                       hasDot:YES tone:NEFSemanticToneOK];
                    } else {
                        [self.memChip setText:@"NEF 休眠 0M" hasDot:YES tone:NEFSemanticToneIdle];
                    }
                    self.memFootLeft.stringValue  = [NSString stringWithFormat:@"QL 服务 %.0f MB", tel.qlServiceMemMB];
                    self.memFootRight.stringValue = [NSString stringWithFormat:@"宿主 %.0f MB", tel.hostMemMB];

                    self.diskPctLabel.attributedStringValue =
                        NEFTrackedString([NSString stringWithFormat:@"%.0f%%", diskUsedRatio * 100.0],
                                         NEFMonoFont(28.0, NSFontWeightBold), t.inkPrimary, -0.8, NSTextAlignmentLeft);
                    self.diskAvailLabel.stringValue = [NSString stringWithFormat:@"剩 %.0f GB", tel.diskAvailGB];
                    self.diskMeter.progress = (CGFloat)diskUsedRatio;
                    self.diskFootLeft.stringValue = [NSString stringWithFormat:@"QL 缓存 %.1f MB", tel.qlCacheMB];

                    BOOL allReady = (healthy && !tel.competitorAlive);
                    if (allReady) {
                        self.extTagTone = NEFSemanticToneOK;
                        self.extStateTag.attributedStringValue =
                            NEFTrackedString(@"READY", NEFMonoFont(10.0, NSFontWeightBold), [t colorForTone:self.extTagTone], 0.8, NSTextAlignmentRight);
                    } else if (extSnap.anyCompetitorEnabled || tel.competitorAlive) {
                        self.extTagTone = NEFSemanticToneWarn;
                        self.extStateTag.attributedStringValue =
                            NEFTrackedString(@"CONFLICT", NEFMonoFont(10.0, NSFontWeightBold), [t colorForTone:self.extTagTone], 0.8, NSTextAlignmentRight);
                    } else {
                        self.extTagTone = NEFSemanticToneIdle;
                        self.extStateTag.attributedStringValue =
                            NEFTrackedString(@"SETUP", NEFMonoFont(10.0, NSFontWeightBold), [t colorForTone:self.extTagTone], 0.8, NSTextAlignmentRight);
                    }

                    if (extSnap.thumbState == NEFExtStateEnabled) {
                        self.thumbDot.tone = NEFSemanticToneOK;
                        self.thumbStateLabel.stringValue = tel.nefThumbAlive ? @"运行中" : @"已启用";
                    } else if (extSnap.thumbState == NEFExtStateDisabled) {
                        self.thumbDot.tone = NEFSemanticToneWarn;
                        self.thumbStateLabel.stringValue = @"需勾选";
                    } else {
                        self.thumbDot.tone = NEFSemanticToneIdle;
                        self.thumbStateLabel.stringValue = @"未注册";
                    }

                    if (extSnap.previewState == NEFExtStateEnabled) {
                        if (extSnap.anyCompetitorPreviewEnabled) {
                            self.prevDot.tone = NEFSemanticToneWarn;
                            self.prevStateLabel.stringValue = @"被抢占";
                        } else {
                            self.prevDot.tone = NEFSemanticToneOK;
                            self.prevStateLabel.stringValue = tel.nefPrevAlive ? @"运行中" : @"已启用";
                        }
                    } else if (extSnap.previewState == NEFExtStateDisabled) {
                        self.prevDot.tone = NEFSemanticToneWarn;
                        self.prevStateLabel.stringValue = @"需勾选";
                    } else {
                        self.prevDot.tone = NEFSemanticToneIdle;
                        self.prevStateLabel.stringValue = @"未注册";
                    }

                    self.compNameLabel.stringValue = extSnap.competitorDisplayTitle;
                    if (!extSnap.hasCompetitors) {
                        self.compDot.tone = NEFSemanticToneOK;
                        self.compStateLabel.frame = NSMakeRect(128, 19, 91, 17);
                        self.compStateLabel.stringValue = @"无冲突";
                        self.toggleCompBtn.hidden = YES;
                    } else if (extSnap.anyCompetitorEnabled) {
                        self.compDot.tone = NEFSemanticToneErr;
                        self.compStateLabel.frame = NSMakeRect(120, 19, 52, 17);
                        self.compStateLabel.stringValue = @"抢占中";
                        self.toggleCompBtn.title = @"暂停";
                        self.toggleCompBtn.hidden = NO;
                        [self.toggleCompBtn setNeedsDisplay:YES];
                    } else if (tel.competitorAlive) {
                        self.compDot.tone = NEFSemanticToneWarn;
                        self.compStateLabel.frame = NSMakeRect(120, 19, 52, 17);
                        self.compStateLabel.stringValue = [NSString stringWithFormat:@"%.0fM", tel.competitorMemMB];
                        self.toggleCompBtn.title = @"恢复";
                        self.toggleCompBtn.hidden = NO;
                        [self.toggleCompBtn setNeedsDisplay:YES];
                    } else {
                        self.compDot.tone = NEFSemanticToneIdle;
                        self.compStateLabel.frame = NSMakeRect(120, 19, 52, 17);
                        self.compStateLabel.stringValue = @"已让位";
                        self.toggleCompBtn.title = @"恢复";
                        self.toggleCompBtn.hidden = NO;
                        [self.toggleCompBtn setNeedsDisplay:YES];
                    }
                }
                atomic_store(&_refreshInFlight, false);
            });
        }
    });
}

#pragma mark - User Actions

- (void)onMenuOpenSettingsClicked:(id)sender   { [self setSettingsMenuOpen:NO animated:YES]; [self onOpenSettingsClicked:sender]; }
- (void)onMenuRefreshFinderClicked:(id)sender  { [self setSettingsMenuOpen:NO animated:YES]; [self onRefreshFinderClicked:sender]; }
- (void)onMenuOpenLoginItemsClicked:(id)sender { [self setSettingsMenuOpen:NO animated:YES]; [self onOpenLoginItemsClicked:sender]; }

- (void)onOpenLoginItemsClicked:(id)sender {
    (void)sender;
    [SMAppService openSystemSettingsLoginItems];
    [self setConsoleStatus:@"已打开登录项设置" tone:NEFSemanticToneAccent];
}

- (void)onToggleThumbnailBadgeClicked:(id)sender {
    (void)sender;
    BOOL next = !NEFPrefsThumbnailBadgeEnabled();
    NEFPrefsSetThumbnailBadgeEnabled(next);
    self.menuBadgeToggle.state = next ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.badgeToggleSwitch) [self.badgeToggleSwitch setOn:next animated:YES];

    NSArray<NEFCompetingExtension *> *comps = [self.competitors copy];
    [self setConsoleStatus:(next ? @"SYNC · 已开启微角标，刷新缓存…" : @"SYNC · 已关闭微角标，刷新缓存…")
                      tone:NEFSemanticToneAccent];

    if (self.lastInspectedURL) {
        [self inspectNEFFileAtURL:self.lastInspectedURL];
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NEFRestartQuickLookDaemons(YES, comps);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setConsoleStatus:(next ? @"READY · 微角标已开启（访达已刷新）" : @"READY · 微角标已关闭（访达已刷新）")
                              tone:NEFSemanticToneOK];
            [self refreshAllTelemetryAndStatus];
        });
    });
}

- (void)onToggleRemoteFastModeClicked:(id)sender {
    (void)sender;
    BOOL next = !NEFPrefsRemoteVolumeFastMode();
    NEFPrefsSetRemoteVolumeFastMode(next);
    self.menuRemoteFastToggle.state = next ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.remoteFastToggleSwitch) [self.remoteFastToggleSwitch setOn:next animated:YES];
    [self setConsoleStatus:(next ? @"READY · NAS 省流加速已开启" : @"READY · NAS 省流加速已关闭")
                      tone:NEFSemanticToneOK];
}

- (void)onToggleLaunchAtLoginClicked:(id)sender {
    (void)sender;
    SMAppService *svc = [SMAppService mainAppService];
    NSError *err = nil;
    if (svc.status == SMAppServiceStatusEnabled) {
        [svc unregisterAndReturnError:&err];
    } else if (![svc registerAndReturnError:&err]) {
        [SMAppService openSystemSettingsLoginItems];
    }
    BOOL enabled = (svc.status == SMAppServiceStatusEnabled);
    self.menuLoginItemToggle.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.loginToggleSwitch) [self.loginToggleSwitch setOn:enabled animated:YES];
    [self setConsoleStatus:(enabled ? @"开机静默自启已开启" : @"开机自启已关闭") tone:NEFSemanticToneOK];
}

- (void)onTakeoverClicked:(id)sender {
    (void)sender;
    [self setSettingsMenuOpen:NO animated:YES];

    NSString *pluginsDir = [NSBundle mainBundle].builtInPlugInsPath;
    NSString *thumbPath  = [pluginsDir stringByAppendingPathComponent:@"NEFThumbnailExtension.appex"];
    NSString *prevPath   = [pluginsDir stringByAppendingPathComponent:@"NEFPreviewExtension.appex"];
    NSString *appPath    = [NSBundle mainBundle].bundlePath;
    NSArray<NEFCompetingExtension *> *comps = [self.competitors copy];

    [self setConsoleStatus:@"SYNC · 正在接管 .NEF…" tone:NEFSemanticToneAccent];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int st = 0;
        NSFileManager *fm = [NSFileManager defaultManager];
        NEFRunCommand(@"/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                      @[@"-f", appPath], &st);

        /* Dynamically pause every discovered third-party Nikon RAW Quick Look extension */
        NSArray<NEFCompetingExtension *> *latestComps = comps.count > 0 ? comps : NEFInspectExtensions().competitors;
        for (NEFCompetingExtension *c in latestComps) {
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-e", @"ignore", @"-i", c.bundleID], &st);
        }

        if ([fm fileExistsAtPath:thumbPath]) {
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-a", thumbPath], &st);
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-e", @"use", @"-i", kNEFThumbnailBundleID], &st);
        }
        if ([fm fileExistsAtPath:prevPath]) {
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-a", prevPath], &st);
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-e", @"use", @"-i", kNEFPreviewBundleID], &st);
        }

        NEFRestartQuickLookDaemons(NO, latestComps);

        dispatch_async(dispatch_get_main_queue(), ^{
            [self setConsoleStatus:@"READY · 已完成接管" tone:NEFSemanticToneOK];
            [self refreshAllTelemetryAndStatus];
        });
    });
}

- (void)onOpenSettingsClicked:(id)sender {
    (void)sender;
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.LoginItems-Settings.extension"];
    if (![[NSWorkspace sharedWorkspace] openURL:url]) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.ExtensionsPreferences"]];
    }
    [self setConsoleStatus:@"已打开系统快速查看设置" tone:NEFSemanticToneAccent];
}

- (void)onClearCacheOnlyClicked:(id)sender {
    (void)sender;
    NSArray<NEFCompetingExtension *> *comps = [self.competitors copy];
    [self setConsoleStatus:@"SYNC · 正在清空缓存…" tone:NEFSemanticToneAccent];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NEFRestartQuickLookDaemons(NO, comps);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setConsoleStatus:@"READY · 缩略图缓存已清空" tone:NEFSemanticToneOK];
            [self refreshAllTelemetryAndStatus];
        });
    });
}

- (void)onRefreshFinderClicked:(id)sender {
    (void)sender;
    NSArray<NEFCompetingExtension *> *comps = [self.competitors copy];
    [self setConsoleStatus:@"SYNC · 正在刷新访达…" tone:NEFSemanticToneAccent];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NEFRestartQuickLookDaemons(YES, comps);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setConsoleStatus:@"READY · 访达已热重载" tone:NEFSemanticToneOK];
            [self refreshAllTelemetryAndStatus];
        });
    });
}

- (void)onToggleCompetitorsClicked:(id)sender {
    (void)sender;
    BOOL shouldEnable = !self.anyCompetitorActive;
    NSArray<NEFCompetingExtension *> *comps = [self.competitors copy];
    [self setConsoleStatus:(shouldEnable ? @"SYNC · 正在恢复竞争扩展…" : @"SYNC · 正在暂停竞争扩展…")
                      tone:NEFSemanticToneAccent];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int st = 0;
        NSString *action = shouldEnable ? @"use" : @"ignore";
        for (NEFCompetingExtension *c in comps) {
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-e", action, @"-i", c.bundleID], &st);
        }
        if (!shouldEnable) {
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-e", @"use", @"-i", kNEFThumbnailBundleID], &st);
            NEFRunCommand(@"/usr/bin/pluginkit", @[@"-e", @"use", @"-i", kNEFPreviewBundleID], &st);
        }
        NEFRestartQuickLookDaemons(NO, comps);

        dispatch_async(dispatch_get_main_queue(), ^{
            [self setConsoleStatus:(shouldEnable ? @"已恢复第三方 RAW 扩展" : @"READY · 冲突扩展已让位")
                              tone:(shouldEnable ? NEFSemanticToneWarn : NEFSemanticToneOK)];
            [self refreshAllTelemetryAndStatus];
        });
    });
}

- (void)onChooseNEFClicked:(id)sender {
    (void)sender;
    [self setSettingsMenuOpen:NO animated:YES];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    panel.prompt = @"测速并验证路由";
    NSMutableArray<UTType *> *allowed = [NSMutableArray array];
    for (NSString *ext in @[ @"nef", @"nrw", @"nefx" ]) {
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [allowed addObject:t];
    }
    if (allowed.count > 0) panel.allowedContentTypes = allowed;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL) {
            [self inspectNEFFileAtURL:panel.URL];
        }
    }];
}

- (void)dropZoneDidReceiveFileURL:(NSURL *)fileURL {
    [self setSettingsMenuOpen:NO animated:YES];
    [self inspectNEFFileAtURL:fileURL];
}

- (void)inspectNEFFileAtURL:(NSURL *)fileURL {
    self.lastInspectedURL = fileURL;
    [self.routeChip setText:@"正在解析与校验路由…" hasDot:YES tone:NEFSemanticToneAccent];
    NSArray<NEFCompetingExtension *> *comps = [self.competitors copy];
    BOOL showBadgePreview = NEFPrefsThumbnailBadgeEnabled();
    BOOL remoteFast = NEFPrefsRemoteVolumeFastMode();

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            double t0 = NEFNowMilliseconds();
            nef_metadata_t meta;
            int rc = nef_parse_file(fileURL.fileSystemRepresentation, &meta);
            double tParse = NEFNowMilliseconds() - t0;

            if (rc != 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.hasInspectedFile = NO;
                    self.viewfinderView.photoImage = nil;
                    self.viewfinderView.cameraTag = @"";
                    self.viewfinderView.dimTag = @"";
                    [self.routeChip setText:@"非有效 TIFF / NEF 文件" hasDot:YES tone:NEFSemanticToneErr];
                    self.specValLabels[0].stringValue = fileURL.lastPathComponent ?: @"--";
                    self.specValLabels[1].stringValue = @"解析失败";
                });
                return;
            }

            double tThumb0 = NEFNowMilliseconds();
            CGSize thumbOriented = CGSizeZero;
            BOOL thumbIsHEIF = NO;
            BOOL isRemoteVol = NO;
            nef_metadata_t thumbMeta;
            memset(&thumbMeta, 0, sizeof(thumbMeta));
            NSData *thumbData = NEFExtractPreviewDataWithOptions(fileURL, NO, 512, remoteFast,
                                                                 &thumbOriented, &thumbIsHEIF,
                                                                 &isRemoteVol, &thumbMeta);
            CGImageRef cgThumb = thumbData ? NEFCreateDownsampledThumbnailForFormat(thumbData, thumbIsHEIF, 512) : NULL;
            double tThumb = NEFNowMilliseconds() - tThumb0;

            double tPrev0 = NEFNowMilliseconds();
            CGSize prevOriented = CGSizeZero;
            BOOL prevIsHEIF = NO;
            NSData *prevData = NEFExtractPreviewDataWithOptions(fileURL, YES, 0, NO,
                                                                &prevOriented, &prevIsHEIF,
                                                                NULL, NULL);
            double tPrev = NEFNowMilliseconds() - tPrev0;

            QLThumbnailGenerationRequest *qlReq = [[QLThumbnailGenerationRequest alloc]
                initWithFileAtURL:fileURL
                             size:CGSizeMake(256, 256)
                            scale:2.0
              representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            __block double tSystemQL = -1.0;
            double tSys0 = NEFNowMilliseconds();
            [[QLThumbnailGenerator sharedGenerator] generateBestRepresentationForRequest:qlReq
                                                                       completionHandler:^(QLThumbnailRepresentation *rep, NSError *err) {
                (void)err;
                if (rep) tSystemQL = NEFNowMilliseconds() - tSys0;
                dispatch_semaphore_signal(sem);
            }];
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC));

            BOOL nefRunning = NEFIsProcessRunningByPathSubstring("NEFThumbnailExtension.appex");
            BOOL compRunning = NO;
            for (NEFCompetingExtension *c in comps) {
                if (c.appexPath.length > 0 && NEFIsProcessRunningByPathSubstring(c.appexPath.UTF8String)) {
                    compRunning = YES;
                    break;
                }
            }

            NSImage *nsImg = nil;
            if (cgThumb) {
                size_t tw = CGImageGetWidth(cgThumb), th = CGImageGetHeight(cgThumb);
                if (showBadgePreview && tw >= 96 && th >= 96) {
                    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                    CGContextRef bctx = CGBitmapContextCreate(NULL, tw, th, 8, tw * 4, cs,
                                                              kCGImageAlphaPremultipliedLast);
                    if (bctx) {
                        CGContextDrawImage(bctx, CGRectMake(0, 0, (CGFloat)tw, (CGFloat)th), cgThumb);
                        NEFBadgeKind bk = NEFBadgeKindForMetadata(&thumbMeta, thumbIsHEIF, fileURL);
                        NEFDrawFormatBadgeInContext(bctx, (CGFloat)tw, (CGFloat)th, tw, th, bk);
                        CGImageRef badged = CGBitmapContextCreateImage(bctx);
                        if (badged) {
                            nsImg = [[NSImage alloc] initWithCGImage:badged size:NSMakeSize(tw, th)];
                            CGImageRelease(badged);
                        }
                        CGContextRelease(bctx);
                    }
                    if (cs) CGColorSpaceRelease(cs);
                }
                if (!nsImg) {
                    nsImg = [[NSImage alloc] initWithCGImage:cgThumb size:NSMakeSize(tw, th)];
                }
                CGImageRelease(cgThumb);
            }

            NSString *csStr = @"sRGB";
            if (prevIsHEIF) csStr = @"HLG 10-bit HEIF";
            else if (meta.color_space == NEF_COLORSPACE_ADOBE_RGB) csStr = @"Adobe RGB · ICC 注入";
            else if (meta.color_space == NEF_COLORSPACE_EMBEDDED_ICC) csStr = @"内嵌 0x8773 ICC";

            int prevIdx = nef_select_for_preview(&meta);
            NSString *oriNote = @"正常";
            if (prevIdx >= 0 && meta.candidates[prevIdx].is_heif) {
                const nef_jpeg_candidate_t *hc = &meta.candidates[prevIdx];
                NSMutableArray<NSString *> *parts = [NSMutableArray array];
                if (hc->has_heif_irot) {
                    [parts addObject:[NSString stringWithFormat:@"irot %u°", (unsigned)hc->heif_irot * 90U]];
                }
                if (hc->has_heif_clap) {
                    [parts addObject:[NSString stringWithFormat:@"clap %ux%u", hc->clap_width, hc->clap_height]];
                }
                oriNote = parts.count > 0 ? [parts componentsJoinedByString:@" · "] : @"HEIF 原生方向";
            } else if (meta.orientation == 6) oriNote = @"90° CW 竖拍修正";
            else if (meta.orientation == 8) oriNote = @"270° CW 竖拍修正";
            else if (meta.orientation == 3) oriNote = @"180° 翻转修正";

            NSMutableArray<NSString *> *streams = [NSMutableArray array];
            for (size_t i = 0; i < meta.candidate_count && i < 3; i++) {
                const nef_jpeg_candidate_t *c = &meta.candidates[i];
                [streams addObject:[NSString stringWithFormat:@"%ux%u%s%s",
                                    c->width, c->height,
                                    c->is_heif ? "(HEIF)" : "",
                                    c->is_edited_preview ? "*" : ""]];
            }

            NSString *modelStr = meta.model[0] ? [NSString stringWithUTF8String:meta.model] : @"Nikon";
            NSString *shortModel = [modelStr stringByReplacingOccurrencesOfString:@"NIKON " withString:@""];
            NSString *compStr = [NSString stringWithUTF8String:nef_compression_name(meta.nef_compression, meta.raw_compression)];
            if (thumbMeta.is_pixel_shift) {
                compStr = [NSString stringWithFormat:@"NEFX Pixel Shift · %@", compStr];
            } else if (meta.is_nx_edited) {
                compStr = [NSString stringWithFormat:@"NX Edited · %@", compStr];
            }
            NSString *fileStr = [NSString stringWithFormat:@"%@ · %.1f MB",
                                 fileURL.lastPathComponent, (double)meta.file_size / (1024.0 * 1024.0)];
            NSString *oriStr  = [NSString stringWithFormat:@"%u · %@", meta.orientation, oriNote];
            NSString *streamStr = streams.count > 0 ? [streams componentsJoinedByString:@" · "] : @"ImageIO Fallback";
            if (tSystemQL >= 0) {
                streamStr = [NSString stringWithFormat:@"%@ (%u I/O · QL %.0fms%s)",
                             streamStr, meta.read_syscalls, tSystemQL, isRemoteVol ? " · NAS" : ""];
            } else {
                streamStr = [NSString stringWithFormat:@"%@ (%u I/O%s)",
                             streamStr, meta.read_syscalls, isRemoteVol ? " · NAS" : ""];
            }
            NSString *dimStr = prevData
                ? [NSString stringWithFormat:@"%.0f×%.0f", prevOriented.width, prevOriented.height]
                : @"";

            dispatch_async(dispatch_get_main_queue(), ^{
                NEFTheme *t = self.currentTheme;
                self.hasInspectedFile = YES;
                self.viewfinderView.cameraTag = shortModel;
                self.viewfinderView.dimTag = dimStr;
                self.viewfinderView.photoImage = nsImg;

                self.kpiParseVal.stringValue = [NSString stringWithFormat:@"%.2f ms", tParse];
                NEFUpdateAttributedColor(self.kpiParseVal, t.accentBright);
                self.kpiThumbVal.stringValue = [NSString stringWithFormat:@"%.1f ms", tThumb];
                self.kpiPrevVal.stringValue  = [NSString stringWithFormat:@"%.2f ms", tPrev];

                self.specValLabels[0].stringValue = fileStr;
                self.specValLabels[1].stringValue = modelStr;
                self.specValLabels[2].stringValue = compStr;
                self.specValLabels[3].stringValue = csStr;
                self.specValLabels[4].stringValue = oriStr;
                self.specValLabels[5].stringValue = streamStr;

                if (nefRunning && !compRunning) {
                    [self.routeChip setText:@"NEFQuickLook 接管中" hasDot:YES tone:NEFSemanticToneOK];
                } else if (compRunning && !nefRunning) {
                    [self.routeChip setText:@"仍由竞争插件接管" hasDot:YES tone:NEFSemanticToneErr];
                } else if (nefRunning && compRunning) {
                    [self.routeChip setText:@"请刷新访达清理旧进程" hasDot:YES tone:NEFSemanticToneWarn];
                } else {
                    [self.routeChip setText:@"已命中系统磁盘缓存" hasDot:YES tone:NEFSemanticToneAccent];
                }
                [self refreshAllTelemetryAndStatus];
            });
        }
    });
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NEFAppDelegate *delegate = [[NEFAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
