#include "indicator_bar_font.h"
#import <CoreText/CoreText.h>

static const struct {
    const char *app;
    const char *ligature;
} indicator_bar_font_aliases[] = {
#include "indicator_bar_font_aliases.h"
};

static CTFontRef indicator_bar_base_font;
static NSDictionary<NSString *, NSString *> *indicator_bar_exact_icons;
static NSDictionary<NSString *, NSString *> *indicator_bar_prefix_icons;
static NSArray<NSString *> *indicator_bar_icon_prefixes;
static NSString *indicator_bar_default_icon;
static NSCache *indicator_bar_scaled_fonts;

static uint32_t indicator_bar_read_font_integer(const uint8_t *field)
{
    uint32_t number;
    memcpy(&number, field, sizeof(number));
    return CFSwapInt32BigToHost(number);
}

static NSData *indicator_bar_font_app_mapping(NSData *meta)
{
    // The OpenType meta table has a 16-byte header followed by 12-byte data maps.
    if (meta.length < 16) return nil;
    const uint8_t *bytes = meta.bytes;
    if (indicator_bar_read_font_integer(bytes) != 1) return nil;
    size_t count = indicator_bar_read_font_integer(bytes + 12);
    if (count > (meta.length - 16) / 12) return nil;
    size_t records_end = 16 + count * 12;

    for (size_t i = 0; i < count; ++i) {
        const uint8_t *record = bytes + 16 + i * 12;
        if (memcmp(record, "APPM", 4) != 0) continue;
        uint32_t offset = indicator_bar_read_font_integer(record + 4);
        uint32_t length = indicator_bar_read_font_integer(record + 8);
        if (offset < records_end || offset > meta.length || length > meta.length - offset) return nil;
        return [meta subdataWithRange:NSMakeRange(offset, length)];
    }
    return nil;
}

static bool indicator_bar_load_icon_mapping(CTFontRef font)
{
    NSData *meta = [(NSData *) CTFontCopyTable(font, kCTFontTableMeta, kCTFontTableOptionNoOptions) autorelease];
    NSData *mapping = indicator_bar_font_app_mapping(meta);
    if (!mapping) return false;

    NSDictionary *app_map = [NSJSONSerialization JSONObjectWithData:mapping options:0 error:NULL];
    if (![app_map isKindOfClass:[NSDictionary class]]) return false;
    NSNumber *version = app_map[@"version"];
    NSArray *entries = app_map[@"icons"];
    if (![version isKindOfClass:[NSNumber class]] || ![version isEqualToNumber:@1] ||
        ![entries isKindOfClass:[NSArray class]]) return false;

    NSMutableDictionary *ligatures = [NSMutableDictionary dictionary];
    NSMutableDictionary *exact = [NSMutableDictionary dictionary];
    NSMutableDictionary *prefix = [NSMutableDictionary dictionary];
    for (NSArray *entry in entries) {
        if (![entry isKindOfClass:[NSArray class]] || entry.count != 3) continue;
        NSString *ligature = entry[0];
        NSNumber *number = entry[1];
        if (![ligature isKindOfClass:[NSString class]] || !ligature.length ||
            ![number isKindOfClass:[NSNumber class]]) continue;

        double codepoint = number.doubleValue;
        if (!(codepoint >= 0xe000 && codepoint <= 0xf8ff)) continue;

        UniChar character = (UniChar) codepoint;
        CGGlyph glyph = 0;
        if (codepoint != character || !CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) || !glyph) continue;
        NSString *icon = [NSString stringWithCharacters:&character length:1];
        ligatures[ligature] = icon;

        NSArray *apps = entry[2];
        if (![apps isKindOfClass:[NSArray class]]) continue;
        for (NSString *app in apps) {
            if (![app isKindOfClass:[NSString class]] || !app.length || [app isEqualToString:@"*"]) continue;
            NSString *key = app.lowercaseString;
            if ([key hasSuffix:@"*"]) {
                prefix[[key substringToIndex:key.length - 1]] = icon;
            } else {
                exact[key] = icon;
            }
        }
    }

    for (size_t i = 0; i < sizeof(indicator_bar_font_aliases) / sizeof(*indicator_bar_font_aliases); ++i) {
        NSString *ligature = @(indicator_bar_font_aliases[i].ligature);
        NSString *icon = ligatures[ligature];
        if (!icon) continue;
        NSString *app = @(indicator_bar_font_aliases[i].app);
        exact[app.lowercaseString] = icon;
    }
    NSString *fallback = ligatures[@":default:"];
    if (!fallback && !exact.count && !prefix.count) return false;

    indicator_bar_exact_icons = [exact copy];
    indicator_bar_prefix_icons = [prefix copy];
    indicator_bar_icon_prefixes = [[prefix.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if (a.length > b.length) return NSOrderedAscending;
        if (a.length < b.length) return NSOrderedDescending;
        return [a compare:b];
    }] retain];
    indicator_bar_default_icon = [fallback retain];
    return true;
}

static CTFontRef indicator_bar_open_font_at_path(NSString *path)
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return NULL;

    CGDataProviderRef provider = CGDataProviderCreateWithCFData((CFDataRef) data);
    if (!provider) return NULL;
    CGFontRef graphics_font = CGFontCreateWithDataProvider(provider);
    CGDataProviderRelease(provider);
    if (!graphics_font) return NULL;

    CTFontRef font = CTFontCreateWithGraphicsFont(graphics_font, 12, NULL, NULL);
    CGFontRelease(graphics_font);
    return font;
}

static NSArray<NSString *> *indicator_bar_font_paths(void)
{
    return @[
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Fonts/sketchybar-app-font.ttf"],
        @"/Library/Fonts/sketchybar-app-font.ttf",
    ];
}

bool indicator_bar_font_available(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @autoreleasepool {
            for (NSString *path in indicator_bar_font_paths()) {
                CTFontRef font = indicator_bar_open_font_at_path(path);
                if (!font) continue;
                if (!indicator_bar_load_icon_mapping(font)) {
                    CFRelease(font);
                    continue;
                }

                indicator_bar_base_font = font;
                indicator_bar_scaled_fonts = [[NSCache alloc] init];
                indicator_bar_scaled_fonts.countLimit = 8;
                break;
            }
        }
    });
    return indicator_bar_base_font != NULL;
}

NSAttributedString *indicator_bar_app_icon(NSString *app_name, CGFloat point_size)
{
    if (!indicator_bar_font_available()) return nil;

    NSString *key = app_name.lowercaseString ?: @"";
    NSString *icon = indicator_bar_exact_icons[key];
    if (!icon) {
        for (NSString *prefix in indicator_bar_icon_prefixes) {
            if (![key hasPrefix:prefix]) continue;
            icon = indicator_bar_prefix_icons[prefix];
            break;
        }
    }
    if (!icon) icon = indicator_bar_default_icon;
    if (!icon) return nil;

    NSNumber *size = @(point_size);
    NSFont *font = [indicator_bar_scaled_fonts objectForKey:size];
    if (!font) {
        CTFontRef scaled = CTFontCreateCopyWithAttributes(indicator_bar_base_font, point_size, NULL, NULL);
        font = [(NSFont *) scaled autorelease];
        [indicator_bar_scaled_fonts setObject:font forKey:size];
    }
    return [[[NSAttributedString alloc] initWithString:icon
                                           attributes:@{ NSFontAttributeName: font }] autorelease];
}
