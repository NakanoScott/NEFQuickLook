#import <Cocoa/Cocoa.h>
#import "NEFTheme.h"

NS_ASSUME_NONNULL_BEGIN

NSImage *NEFCreateStatusBarIcon(void);

@interface NEFCanvasView : NSView
@property (nonatomic, copy, nullable) void (^onEffectiveAppearanceChanged)(void);
@end

@interface NEFBentoCardView : NSView
@property (nonatomic, strong) NEFTheme *theme;
@property (nonatomic, assign) CGFloat cornerRadius;
@property (nonatomic, assign) BOOL recessed;
@property (nonatomic, assign) BOOL highlightBorder;
@end

@interface NEFSegmentedMeterView : NSView
@property (nonatomic, assign) CGFloat progress;
@property (nonatomic, assign) BOOL useAccentColor;
@property (nonatomic, strong) NEFTheme *theme;
@end

@interface NEFChipView : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) BOOL hasDot;
@property (nonatomic, assign) NEFSemanticTone dotTone;
@property (nonatomic, strong) NEFTheme *theme;
@property (nonatomic, assign) CGFloat cornerRadius;
- (void)setText:(NSString *)text hasDot:(BOOL)hasDot tone:(NEFSemanticTone)tone;
@end

@interface NEFStatusDotView : NSView
@property (nonatomic, assign) NEFSemanticTone tone;
@property (nonatomic, strong) NEFTheme *theme;
@end

typedef NS_ENUM(NSInteger, NEFButtonStyle) {
    NEFButtonStylePrimary = 0,
    NEFButtonStyleGhost   = 1,
    NEFButtonStyleMicro   = 2
};

@interface NEFActionButton : NSButton
@property (nonatomic, assign) NEFButtonStyle style;
@property (nonatomic, strong) NEFTheme *theme;
@property (nonatomic, assign) BOOL hovered;
@property (nonatomic, assign) CGFloat cornerRadius;
+ (instancetype)buttonWithTitle:(NSString *)title
                          style:(NEFButtonStyle)style
                         target:(nullable id)target
                         action:(nullable SEL)action
                          frame:(NSRect)frame;
@end

@interface NEFSettingsIconButton : NSButton
@property (nonatomic, strong) NEFTheme *theme;
@property (nonatomic, assign) BOOL hovered;
@property (nonatomic, assign) BOOL menuActive;
@end

@interface NEFToggleSwitch : NSControl
@property (nonatomic, assign) BOOL on;
@property (nonatomic, strong) NEFTheme *theme;
- (void)setOn:(BOOL)on animated:(BOOL)animated;
@end

@interface NEFThemeSegmentedView : NSView
@property (nonatomic, assign) NEFThemeMode selectedMode;
@property (nonatomic, strong) NEFTheme *theme;
@property (nonatomic, copy, nullable) void (^onModeChanged)(NEFThemeMode mode);
@end

typedef NS_ENUM(NSInteger, NEFMenuIconKind) {
    NEFMenuIconExtensions = 0,
    NEFMenuIconRefresh    = 1,
    NEFMenuIconLoginItems = 2,
    NEFMenuIconQuit       = 3
};

@interface NEFMenuActionRow : NSButton
@property (nonatomic, assign) NEFMenuIconKind iconKind;
@property (nonatomic, assign) BOOL destructive;
@property (nonatomic, strong) NEFTheme *theme;
+ (instancetype)rowWithTitle:(NSString *)title
                        icon:(NEFMenuIconKind)iconKind
                 destructive:(BOOL)destructive
                      target:(nullable id)target
                      action:(nullable SEL)action
                       frame:(NSRect)frame;
@end

@interface NEFFloatingMenuCard : NSView
@property (nonatomic, strong) NEFTheme *theme;
@end

@interface NEFSettingsOverlayView : NSView
@property (nonatomic, strong) NEFFloatingMenuCard *menuCard;
@property (nonatomic, strong) NEFTheme *theme;
@property (nonatomic, copy, nullable) void (^onRequestDismiss)(void);
@end

@interface NEFViewfinderView : NSView
@property (nonatomic, strong, nullable) NSImage *photoImage;
@property (nonatomic, copy) NSString *cameraTag;
@property (nonatomic, copy) NSString *dimTag;
@property (nonatomic, strong) NEFTheme *theme;
@end

@protocol NEFDropZoneDelegate <NSObject>
- (void)dropZoneDidReceiveFileURL:(NSURL *)fileURL;
@end

@interface NEFDropZoneCardView : NEFBentoCardView
@property (nonatomic, weak, nullable) id<NEFDropZoneDelegate> delegate;
@end

NS_ASSUME_NONNULL_END
