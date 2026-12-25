#import "NEFControls.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

#pragma mark - Minimalist Vector Template Status Bar Icon

NSImage *NEFCreateStatusBarIcon(void) {
    NSSize sz = NSMakeSize(18, 18);
    NSImage *img = [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect dstRect) {
        (void)dstRect;
        CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
        CGContextSetAllowsAntialiasing(ctx, true);
        CGContextSetShouldAntialias(ctx, true);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        [[NSColor blackColor] setStroke];
        [[NSColor blackColor] setFill];

        CGContextSetLineWidth(ctx, 1.35);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, 2.2, 12.6); CGContextAddLineToPoint(ctx, 2.2, 15.6); CGContextAddLineToPoint(ctx, 5.2, 15.6);
        CGContextMoveToPoint(ctx, 12.8, 15.6); CGContextAddLineToPoint(ctx, 15.8, 15.6); CGContextAddLineToPoint(ctx, 15.8, 12.6);
        CGContextMoveToPoint(ctx, 2.2, 5.4); CGContextAddLineToPoint(ctx, 2.2, 2.4); CGContextAddLineToPoint(ctx, 5.2, 2.4);
        CGContextMoveToPoint(ctx, 12.8, 2.4); CGContextAddLineToPoint(ctx, 15.8, 2.4); CGContextAddLineToPoint(ctx, 15.8, 5.4);
        CGContextStrokePath(ctx);

        CGContextSetLineWidth(ctx, 1.5);
        CGContextAddArc(ctx, 9.0, 9.0, 3.7, 0, M_PI * 2.0, 0);
        CGContextStrokePath(ctx);

        CGContextFillEllipseInRect(ctx, CGRectMake(8.1, 8.1, 1.8, 1.8));
        return YES;
    }];
    img.template = YES;
    return img;
}

#pragma mark - Appearance-Aware Root Canvas

@implementation NEFCanvasView
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    if (self.onEffectiveAppearanceChanged) {
        self.onEffectiveAppearanceChanged();
    }
}
@end

#pragma mark - Industrial Bento Card

@implementation NEFBentoCardView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _cornerRadius = 14.0;
        _theme = [NEFTheme obsidianTheme];
        self.wantsLayer = YES;
        self.layer.cornerRadius = _cornerRadius;
        self.layer.cornerCurve = kCACornerCurveContinuous;
    }
    return self;
}

- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }
- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
    self.layer.cornerRadius = cornerRadius;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    CGRect bounds = self.bounds;
    CGRect strokeRect = CGRectInset(bounds, 0.5, 0.5);

    NSBezierPath *fillPath = [NSBezierPath bezierPathWithRoundedRect:bounds
                                                             xRadius:self.cornerRadius
                                                             yRadius:self.cornerRadius];
    CGContextSaveGState(ctx);
    [fillPath addClip];

    if (self.recessed) {
        [self.theme.recessedBg setFill];
        NSRectFill(bounds);
    } else {
        NSGradient *grad = [[NSGradient alloc] initWithStartingColor:self.theme.cardStart
                                                         endingColor:self.theme.cardEnd];
        [grad drawInRect:bounds angle:-45.0];
    }
    CGContextRestoreGState(ctx);

    NSBezierPath *borderPath = [NSBezierPath bezierPathWithRoundedRect:strokeRect
                                                               xRadius:MAX(1.0, self.cornerRadius - 0.5)
                                                               yRadius:MAX(1.0, self.cornerRadius - 0.5)];
    borderPath.lineWidth = self.highlightBorder ? 1.5 : 1.0;
    [(self.highlightBorder ? self.theme.accent : self.theme.hairlineBorder) setStroke];
    [borderPath stroke];
}

@end

#pragma mark - Precision 24-Segment Hardware Meter

@implementation NEFSegmentedMeterView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
    }
    return self;
}

- (void)setProgress:(CGFloat)progress { _progress = MAX(0.0, MIN(1.0, progress)); [self setNeedsDisplay:YES]; }
- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    const NSInteger totalSegs = 24;
    CGFloat gap = 2.5;
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat segW = (w - gap * (totalSegs - 1)) / (CGFloat)totalSegs;
    NSInteger lit = (NSInteger)llround(self.progress * (CGFloat)totalSegs);
    if (self.progress > 0.005 && lit == 0) lit = 1;
    if (lit > totalSegs) lit = totalSegs;

    for (NSInteger i = 0; i < totalSegs; i++) {
        CGFloat x = (CGFloat)i * (segW + gap);
        NSRect r = NSMakeRect(x, 0.0, segW, h);
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:2.0 yRadius:2.0];
        if (i < lit) {
            if (self.useAccentColor) {
                [(i == lit - 1 ? self.theme.accentBright : self.theme.accent) setFill];
            } else {
                [self.theme.barNeutral setFill];
            }
        } else {
            [self.theme.barEmpty setFill];
        }
        [p fill];
    }
}

@end

#pragma mark - Recessed Status Chip

@implementation NEFChipView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _text = @"";
        _theme = [NEFTheme obsidianTheme];
        _cornerRadius = 6.0;
    }
    return self;
}

- (void)setText:(NSString *)text hasDot:(BOOL)hasDot tone:(NEFSemanticTone)tone {
    _text = [text copy] ?: @"";
    _hasDot = hasDot;
    _dotTone = tone;
    [self setNeedsDisplay:YES];
}

- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:self.cornerRadius yRadius:self.cornerRadius];
    [self.theme.recessedBg setFill];
    [p fill];
    [self.theme.hairlineBorder setStroke];
    p.lineWidth = 1.0;
    [p stroke];

    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    ps.alignment = self.hasDot ? NSTextAlignmentLeft : NSTextAlignmentCenter;

    NSDictionary *attrs = @{
        NSFontAttributeName: NEFMonoFont(10.0, NSFontWeightSemibold),
        NSForegroundColorAttributeName: self.theme.inkSecondary,
        NSParagraphStyleAttributeName: ps
    };
    NSSize ts = [self.text sizeWithAttributes:attrs];
    CGFloat ty = floor((self.bounds.size.height - ts.height) * 0.5);

    if (self.hasDot) {
        CGFloat dotD = 6.5;
        CGFloat totalW = dotD + 5.5 + MIN(ts.width, self.bounds.size.width - 14.0 - dotD);
        CGFloat startX = MAX(7.0, floor((self.bounds.size.width - totalW) * 0.5));
        [[self.theme colorForTone:self.dotTone] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(startX,
                                                           floor((self.bounds.size.height - dotD) * 0.5),
                                                           dotD, dotD)] fill];
        CGFloat tx = startX + dotD + 5.5;
        [self.text drawInRect:NSMakeRect(tx, ty, self.bounds.size.width - tx - 6.0, ts.height + 1.0)
               withAttributes:attrs];
    } else {
        [self.text drawInRect:NSMakeRect(5.0, ty, self.bounds.size.width - 10.0, ts.height + 1.0)
               withAttributes:attrs];
    }
}

@end

#pragma mark - Crisp Solid Status Dot

@implementation NEFStatusDotView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
        _tone = NEFSemanticToneIdle;
    }
    return self;
}

- (void)setTone:(NEFSemanticTone)tone { _tone = tone; [self setNeedsDisplay:YES]; }
- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[self.theme colorForTone:self.tone] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill];
}

@end

#pragma mark - Industrial Button

@implementation NEFActionButton

+ (instancetype)buttonWithTitle:(NSString *)title
                          style:(NEFButtonStyle)style
                         target:(nullable id)target
                         action:(nullable SEL)action
                          frame:(NSRect)frame {
    NEFActionButton *b = [[NEFActionButton alloc] initWithFrame:frame];
    b.title = title;
    b.style = style;
    b.target = target;
    b.action = action;
    b.bordered = NO;
    b.theme = [NEFTheme obsidianTheme];
    b.cornerRadius = (style == NEFButtonStyleMicro) ? 6.0 : 8.0;
    NSTrackingArea *ta = [[NSTrackingArea alloc]
        initWithRect:b.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect)
               owner:b
            userInfo:nil];
    [b addTrackingArea:ta];
    return b;
}

- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event  { (void)event; self.hovered = NO;  [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:self.cornerRadius yRadius:self.cornerRadius];

    NSColor *bg = nil, *border = nil, *fg = nil;
    NSFont *font = nil;

    if (self.style == NEFButtonStylePrimary) {
        bg = self.isHighlighted ? [self.theme.accentHover blendedColorWithFraction:0.18 ofColor:[NSColor blackColor]]
                                : (self.hovered ? self.theme.accentHover : self.theme.accent);
        fg = [NSColor whiteColor];
        font = NEFProFont(11.5, NSFontWeightSemibold);
    } else if (self.style == NEFButtonStyleMicro) {
        bg = self.hovered ? self.theme.btnHoverBg : self.theme.btnBg;
        border = self.theme.btnBorder;
        fg = self.hovered ? self.theme.inkPrimary : self.theme.inkSecondary;
        font = NEFProFont(10.0, NSFontWeightSemibold);
    } else {
        bg = self.hovered ? self.theme.btnHoverBg : self.theme.btnBg;
        border = self.theme.btnBorder;
        fg = self.theme.inkPrimary;
        font = NEFProFont(11.5, NSFontWeightSemibold);
    }

    [bg setFill];
    [p fill];
    if (border) {
        [border setStroke];
        p.lineWidth = 1.0;
        [p stroke];
    }

    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.alignment = NSTextAlignmentCenter;
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: fg,
        NSParagraphStyleAttributeName: ps
    };
    NSSize ts = [self.title sizeWithAttributes:attrs];
    CGFloat y = floor((self.bounds.size.height - ts.height) * 0.5);
    [self.title drawInRect:NSMakeRect(4.0, y, self.bounds.size.width - 8.0, ts.height + 1.0) withAttributes:attrs];
}

@end

#pragma mark - Vector Settings Icon Button

@implementation NEFSettingsIconButton

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.bordered = NO;
        self.title = @"";
        _theme = [NEFTheme obsidianTheme];
        NSTrackingArea *ta = [[NSTrackingArea alloc]
            initWithRect:self.bounds
                 options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect)
                   owner:self
                userInfo:nil];
        [self addTrackingArea:ta];
    }
    return self;
}

- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }
- (void)setMenuActive:(BOOL)menuActive { _menuActive = menuActive; [self setNeedsDisplay:YES]; }
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event  { (void)event; self.hovered = NO;  [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8.0 yRadius:8.0];

    NSColor *bg = self.menuActive ? self.theme.accentDimBg
                                  : (self.hovered ? self.theme.btnHoverBg : self.theme.btnBg);
    NSColor *border = self.menuActive ? self.theme.accent : self.theme.btnBorder;
    NSColor *iconCol = self.menuActive ? self.theme.accentBright
                                       : (self.hovered ? self.theme.inkPrimary : self.theme.inkSecondary);

    [bg setFill];
    [p fill];
    [border setStroke];
    p.lineWidth = 1.0;
    [p stroke];

    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    CGContextSaveGState(ctx);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineWidth(ctx, 1.45);
    CGContextSetStrokeColorWithColor(ctx, iconCol.CGColor);
    CGContextSetFillColorWithColor(ctx, iconCol.CGColor);

    CGFloat left = 8.0, right = 20.0;
    CGFloat ys[3]    = { 19.0, 14.0, 9.0 };
    CGFloat knobX[3] = { self.menuActive ? 16.5 : 11.5,
                         self.menuActive ? 11.5 : 16.5,
                         self.menuActive ? 15.0 : 12.5 };

    for (int i = 0; i < 3; i++) {
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, left, ys[i]);
        CGContextAddLineToPoint(ctx, right, ys[i]);
        CGContextStrokePath(ctx);
        CGContextFillEllipseInRect(ctx, CGRectMake(knobX[i] - 2.0, ys[i] - 2.0, 4.0, 4.0));
    }
    CGContextRestoreGState(ctx);
}

@end

#pragma mark - Animated Apple-Style Toggle Switch

@interface NEFToggleSwitch ()
@property (nonatomic, strong) CALayer *knobLayer;
@end

@implementation NEFToggleSwitch

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
        self.wantsLayer = YES;
        self.layer.cornerRadius = frameRect.size.height * 0.5;
        self.layer.borderWidth = 1.0;

        CGFloat knobD = frameRect.size.height - 4.0;
        _knobLayer = [CALayer layer];
        _knobLayer.frame = CGRectMake(2.0, 2.0, knobD, knobD);
        _knobLayer.cornerRadius = knobD * 0.5;
        _knobLayer.backgroundColor = [NSColor whiteColor].CGColor;
        _knobLayer.shadowColor = [NSColor blackColor].CGColor;
        _knobLayer.shadowOpacity = 0.25;
        _knobLayer.shadowRadius = 1.5;
        _knobLayer.shadowOffset = CGSizeMake(0, -0.5);
        [self.layer addSublayer:_knobLayer];
        [self updateAppearanceAnimated:NO];
    }
    return self;
}

- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self updateAppearanceAnimated:NO]; }
- (void)setOn:(BOOL)on animated:(BOOL)animated { _on = on; [self updateAppearanceAnimated:animated]; }
- (void)setOn:(BOOL)on { [self setOn:on animated:NO]; }

- (void)updateAppearanceAnimated:(BOOL)animated {
    CGFloat h = self.bounds.size.height;
    CGFloat w = self.bounds.size.width;
    CGFloat knobD = h - 4.0;
    CGRect targetFrame = CGRectMake(self.on ? (w - knobD - 2.0) : 2.0, 2.0, knobD, knobD);

    [CATransaction begin];
    [CATransaction setDisableActions:!animated];
    [CATransaction setAnimationDuration:0.16];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithControlPoints:0.16f :1.0f :0.3f :1.0f]];
    self.layer.backgroundColor = (self.on ? self.theme.accent : self.theme.recessedBg).CGColor;
    self.layer.borderColor = (self.on ? self.theme.accent : self.theme.hairlineBorder).CGColor;
    self.knobLayer.frame = targetFrame;
    [CATransaction commit];
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    [self setOn:!self.on animated:YES];
    if (self.target && self.action) {
        [NSApp sendAction:self.action to:self.target from:self];
    }
}

@end

#pragma mark - 3-Way Segmented Theme Selector

@interface NEFThemeSegmentedView ()
@property (nonatomic, assign) NSInteger hoveredIndex;
@end

@implementation NEFThemeSegmentedView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
        _hoveredIndex = -1;
        NSTrackingArea *ta = [[NSTrackingArea alloc]
            initWithRect:self.bounds
                 options:(NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                          NSTrackingActiveAlways | NSTrackingInVisibleRect)
                   owner:self
                userInfo:nil];
        [self addTrackingArea:ta];
    }
    return self;
}

- (void)setSelectedMode:(NEFThemeMode)selectedMode { _selectedMode = selectedMode; [self setNeedsDisplay:YES]; }
- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }

- (NSInteger)indexAtPoint:(NSPoint)pt {
    CGFloat segW = self.bounds.size.width / 3.0;
    NSInteger idx = (NSInteger)floor(pt.x / segW);
    return (idx >= 0 && idx < 3) ? idx : -1;
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:p];
    if (idx != self.hoveredIndex) {
        self.hoveredIndex = idx;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event { (void)event; self.hoveredIndex = -1; [self setNeedsDisplay:YES]; }

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:p];
    if (idx >= 0 && idx < 3 && (NEFThemeMode)idx != self.selectedMode) {
        self.selectedMode = (NEFThemeMode)idx;
        if (self.onModeChanged) self.onModeChanged(self.selectedMode);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSArray<NSString *> *titles = @[ @"跟随系统", @"暗夜光学", @"阳极浅灰" ];
    CGFloat gap = 6.0;
    CGFloat segW = (self.bounds.size.width - gap * 2.0) / 3.0;
    CGFloat h = self.bounds.size.height;

    for (NSInteger i = 0; i < 3; i++) {
        NSRect r = NSInsetRect(NSMakeRect((CGFloat)i * (segW + gap), 0.0, segW, h), 0.5, 0.5);
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8.0 yRadius:8.0];
        BOOL active = ((NEFThemeMode)i == self.selectedMode);
        BOOL hovered = (i == self.hoveredIndex);

        NSColor *bg = active ? self.theme.accentDimBg : (hovered ? self.theme.btnBg : self.theme.recessedBg);
        NSColor *bd = active ? self.theme.accent : self.theme.hairlineBorder;
        NSColor *fg = active ? self.theme.inkPrimary : (hovered ? self.theme.inkPrimary : self.theme.inkSecondary);

        [bg setFill];
        [p fill];
        [bd setStroke];
        p.lineWidth = 1.0;
        [p stroke];

        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.alignment = NSTextAlignmentCenter;
        NSDictionary *attrs = @{
            NSFontAttributeName: NEFProFont(11.0, active ? NSFontWeightSemibold : NSFontWeightMedium),
            NSForegroundColorAttributeName: fg,
            NSParagraphStyleAttributeName: ps
        };
        NSSize ts = [titles[(NSUInteger)i] sizeWithAttributes:attrs];
        CGFloat y = floor((h - ts.height) * 0.5);
        [titles[(NSUInteger)i] drawInRect:NSMakeRect(r.origin.x + 2.0, y, r.size.width - 4.0, ts.height + 1.0)
                           withAttributes:attrs];
    }
}

@end

#pragma mark - Floating Settings Menu Action Row

@interface NEFMenuActionRow ()
@property (nonatomic, assign) BOOL hovered;
@end

@implementation NEFMenuActionRow

+ (instancetype)rowWithTitle:(NSString *)title
                        icon:(NEFMenuIconKind)iconKind
                 destructive:(BOOL)destructive
                      target:(nullable id)target
                      action:(nullable SEL)action
                       frame:(NSRect)frame {
    NEFMenuActionRow *row = [[NEFMenuActionRow alloc] initWithFrame:frame];
    row.title = title;
    row.iconKind = iconKind;
    row.destructive = destructive;
    row.target = target;
    row.action = action;
    row.bordered = NO;
    row.theme = [NEFTheme obsidianTheme];
    NSTrackingArea *ta = [[NSTrackingArea alloc]
        initWithRect:row.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect)
               owner:row
            userInfo:nil];
    [row addTrackingArea:ta];
    return row;
}

- (void)setTheme:(NEFTheme *)theme { _theme = theme; [self setNeedsDisplay:YES]; }
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event  { (void)event; self.hovered = NO;  [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    if (self.hovered) {
        NSBezierPath *bgPath = [NSBezierPath bezierPathWithRoundedRect:b xRadius:8.0 yRadius:8.0];
        NSColor *hoverFill = self.destructive
            ? [self.theme.statusErr colorWithAlphaComponent:(self.theme.isDark ? 0.14 : 0.10)]
            : self.theme.btnBg;
        [hoverFill setFill];
        [bgPath fill];
    }

    NSColor *fg = self.destructive
        ? (self.hovered ? self.theme.statusErr : self.theme.inkSecondary)
        : (self.hovered ? self.theme.inkPrimary : self.theme.inkSecondary);
    NSColor *iconCol = self.destructive
        ? (self.hovered ? self.theme.statusErr : self.theme.inkMuted)
        : (self.hovered ? self.theme.accentBright : self.theme.inkMuted);

    /* NSButton is flipped (+Y goes DOWN) */
    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    CGContextSaveGState(ctx);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextSetLineWidth(ctx, 1.35);
    CGContextSetStrokeColorWithColor(ctx, iconCol.CGColor);

    CGFloat cx = 15.0, cy = b.size.height * 0.5;
    if (self.iconKind == NEFMenuIconExtensions) {
        CGContextStrokeRect(ctx, CGRectMake(cx - 5.0, cy - 4.8, 4.0, 4.0));
        CGContextStrokeRect(ctx, CGRectMake(cx + 1.0, cy - 4.8, 4.0, 4.0));
        CGContextStrokeRect(ctx, CGRectMake(cx - 5.0, cy + 0.8, 4.0, 4.0));
        CGContextStrokeRect(ctx, CGRectMake(cx + 1.0, cy + 0.8, 4.0, 4.0));
    } else if (self.iconKind == NEFMenuIconRefresh) {
        CGContextAddArc(ctx, cx, cy, 4.7, -M_PI * 0.15, M_PI * 1.48, 0);
        CGContextStrokePath(ctx);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, cx + 1.6, cy - 5.1);
        CGContextAddLineToPoint(ctx, cx + 4.8, cy - 2.6);
        CGContextAddLineToPoint(ctx, cx + 1.8, cy - 1.5);
        CGContextStrokePath(ctx);
    } else if (self.iconKind == NEFMenuIconLoginItems) {
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, cx - 3.8, cy + 3.8);
        CGContextAddLineToPoint(ctx, cx + 3.8, cy - 3.8);
        CGContextMoveToPoint(ctx, cx - 0.8, cy - 3.8);
        CGContextAddLineToPoint(ctx, cx + 3.8, cy - 3.8);
        CGContextAddLineToPoint(ctx, cx + 3.8, cy + 0.8);
        CGContextStrokePath(ctx);
    } else {
        CGContextAddArc(ctx, cx, cy + 0.5, 4.6, -M_PI * 0.28, M_PI * 1.28, 0);
        CGContextStrokePath(ctx);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, cx, cy - 0.2);
        CGContextAddLineToPoint(ctx, cx, cy - 5.2);
        CGContextStrokePath(ctx);
    }
    CGContextRestoreGState(ctx);

    NSDictionary *attrs = @{
        NSFontAttributeName: NEFProFont(11.5, NSFontWeightMedium),
        NSForegroundColorAttributeName: fg
    };
    NSSize ts = [self.title sizeWithAttributes:attrs];
    CGFloat ty = floor((b.size.height - ts.height) * 0.5);
    [self.title drawInRect:NSMakeRect(30.0, ty, b.size.width - 42.0, ts.height + 1.0) withAttributes:attrs];

    if (!self.destructive) {
        CGContextSaveGState(ctx);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineJoin(ctx, kCGLineJoinRound);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextSetStrokeColorWithColor(ctx, self.theme.inkMuted.CGColor);
        CGFloat rx = b.size.width - 13.0;
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, rx - 2.0, cy - 3.0);
        CGContextAddLineToPoint(ctx, rx + 1.0, cy);
        CGContextAddLineToPoint(ctx, rx - 2.0, cy + 3.0);
        CGContextStrokePath(ctx);
        CGContextRestoreGState(ctx);
    }
}

@end

#pragma mark - Floating Menu Overlay

@implementation NEFFloatingMenuCard

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
        self.wantsLayer = YES;
        self.layer.cornerRadius = 13.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        NSShadow *shadow = [[NSShadow alloc] init];
        shadow.shadowColor = NEFRGBA(0, 0, 0, 0.34);
        shadow.shadowBlurRadius = 22.0;
        shadow.shadowOffset = NSMakeSize(0, -8);
        self.shadow = shadow;
    }
    return self;
}

- (void)setTheme:(NEFTheme *)theme {
    _theme = theme;
    self.shadow.shadowColor = theme.isDark ? NEFRGBA(0, 0, 0, 0.45) : NEFRGBA(15, 23, 42, 0.16);
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:13.0 yRadius:13.0];
    [self.theme.menuBg setFill];
    [p fill];
    [self.theme.btnBorder setStroke];
    p.lineWidth = 1.0;
    [p stroke];
}

@end

@implementation NEFSettingsOverlayView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
        self.wantsLayer = YES;
    }
    return self;
}

- (void)setTheme:(NEFTheme *)theme {
    _theme = theme;
    self.menuCard.theme = theme;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [self.theme.scrimColor setFill];
    NSRectFillUsingOperation(NSMakeRect(0, 0, self.bounds.size.width, 498.0), NSCompositingOperationSourceOver);
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(pt, self.menuCard.frame)) {
        if (self.onRequestDismiss) self.onRequestDismiss();
    }
}

@end

#pragma mark - Darkroom Viewfinder & Drop Zone

@implementation NEFViewfinderView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _theme = [NEFTheme obsidianTheme];
        _cameraTag = @"";
        _dimTag = @"";
        self.wantsLayer = YES;
        self.layer.cornerRadius = 10.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = _theme.hairlineBorder.CGColor;
    }
    return self;
}

- (void)setPhotoImage:(NSImage *)photoImage { _photoImage = photoImage; [self setNeedsDisplay:YES]; }
- (void)setTheme:(NEFTheme *)theme {
    _theme = theme;
    self.layer.borderColor = theme.hairlineBorder.CGColor;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;
    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;

    [NEFRGBA(5, 7, 10, 1.0) setFill];
    NSRectFill(bounds);

    if (self.photoImage && self.photoImage.size.width > 0 && self.photoImage.size.height > 0) {
        NSRect fitArea = NSInsetRect(bounds, 4.0, 4.0);
        if (self.dimTag.length > 0) {
            fitArea.origin.y += 26.0;
            fitArea.size.height -= 26.0;
        }
        CGSize imgSz = self.photoImage.size;
        CGFloat scale = MIN(fitArea.size.width / imgSz.width, fitArea.size.height / imgSz.height);
        CGFloat dw = floor(imgSz.width * scale);
        CGFloat dh = floor(imgSz.height * scale);
        NSRect dst = NSMakeRect(floor(fitArea.origin.x + (fitArea.size.width - dw) * 0.5),
                                floor(fitArea.origin.y + (fitArea.size.height - dh) * 0.5),
                                dw, dh);
        [self.photoImage drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        CGFloat cx = bounds.size.width * 0.5;
        CGFloat cy = bounds.size.height * 0.5 + 16.0;
        CGContextSaveGState(ctx);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextSetRGBStrokeColor(ctx, 0.58, 0.65, 0.74, 0.35);
        CGContextAddArc(ctx, cx, cy, 13.0, 0, M_PI * 2.0, 0);
        CGContextStrokePath(ctx);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, cx - 19.0, cy); CGContextAddLineToPoint(ctx, cx - 9.0, cy);
        CGContextMoveToPoint(ctx, cx + 9.0,  cy); CGContextAddLineToPoint(ctx, cx + 19.0, cy);
        CGContextMoveToPoint(ctx, cx, cy - 19.0); CGContextAddLineToPoint(ctx, cx, cy - 9.0);
        CGContextMoveToPoint(ctx, cx, cy + 9.0);  CGContextAddLineToPoint(ctx, cx, cy + 19.0);
        CGContextStrokePath(ctx);
        CGContextRestoreGState(ctx);

        NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
        ps.alignment = NSTextAlignmentCenter;
        ps.lineSpacing = 3.0;
        NSDictionary *hintAttrs = @{
            NSFontAttributeName: NEFProFont(10.8, NSFontWeightMedium),
            NSForegroundColorAttributeName: NEFRGBA(148, 163, 184, 0.78),
            NSParagraphStyleAttributeName: ps
        };
        [@"拖入尼康 .NEF / .NEFX\n实测解析与路由" drawInRect:NSMakeRect(12.0, cy - 58.0, bounds.size.width - 24.0, 38.0)
                                       withAttributes:hintAttrs];
    }

    CGFloat inset = 9.0, arm = 8.0;
    CGFloat bottomY = self.dimTag.length > 0 ? 32.0 : inset;
    CGFloat topY = bounds.size.height - inset;
    CGFloat leftX = inset, rightX = bounds.size.width - inset;

    CGContextSaveGState(ctx);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.34);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, leftX, topY - arm); CGContextAddLineToPoint(ctx, leftX, topY); CGContextAddLineToPoint(ctx, leftX + arm, topY);
    CGContextMoveToPoint(ctx, rightX - arm, topY); CGContextAddLineToPoint(ctx, rightX, topY); CGContextAddLineToPoint(ctx, rightX, topY - arm);
    CGContextMoveToPoint(ctx, leftX, bottomY + arm); CGContextAddLineToPoint(ctx, leftX, bottomY); CGContextAddLineToPoint(ctx, leftX + arm, bottomY);
    CGContextMoveToPoint(ctx, rightX - arm, bottomY); CGContextAddLineToPoint(ctx, rightX, bottomY); CGContextAddLineToPoint(ctx, rightX, bottomY + arm);
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);

    if (self.dimTag.length > 0) {
        NSRect capR = NSMakeRect(7.0, 7.0, bounds.size.width - 14.0, 20.0);
        NSBezierPath *capP = [NSBezierPath bezierPathWithRoundedRect:capR xRadius:5.5 yRadius:5.5];
        [NEFRGBA(7, 10, 15, 0.78) setFill];
        [capP fill];
        [NEFRGBA(255, 255, 255, 0.12) setStroke];
        capP.lineWidth = 0.75;
        [capP stroke];

        NSDictionary *leftA = @{
            NSFontAttributeName: NEFMonoFont(9.5, NSFontWeightSemibold),
            NSForegroundColorAttributeName: NEFRGBA(226, 232, 240, 0.92)
        };
        NSMutableParagraphStyle *rps = [[NSMutableParagraphStyle alloc] init];
        rps.alignment = NSTextAlignmentRight;
        NSDictionary *rightA = @{
            NSFontAttributeName: NEFMonoFont(9.5, NSFontWeightRegular),
            NSForegroundColorAttributeName: NEFRGBA(148, 163, 184, 0.92),
            NSParagraphStyleAttributeName: rps
        };
        [self.cameraTag drawInRect:NSMakeRect(13.0, 10.0, 62.0, 13.0) withAttributes:leftA];
        [self.dimTag drawInRect:NSMakeRect(72.0, 10.0, capR.size.width - 72.0, 13.0) withAttributes:rightA];
    }
}

@end

@implementation NEFDropZoneCardView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.highlightBorder = YES;
    [self setNeedsDisplay:YES];
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.highlightBorder = NO;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.highlightBorder = NO;
    [self setNeedsDisplay:YES];

    NSPasteboard *pb = [sender draggingPasteboard];
    NSArray<NSURL *> *urls = [pb readObjectsForClasses:@[[NSURL class]]
                                               options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSURL *url = urls.firstObject;
    if (url && self.delegate) {
        [self.delegate dropZoneDidReceiveFileURL:url];
        return YES;
    }
    return NO;
}

@end
