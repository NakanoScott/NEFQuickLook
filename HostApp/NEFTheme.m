#import "NEFTheme.h"

NSString * const kNEFThemeModeDefaultsKey = @"NEFThemeMode";

NSColor *NEFRGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [NSColor colorWithSRGBRed:r/255.0 green:g/255.0 blue:b/255.0 alpha:a];
}

NSFont *NEFMonoFont(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedSystemFontOfSize:size weight:weight];
}

NSFont *NEFProFont(CGFloat size, NSFontWeight weight) {
    return [NSFont systemFontOfSize:size weight:weight];
}

NSAttributedString *NEFTrackedString(NSString *text, NSFont *font, NSColor *color,
                                     CGFloat kern, NSTextAlignment align) {
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    return [[NSAttributedString alloc] initWithString:(text ?: @"") attributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSKernAttributeName: @(kern),
        NSParagraphStyleAttributeName: ps
    }];
}

void NEFUpdateAttributedColor(NSTextField *label, NSColor *color) {
    if (!label || !color) return;
    label.textColor = color;
    NSAttributedString *existing = label.attributedStringValue;
    if (existing.length > 0) {
        NSMutableAttributedString *mut = [existing mutableCopy];
        [mut addAttribute:NSForegroundColorAttributeName
                    value:color
                    range:NSMakeRange(0, mut.length)];
        label.attributedStringValue = mut;
    }
}

@implementation NEFTheme

+ (instancetype)obsidianTheme {
    static NEFTheme *t = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        t = [[NEFTheme alloc] init];
        t.isDark         = YES;
        t.canvasBg       = NEFRGBA(7,   10,  15,  1.0); /* #070A0F */
        t.cardStart      = NEFRGBA(16,  22,  33,  1.0); /* #101621 */
        t.cardEnd        = NEFRGBA(11,  15,  23,  1.0); /* #0B0F17 */
        t.menuBg         = NEFRGBA(14,  20,  30,  0.98);/* #0E141E */
        t.recessedBg     = NEFRGBA(8,   12,  18,  1.0); /* #080C12 */
        t.btnBg          = NEFRGBA(21,  30,  44,  1.0); /* #151E2C */
        t.btnHoverBg     = NEFRGBA(29,  41,  60,  1.0); /* #1D293C */
        t.btnBorder      = NEFRGBA(39,  53,  74,  1.0); /* #27354A */
        t.hairlineBorder = NEFRGBA(31,  43,  61,  1.0); /* #1F2B3D */
        t.dividerColor   = NEFRGBA(26,  36,  52,  1.0); /* #1A2434 */
        t.inkPrimary     = NEFRGBA(244, 247, 251, 1.0); /* #F4F7FB */
        t.inkSecondary   = NEFRGBA(148, 163, 184, 1.0); /* #94A3B8 */
        t.inkMuted       = NEFRGBA(100, 116, 139, 1.0); /* #64748B */
        t.accent         = NEFRGBA(77,  142, 255, 1.0); /* #4D8EFF */
        t.accentHover    = NEFRGBA(59,  130, 246, 1.0); /* #3B82F6 */
        t.accentBright   = NEFRGBA(96,  165, 250, 1.0); /* #60A5FA */
        t.accentDimBg    = NEFRGBA(27,  45,  75,  1.0); /* #1B2D4B */
        t.barNeutral     = NEFRGBA(138, 155, 178, 1.0); /* #8A9BB2 */
        t.barEmpty       = NEFRGBA(23,  32,  48,  1.0); /* #172030 */
        t.statusOK       = NEFRGBA(34,  197, 94,  1.0); /* #22C55E */
        t.statusWarn     = NEFRGBA(245, 158, 11,  1.0); /* #F59E0B */
        t.statusErr      = NEFRGBA(239, 68,  68,  1.0); /* #EF4444 */
        t.statusIdle     = NEFRGBA(100, 116, 139, 1.0); /* #64748B */
        t.nikonGold      = NEFRGBA(229, 169, 60,  1.0); /* #E5A93C */
        t.scrimColor     = NEFRGBA(2,   4,   8,   0.38);
    });
    return t;
}

+ (instancetype)titaniumTheme {
    static NEFTheme *t = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        t = [[NEFTheme alloc] init];
        t.isDark         = NO;
        t.canvasBg       = NEFRGBA(238, 242, 247, 1.0); /* #EEF2F7 */
        t.cardStart      = NEFRGBA(255, 255, 255, 1.0); /* #FFFFFF */
        t.cardEnd        = NEFRGBA(247, 249, 252, 1.0); /* #F7F9FC */
        t.menuBg         = NEFRGBA(253, 254, 255, 0.99);/* #FDFEFF */
        t.recessedBg     = NEFRGBA(235, 240, 246, 1.0); /* #EBF0F6 */
        t.btnBg          = NEFRGBA(229, 236, 245, 1.0); /* #E5ECF5 */
        t.btnHoverBg     = NEFRGBA(218, 228, 240, 1.0); /* #DAE4F0 */
        t.btnBorder      = NEFRGBA(205, 217, 231, 1.0); /* #CDD9E7 */
        t.hairlineBorder = NEFRGBA(212, 222, 233, 1.0); /* #D4DEE9 */
        t.dividerColor   = NEFRGBA(220, 228, 238, 1.0); /* #DCE4EE */
        t.inkPrimary     = NEFRGBA(15,  23,  42,  1.0); /* #0F172A */
        t.inkSecondary   = NEFRGBA(71,  85,  105, 1.0); /* #475569 */
        t.inkMuted       = NEFRGBA(100, 116, 139, 1.0); /* #64748B */
        t.accent         = NEFRGBA(37,  99,  235, 1.0); /* #2563EB */
        t.accentHover    = NEFRGBA(29,  78,  216, 1.0); /* #1D4ED8 */
        t.accentBright   = NEFRGBA(59,  130, 246, 1.0); /* #3B82F6 */
        t.accentDimBg    = NEFRGBA(224, 236, 255, 1.0); /* #E0ECFF */
        t.barNeutral     = NEFRGBA(100, 116, 139, 1.0); /* #64748B */
        t.barEmpty       = NEFRGBA(220, 228, 238, 1.0); /* #DCE4EE */
        t.statusOK       = NEFRGBA(22,  163, 74,  1.0); /* #16A34A */
        t.statusWarn     = NEFRGBA(217, 119, 6,   1.0); /* #D97706 */
        t.statusErr      = NEFRGBA(220, 38,  38,  1.0); /* #DC2626 */
        t.statusIdle     = NEFRGBA(148, 163, 184, 1.0); /* #94A3B8 */
        t.nikonGold      = NEFRGBA(194, 132, 16,  1.0); /* #C28410 */
        t.scrimColor     = NEFRGBA(15,  23,  42,  0.14);
    });
    return t;
}

- (NSColor *)colorForTone:(NEFSemanticTone)tone {
    switch (tone) {
        case NEFSemanticToneOK:     return self.statusOK;
        case NEFSemanticToneAccent: return self.accent;
        case NEFSemanticToneWarn:   return self.statusWarn;
        case NEFSemanticToneErr:    return self.statusErr;
        case NEFSemanticToneIdle:
        default:                    return self.statusIdle;
    }
}

@end
