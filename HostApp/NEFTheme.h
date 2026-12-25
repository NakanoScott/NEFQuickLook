#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const kNEFThemeModeDefaultsKey;

typedef NS_ENUM(NSInteger, NEFThemeMode) {
    NEFThemeModeSystem   = 0,
    NEFThemeModeObsidian = 1,
    NEFThemeModeTitanium = 2
};

typedef NS_ENUM(NSInteger, NEFSemanticTone) {
    NEFSemanticToneIdle   = 0,
    NEFSemanticToneOK     = 1,
    NEFSemanticToneAccent = 2,
    NEFSemanticToneWarn   = 3,
    NEFSemanticToneErr    = 4
};

@interface NEFTheme : NSObject
@property (nonatomic, assign) BOOL isDark;
@property (nonatomic, strong) NSColor *canvasBg;
@property (nonatomic, strong) NSColor *cardStart;
@property (nonatomic, strong) NSColor *cardEnd;
@property (nonatomic, strong) NSColor *menuBg;
@property (nonatomic, strong) NSColor *recessedBg;
@property (nonatomic, strong) NSColor *btnBg;
@property (nonatomic, strong) NSColor *btnHoverBg;
@property (nonatomic, strong) NSColor *btnBorder;
@property (nonatomic, strong) NSColor *hairlineBorder;
@property (nonatomic, strong) NSColor *dividerColor;
@property (nonatomic, strong) NSColor *inkPrimary;
@property (nonatomic, strong) NSColor *inkSecondary;
@property (nonatomic, strong) NSColor *inkMuted;
@property (nonatomic, strong) NSColor *accent;
@property (nonatomic, strong) NSColor *accentHover;
@property (nonatomic, strong) NSColor *accentBright;
@property (nonatomic, strong) NSColor *accentDimBg;
@property (nonatomic, strong) NSColor *barNeutral;
@property (nonatomic, strong) NSColor *barEmpty;
@property (nonatomic, strong) NSColor *statusOK;
@property (nonatomic, strong) NSColor *statusWarn;
@property (nonatomic, strong) NSColor *statusErr;
@property (nonatomic, strong) NSColor *statusIdle;
@property (nonatomic, strong) NSColor *nikonGold;
@property (nonatomic, strong) NSColor *scrimColor;

+ (instancetype)obsidianTheme;
+ (instancetype)titaniumTheme;
- (NSColor *)colorForTone:(NEFSemanticTone)tone;
@end

NSColor *NEFRGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a);
NSFont *NEFMonoFont(CGFloat size, NSFontWeight weight);
NSFont *NEFProFont(CGFloat size, NSFontWeight weight);

NSAttributedString *NEFTrackedString(NSString *text, NSFont *font, NSColor *color,
                                     CGFloat kern, NSTextAlignment align);

/**
 * Updates NSForegroundColorAttributeName in-place on an NSTextField's attributedStringValue
 * so theme switches take effect immediately on the current frame (no waiting for next refresh).
 */
void NEFUpdateAttributedColor(NSTextField *label, NSColor *color);

NS_ASSUME_NONNULL_END
