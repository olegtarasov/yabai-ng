#import <AppKit/AppKit.h>
#include "indicator_bar.h"
#include "indicator_bar_font.h"

bool indicator_bar_ui_supported(void)
{
#if __has_include(<AppKit/NSGlassEffectView.h>)
    if (@available(macOS 26.0, *)) return true;
#endif
    return false;
}

#if __has_include(<AppKit/NSGlassEffectView.h>)
#import <AppKit/NSGlassEffectView.h>
#import <CoreText/CoreText.h>

static const CGFloat indicator_bar_pill_height = 26;
static const CGFloat indicator_bar_edge_gap = 8;
static const CGFloat indicator_bar_pill_gap = 4;
static const CGFloat indicator_bar_cluster_gap = 9;
static const CGFloat indicator_bar_min_pill_width = 32;
static const CGFloat indicator_bar_title_padding = 9;
static const CGFloat indicator_bar_space_title_padding = 11;
static const CGFloat indicator_bar_app_icon_size = 16;

enum indicator_bar_region {
    INDICATOR_BAR_CENTER,
    INDICATOR_BAR_LEFT,
    INDICATOR_BAR_RIGHT,
    INDICATOR_BAR_REGION_COUNT,
};

@interface IndicatorBarEntry : NSObject
@property (nonatomic) struct indicator_bar_target target;
@property (nonatomic, copy) NSAttributedString *text;
@property (nonatomic, copy) NSString *descriptionText;
@property (nonatomic, copy) NSArray<IndicatorBarEntry *> *overflow;
@property (nonatomic) CGFloat width;
@property (nonatomic) NSPoint titleOffset;
@property (nonatomic) int group;
@property (nonatomic) bool selected;
@property (nonatomic) bool visible;
@property (nonatomic) bool fullscreen;
@property (nonatomic) bool hasAppIcons;
@end

@implementation IndicatorBarEntry
- (void)dealloc
{
    [_text release];
    [_descriptionText release];
    [_overflow release];
    [super dealloc];
}
@end

@interface IndicatorBarButtonCell : NSButtonCell
@property (nonatomic) NSPoint titleOffset;
@property (nonatomic) bool hasAppIcons;
@end

@implementation IndicatorBarButtonCell
- (NSRect)titleRectForBounds:(NSRect)rect
{
    NSPoint offset = self.titleOffset;
    if (self.controlView.isFlipped) offset.y = -offset.y;
    return NSOffsetRect([super titleRectForBounds:rect], offset.x, offset.y);
}

- (NSRect)drawTitle:(NSAttributedString *)title withFrame:(NSRect)frame inView:(NSView *)view
{
    CGContextRef context = NSGraphicsContext.currentContext.CGContext;
    if (!self.hasAppIcons || !context) return [super drawTitle:title withFrame:frame inView:view];

    // Keep grayscale antialiasing while avoiding thicker edges on app icon glyphs.
    CGContextSaveGState(context);
    CGContextSetShouldSmoothFonts(context, false);
    NSRect bounds = [super drawTitle:title withFrame:frame inView:view];
    CGContextRestoreGState(context);
    return bounds;
}
@end

@interface IndicatorBarButton : NSButton
@property (nonatomic, retain) IndicatorBarEntry *entry;
@property (nonatomic) uint64_t generation;
@property (nonatomic, retain) IndicatorBarEntry *pressedEntry;
@property (nonatomic) uint64_t pressedGeneration;
@property (nonatomic, assign) NSMenu *trackingMenu;
@end

@interface IndicatorBarMenuItem : NSMenuItem
@property (nonatomic) uint64_t generation;
@end

@implementation IndicatorBarMenuItem
@end

@implementation IndicatorBarButton
+ (Class)cellClass
{
    return IndicatorBarButtonCell.class;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
    (void) event;
    return YES;
}

- (BOOL)needsPanelToBecomeKey
{
    return NO;
}

- (void)mouseDown:(NSEvent *)event
{
    [self retain];
    self.pressedEntry = self.entry;
    self.pressedGeneration = self.generation;
    [super mouseDown:event];
    self.pressedEntry = nil;
    [self release];
}

- (void)activateMenuItem:(IndicatorBarMenuItem *)item
{
    IndicatorBarEntry *entry = item.representedObject;
    indicator_bar_post_action(item.generation, entry.target);
}

- (void)activate:(id)sender
{
    (void) sender;
    IndicatorBarEntry *activated = self.pressedEntry ?: self.entry;
    uint64_t generation = self.pressedEntry ? self.pressedGeneration : self.generation;
    if (!activated.overflow.count) {
        indicator_bar_post_action(generation, activated.target);
        return;
    }

    // Menu tracking can process a display change or a new snapshot. Keep the
    // action target and the selected generation alive until tracking ends.
    [self retain];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:activated.descriptionText];
    self.trackingMenu = menu;
    menu.autoenablesItems = NO;
    for (IndicatorBarEntry *entry in activated.overflow) {
        IndicatorBarMenuItem *item = [[IndicatorBarMenuItem alloc]
            initWithTitle:entry.descriptionText action:@selector(activateMenuItem:) keyEquivalent:@""];
        item.representedObject = entry;
        item.generation = generation;
        item.target = self;
        item.state = entry.selected ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:item];
        [item release];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, -2) inView:self];
    self.trackingMenu = nil;
    [menu release];
    [self release];
}

- (void)dealloc
{
    [_entry release];
    [_pressedEntry release];
    [super dealloc];
}
@end

@interface IndicatorBarPanel : NSPanel
@property (nonatomic) CGRect quartzFrame;
@property (nonatomic, retain) NSView *strip;
@property (nonatomic, retain) NSMutableArray<IndicatorBarButton *> *buttons;
@end

@implementation IndicatorBarPanel
- (BOOL)canBecomeKeyWindow
{
    return NO;
}

- (BOOL)canBecomeMainWindow
{
    return NO;
}

- (void)orderOut:(id)sender
{
    for (IndicatorBarButton *button in _buttons) [button.trackingMenu cancelTracking];
    [super orderOut:sender];
}

- (void)dealloc
{
    [_strip release];
    [_buttons release];
    [super dealloc];
}
@end

@interface IndicatorBarScreen : NSObject {
@public
    IndicatorBarPanel *panels[INDICATOR_BAR_REGION_COUNT];
    CGFloat reservation;
}
@end

@implementation IndicatorBarScreen
- (void)dealloc
{
    for (int i = 0; i < INDICATOR_BAR_REGION_COUNT; ++i) {
        [panels[i] orderOut:nil];
        [panels[i] release];
    }
    [super dealloc];
}
@end

// These objects are only used by the AppKit run loop and its mouse event tap.
static NSMutableDictionary<NSNumber *, IndicatorBarScreen *> *indicator_bar_screens;
static id indicator_bar_screen_observer;
static uint64_t indicator_bar_ui_generation;
static NSApplicationActivationPolicy indicator_bar_prior_policy;
static bool indicator_bar_owns_policy;

static NSColor *indicator_bar_title_color(bool selected)
{
    if (selected) return NSColor.labelColor;

    static NSColor *inactive_color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inactive_color = [[NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
            __block NSColor *color;
            [appearance performAsCurrentDrawingAppearance:^{
                color = [NSColor.labelColor colorWithAlphaComponent:0.62];
            }];
            return color;
        }] retain];
    });
    return inactive_color;
}

static NSAttributedString *indicator_bar_text(NSString *text, NSColor *color)
{
    NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
    paragraph.alignment = NSTextAlignmentCenter;
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    return [[[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: color,
        NSParagraphStyleAttributeName: paragraph,
    }] autorelease];
}

static CGRect indicator_bar_ink_bounds(NSAttributedString *text, CGFloat *descent)
{
    CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef) text);
    CGRect bounds = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
    if (descent) CTLineGetTypographicBounds(line, NULL, descent, NULL);
    CFRelease(line);
    return CGRectIsEmpty(bounds) ? CGRectZero : bounds;
}

static NSString *indicator_bar_entry_description(const struct indicator_bar_pill *pill)
{
    NSString *title = pill->title ?: @"";
    if (pill->target.window_id) return title;
    if (pill->fullscreen) {
        NSString *apps = [pill->apps componentsJoinedByString:@", "];
        return apps.length ? [NSString stringWithFormat:@"Fullscreen: %@", apps] : @"Fullscreen space";
    }
    return pill->apps.count ? [NSString stringWithFormat:@"%@: %@", title,
                               [pill->apps componentsJoinedByString:@", "]] : title;
}

static IndicatorBarEntry *indicator_bar_entry(const struct indicator_bar_pill *pill,
                                              NSUInteger icon_limit, CGFloat max_width)
{
    IndicatorBarEntry *entry = [[[IndicatorBarEntry alloc] init] autorelease];
    entry.target = pill->target;
    entry.descriptionText = indicator_bar_entry_description(pill);
    entry.selected = pill->selected;
    entry.visible = pill->visible;
    entry.fullscreen = pill->fullscreen;
    entry.group = pill->group;

    bool is_space = !pill->target.window_id;
    NSColor *color = indicator_bar_title_color(pill->selected);
    NSMutableAttributedString *title = [[[NSMutableAttributedString alloc] init] autorelease];
    if (!pill->fullscreen && pill->title.length) {
        [title appendAttributedString:indicator_bar_text(pill->title, color)];
    }
    bool has_icon = false;
    if (is_space && pill->apps.count && indicator_bar_font_available()) {
        NSUInteger icon_count = MIN(icon_limit, pill->apps.count);
        CGFloat label_center = CGRectGetMidY(indicator_bar_ink_bounds(title, NULL));
        CGFloat max_icon_height = indicator_bar_pill_height - 2;
        for (NSUInteger i = 0; i < icon_count; ++i) {
            NSAttributedString *icon = indicator_bar_app_icon(pill->apps[i], indicator_bar_app_icon_size);
            if (!icon.length) continue;
            CGRect ink = indicator_bar_ink_bounds(icon, NULL);
            // Some outlines are taller than the font's nominal point size.
            if (CGRectGetHeight(ink) > max_icon_height) {
                CGFloat size = indicator_bar_app_icon_size * max_icon_height / CGRectGetHeight(ink);
                icon = indicator_bar_app_icon(pill->apps[i], size);
                ink = indicator_bar_ink_bounds(icon, NULL);
            }
            CGFloat icon_center = CGRectGetMidY(ink);
            if (!title.length) label_center = icon_center;
            if (title.length) {
                // Use an en space before the first icon and thin spaces between icons.
                [title appendAttributedString:indicator_bar_text(has_icon ? @" " : @" ", color)];
            }
            NSMutableAttributedString *glyph = [[icon mutableCopy] autorelease];
            // Align visible glyph bounds across the two fonts.
            [glyph addAttributes:@{
                NSForegroundColorAttributeName: color,
                NSBaselineOffsetAttributeName: @(label_center - icon_center),
            } range:NSMakeRange(0, glyph.length)];
            [title appendAttributedString:glyph];
            has_icon = true;
        }
        if (icon_count < pill->apps.count) {
            NSMutableAttributedString *ellipsis = [[indicator_bar_text(@" …", color) mutableCopy] autorelease];
            if (title.length) {
                CGFloat center = CGRectGetMidY(indicator_bar_ink_bounds(ellipsis, NULL));
                [ellipsis addAttribute:NSBaselineOffsetAttributeName value:@(label_center - center)
                                  range:NSMakeRange(0, ellipsis.length)];
            }
            [title appendAttributedString:ellipsis];
        }
    }
    if (!title.length) [title appendAttributedString:indicator_bar_text(@"↗", color)];
    entry.text = title;
    entry.hasAppIcons = has_icon;

    NSSize title_size = title.size;
    CGFloat padding = is_space ? indicator_bar_space_title_padding : indicator_bar_title_padding;
    CGFloat padded_width = ceil(title_size.width) + 2 * padding;
    NSPoint offset = NSZeroPoint;
    if (is_space) {
        CGFloat descent;
        CGRect ink = indicator_bar_ink_bounds(title, &descent);
        // AppKit centers the title's line box. Adjust it to center the visible ink.
        if (!CGRectIsEmpty(ink)) offset.y = title_size.height / 2 - descent - CGRectGetMidY(ink);

        CGFloat title_offset = title_size.width / 2 - CGRectGetMidX(ink);
        CGFloat optical_width = ceil(padded_width - 2 * title_offset);
        // Keep the left inset and match it on the right when the full title fits.
        if (has_icon && !CGRectIsEmpty(ink) && optical_width <= max_width && title_size.width <= optical_width) {
            offset.x = title_offset;
            padded_width = optical_width;
        }
    }
    entry.titleOffset = offset;
    entry.width = MAX(indicator_bar_min_pill_width, MIN(max_width, padded_width));
    return entry;
}

static CGFloat indicator_bar_entry_gap(IndicatorBarEntry *left, IndicatorBarEntry *right)
{
    if (!left) return 0;
    if (!left.overflow && !right.overflow &&
        (left.group != right.group || left.fullscreen != right.fullscreen)) return indicator_bar_cluster_gap;
    return indicator_bar_pill_gap;
}

static CGFloat indicator_bar_strip_width(NSArray<IndicatorBarEntry *> *entries)
{
    CGFloat width = 0;
    IndicatorBarEntry *previous = nil;
    for (IndicatorBarEntry *entry in entries) {
        width += indicator_bar_entry_gap(previous, entry) + entry.width;
        previous = entry;
    }
    return width;
}

static NSArray<IndicatorBarEntry *> *indicator_bar_strip(const struct indicator_bar_pill *pills, int count,
                                                       enum indicator_bar_region region, CGFloat budget)
{
    if (!count || budget < indicator_bar_min_pill_width) return @[];

    bool spaces = region == INDICATOR_BAR_CENTER;
    NSMutableArray<IndicatorBarEntry *> *entries = [NSMutableArray arrayWithCapacity:count];
    for (int i = 0; i < count; ++i) {
        [entries addObject:indicator_bar_entry(&pills[i], 4, spaces ? 144 : 200)];
    }
    if (indicator_bar_strip_width(entries) <= budget) return entries;

    // Use compact glyph runs or narrower titles before moving pills into the
    // menu. Try to keep the focused and visible entries on the row.
    [entries removeAllObjects];
    CGFloat compact_width = spaces ? 95 :
        MAX(56, MIN(144, floor((budget + indicator_bar_pill_gap) / count) - indicator_bar_pill_gap));
    for (int i = 0; i < count; ++i) {
        [entries addObject:indicator_bar_entry(&pills[i], 1, compact_width)];
    }
    if (indicator_bar_strip_width(entries) <= budget) return entries;

    CGFloat remaining = budget - indicator_bar_min_pill_width;
    NSMutableIndexSet *shown = [NSMutableIndexSet indexSet];
    for (int priority = 2; priority >= 0; --priority) {
        for (int i = 0; i < count; ++i) {
            IndicatorBarEntry *entry = entries[i];
            int entry_priority = entry.selected ? 2 : entry.visible ? 1 : 0;
            if (entry_priority != priority || entry.width + indicator_bar_cluster_gap > remaining) continue;
            [shown addIndex:i];
            remaining -= entry.width + indicator_bar_cluster_gap;
        }
    }

    NSMutableArray<IndicatorBarEntry *> *result = [NSMutableArray array];
    NSMutableArray<IndicatorBarEntry *> *hidden = [NSMutableArray array];
    bool hidden_selection = false;
    for (int i = 0; i < count; ++i) {
        IndicatorBarEntry *entry = entries[i];
        if ([shown containsIndex:i]) [result addObject:entry];
        else {
            [hidden addObject:entry];
            hidden_selection |= entry.selected;
        }
    }
    IndicatorBarEntry *more = [[[IndicatorBarEntry alloc] init] autorelease];
    more.descriptionText = spaces ? @"More spaces" : @"More stack windows";
    more.text = indicator_bar_text(@"…", indicator_bar_title_color(hidden_selection));
    more.width = indicator_bar_min_pill_width;
    more.selected = hidden_selection;
    more.overflow = hidden;
    [result addObject:more];
    return result;
}

API_AVAILABLE(macos(26.0))
static IndicatorBarPanel *indicator_bar_make_panel(void)
{
    IndicatorBarPanel *panel = [[IndicatorBarPanel alloc] initWithContentRect:NSMakeRect(0, 0, 32, 26)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:YES];
    panel.floatingPanel = YES;
    panel.becomesKeyOnlyIfNeeded = YES;
    panel.hidesOnDeactivate = NO;
    panel.canHide = NO;
    panel.excludedFromWindowsMenu = YES;
    panel.animationBehavior = NSWindowAnimationBehaviorNone;
    panel.level = NSNormalWindowLevel - 1;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorCanJoinAllApplications |
                               NSWindowCollectionBehaviorFullScreenNone |
                               NSWindowCollectionBehaviorTransient |
                               NSWindowCollectionBehaviorIgnoresCycle;
    panel.backgroundColor = NSColor.clearColor;
    panel.opaque = NO;
    panel.hasShadow = NO;

    NSGlassEffectContainerView *container = [[[NSGlassEffectContainerView alloc]
        initWithFrame:panel.contentView.bounds] autorelease];
    NSView *strip = [[[NSView alloc] initWithFrame:container.bounds] autorelease];
    panel.strip = strip;
    panel.buttons = [NSMutableArray array];
    container.contentView = strip;
    panel.contentView = container;
    return panel;
}

API_AVAILABLE(macos(26.0))
static void indicator_bar_panel_update(IndicatorBarPanel *panel, NSArray<IndicatorBarEntry *> *entries,
                                       uint64_t generation)
{
    while (panel.buttons.count > entries.count) {
        [panel.buttons.lastObject.trackingMenu cancelTracking];
        [panel.strip.subviews.lastObject removeFromSuperview];
        [panel.buttons removeLastObject];
    }
    while (panel.buttons.count < entries.count) {
        NSGlassEffectView *glass = [[[NSGlassEffectView alloc] initWithFrame:NSZeroRect] autorelease];
        glass.cornerRadius = indicator_bar_pill_height / 2;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
        if (@available(macOS 27.0, *)) glass.effectIsInteractive = YES;
#endif
        IndicatorBarButton *button = [[[IndicatorBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        button.bordered = NO;
        button.target = button;
        button.action = @selector(activate:);
        button.alignment = NSTextAlignmentCenter;
        button.imagePosition = NSNoImage;
        button.cell.lineBreakMode = NSLineBreakByTruncatingTail;
        button.cell.usesSingleLineMode = YES;
        glass.contentView = button;
        [panel.buttons addObject:button];
        [panel.strip addSubview:glass];
    }

    CGFloat x = 0;
    IndicatorBarEntry *previous = nil;
    NSArray<NSView *> *effects = panel.strip.subviews;
    for (NSUInteger i = 0; i < entries.count; ++i) {
        IndicatorBarEntry *entry = entries[i];
        NSGlassEffectView *glass = (NSGlassEffectView *) effects[i];
        IndicatorBarButton *button = panel.buttons[i];
        x += indicator_bar_entry_gap(previous, entry);
        glass.frame = NSMakeRect(x, 0, entry.width, indicator_bar_pill_height);
        button.frame = glass.bounds;
        IndicatorBarButtonCell *cell = (IndicatorBarButtonCell *) button.cell;
        cell.hasAppIcons = entry.hasAppIcons;
        if (!NSEqualPoints(cell.titleOffset, entry.titleOffset)) {
            cell.titleOffset = entry.titleOffset;
            [button setNeedsDisplay:YES];
        }
        if (![button.attributedTitle isEqualToAttributedString:entry.text]) button.attributedTitle = entry.text;
        button.toolTip = entry.descriptionText;
        [button setAccessibilityLabel:entry.descriptionText];
        [button setAccessibilitySelected:entry.selected];
        NSGlassEffectViewStyle style = entry.selected ? NSGlassEffectViewStyleRegular : NSGlassEffectViewStyleClear;
        if (glass.style != style) glass.style = style;
        button.generation = generation;
        button.entry = entry;
        previous = entry;
        x += entry.width;
    }
}

static NSScreen *indicator_bar_appkit_screen(uint32_t did)
{
    for (NSScreen *screen in NSScreen.screens) {
        if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == did) return screen;
    }
    return nil;
}

API_AVAILABLE(macos(26.0))
static bool indicator_bar_layout_panel(IndicatorBarScreen *state, enum indicator_bar_region region,
                                       NSArray<IndicatorBarEntry *> *entries, CGFloat left, CGFloat top,
                                       const struct indicator_bar_display *display, NSScreen *screen,
                                       const struct indicator_bar_snapshot *snapshot)
{
    IndicatorBarPanel *panel = state->panels[region];
    if (display->fullscreen || !entries.count) {
        [panel orderOut:nil];
        [panel release];
        state->panels[region] = nil;
        return false;
    }

    if (!panel) panel = state->panels[region] = indicator_bar_make_panel();
    CGFloat width = indicator_bar_strip_width(entries);
    CGRect full = CGDisplayBounds(display->id);
    panel.quartzFrame = CGRectMake(left, top, width, indicator_bar_pill_height);
    NSRect frame = NSMakeRect(NSMinX(screen.frame) + left - CGRectGetMinX(full),
                             NSMaxY(screen.frame) - (top - CGRectGetMinY(full)) - indicator_bar_pill_height,
                             width, indicator_bar_pill_height);
    if (!NSEqualRects(frame, panel.frame)) [panel setFrame:frame display:NO];
    panel.strip.frame = panel.contentView.bounds;
    indicator_bar_panel_update(panel, entries, snapshot->generation);
    if (snapshot->hidden) [panel orderOut:nil];
    else if (!panel.visible) [panel orderFrontRegardless];
    return panel && (snapshot->hidden || panel.visible);
}

API_AVAILABLE(macos(26.0))
static void indicator_bar_layout_screen(IndicatorBarScreen *state, const struct indicator_bar_display *display,
                                        NSScreen *screen, const struct indicator_bar_snapshot *snapshot)
{
    CGRect full = CGDisplayBounds(display->id);
    CGFloat left = CGRectGetMinX(display->bounds) + indicator_bar_edge_gap;
    CGFloat right = CGRectGetMaxX(display->bounds) - indicator_bar_edge_gap;
    CGFloat center = MIN(MAX(CGRectGetMidX(full), left), right);
    CGFloat top = MAX(CGRectGetMinY(display->bounds), CGRectGetMinY(full) + screen.safeAreaInsets.top) +
                  snapshot->padding.top;

    CGFloat max_center = 2 * MIN(center - left, right - center);
    if (display->left_count || display->right_count) {
        CGFloat side_min = indicator_bar_min_pill_width + indicator_bar_edge_gap;
        CGFloat side_room = MAX(side_min, floor(max_center * 0.18));
        if (max_center > 2 * side_room + indicator_bar_min_pill_width) max_center -= 2 * side_room;
    }
    NSArray<IndicatorBarEntry *> *spaces = indicator_bar_strip(display->spaces, display->space_count,
                                                                INDICATOR_BAR_CENTER, max_center);
    CGFloat center_width = indicator_bar_strip_width(spaces);
    CGFloat center_left = floor(center - center_width / 2);
    CGFloat left_budget = spaces.count ? center_left - indicator_bar_edge_gap - left : center - left;
    CGFloat right_budget = spaces.count ?
        right - center_left - center_width - indicator_bar_edge_gap : right - center;
    NSArray<IndicatorBarEntry *> *left_entries = indicator_bar_strip(display->left, display->left_count,
                                                                     INDICATOR_BAR_LEFT, left_budget);
    NSArray<IndicatorBarEntry *> *right_entries = indicator_bar_strip(display->right, display->right_count,
                                                                      INDICATOR_BAR_RIGHT, right_budget);

    bool left_ready = indicator_bar_layout_panel(state, INDICATOR_BAR_LEFT, left_entries,
                                                  left, top, display, screen, snapshot);
    bool center_ready = indicator_bar_layout_panel(state, INDICATOR_BAR_CENTER, spaces,
                                                    center_left, top, display, screen, snapshot);
    bool right_ready = indicator_bar_layout_panel(state, INDICATOR_BAR_RIGHT, right_entries,
                                                   right - indicator_bar_strip_width(right_entries),
                                                   top, display, screen, snapshot);

    CGFloat height = 0;
    if (center_ready || left_ready || right_ready) {
        height = top - CGRectGetMinY(display->bounds) + indicator_bar_pill_height + snapshot->padding.bottom;
    }
    if (height != state->reservation) {
        state->reservation = height;
        indicator_bar_post_reservation(snapshot->generation, display->id, height);
    }
}
#endif

void indicator_bar_ui_apply(const struct indicator_bar_snapshot *snapshot)
{
#if __has_include(<AppKit/NSGlassEffectView.h>)
    if (@available(macOS 26.0, *)) {
        if (snapshot->generation < indicator_bar_ui_generation) return;
        if (snapshot->generation != indicator_bar_ui_generation) {
            [indicator_bar_screens removeAllObjects];
            indicator_bar_ui_generation = snapshot->generation;
        }
        if (!snapshot->enabled) {
            if (indicator_bar_screen_observer) {
                [NSNotificationCenter.defaultCenter removeObserver:indicator_bar_screen_observer];
                indicator_bar_screen_observer = nil;
            }
            [indicator_bar_screens removeAllObjects];
            if (indicator_bar_owns_policy) [NSApp setActivationPolicy:indicator_bar_prior_policy];
            indicator_bar_owns_policy = false;
            return;
        }
        if (!indicator_bar_screen_observer) {
            indicator_bar_screen_observer = [NSNotificationCenter.defaultCenter
                addObserverForName:NSApplicationDidChangeScreenParametersNotification
                            object:NSApp queue:nil usingBlock:^(NSNotification *notification) {
                (void) notification;
                indicator_bar_post_screen_change();
            }];
        }
        if (!indicator_bar_screens) indicator_bar_screens = [[NSMutableDictionary alloc] init];
        if (!indicator_bar_owns_policy && NSApp.activationPolicy != NSApplicationActivationPolicyAccessory) {
            indicator_bar_prior_policy = NSApp.activationPolicy;
            indicator_bar_owns_policy = [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        }
        NSMutableSet<NSNumber *> *remaining = [NSMutableSet setWithArray:indicator_bar_screens.allKeys];
        for (int i = 0; i < snapshot->display_count; ++i) {
            const struct indicator_bar_display *display = &snapshot->displays[i];
            NSScreen *screen = indicator_bar_appkit_screen(display->id);
            if (!screen) continue;
            NSNumber *key = @(display->id);
            [remaining removeObject:key];
            IndicatorBarScreen *state = indicator_bar_screens[key];
            if (!state) indicator_bar_screens[key] = state = [[[IndicatorBarScreen alloc] init] autorelease];
            indicator_bar_layout_screen(state, display, screen, snapshot);
        }
        for (NSNumber *key in remaining) {
            if (indicator_bar_screens[key]->reservation) {
                indicator_bar_post_reservation(snapshot->generation, key.unsignedIntValue, 0);
            }
            [indicator_bar_screens removeObjectForKey:key];
        }
    }
#else
    (void) snapshot;
#endif
}

bool indicator_bar_ui_hit_test(CGPoint point)
{
#if __has_include(<AppKit/NSGlassEffectView.h>)
    for (IndicatorBarScreen *screen in indicator_bar_screens.objectEnumerator) {
        for (int i = 0; i < INDICATOR_BAR_REGION_COUNT; ++i) {
            IndicatorBarPanel *panel = screen->panels[i];
            if (!panel.visible || !CGRectContainsPoint(panel.quartzFrame, point)) continue;

            // A window above the strip owns the mouse even inside the strip's bounds.
            CGPoint window_point;
            uint32_t wid = 0;
            int cid = 0;
            SLSFindWindowAndOwner(g_connection, 0, 1, 0, &point, &window_point, &wid, &cid);
            return cid == g_connection && wid == panel.windowNumber;
        }
    }
#else
    (void) point;
#endif
    return false;
}
