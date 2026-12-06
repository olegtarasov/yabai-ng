#include "indicator_bar_font.h"
#import <CoreText/CoreText.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>

static CTFontRef indicator_bar_base_font;
static NSDictionary<NSString *, NSString *> *indicator_bar_exact_icons;
static NSDictionary<NSString *, NSString *> *indicator_bar_prefix_icons;
static NSArray<NSString *> *indicator_bar_icon_prefixes;
static NSString *indicator_bar_default_icon;
static NSCache *indicator_bar_scaled_fonts;

static NSData *indicator_bar_embedded_asset(const char *section)
{
    unsigned long length = 0;
    uint8_t *bytes = getsectiondata(&_mh_execute_header, "__TEXT", section, &length);
    return bytes ? [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:NO] : nil;
}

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
    uint32_t count = indicator_bar_read_font_integer(bytes + 12);
    if (count > (meta.length - 16) / 12) return nil;

    for (uint32_t i = 0; i < count; ++i) {
        const uint8_t *record = bytes + 16 + i * 12;
        if (memcmp(record, "APPM", 4) != 0) continue;
        uint32_t offset = indicator_bar_read_font_integer(record + 4);
        uint32_t length = indicator_bar_read_font_integer(record + 8);
        if (offset > meta.length || length > meta.length - offset) return nil;
        return [meta subdataWithRange:NSMakeRange(offset, length)];
    }
    return nil;
}

static bool indicator_bar_load_icon_mapping(CTFontRef font)
{
    NSData *meta = [(NSData *) CTFontCopyTable(font, kCTFontTableMeta, kCTFontTableOptionNoOptions) autorelease];
    NSData *mapping = indicator_bar_font_app_mapping(meta);
    NSData *alias_data = indicator_bar_embedded_asset("__ind_bar_alias");
    if (!mapping || !alias_data) return false;

    NSDictionary *app_map = [NSJSONSerialization JSONObjectWithData:mapping options:0 error:NULL];
    NSDictionary *aliases = [NSJSONSerialization JSONObjectWithData:alias_data options:0 error:NULL];
    if (![app_map isKindOfClass:[NSDictionary class]] || [app_map[@"version"] integerValue] != 1 ||
        ![aliases isKindOfClass:[NSDictionary class]]) return false;

    NSMutableDictionary *ligatures = [NSMutableDictionary dictionary];
    NSMutableDictionary *exact = [NSMutableDictionary dictionary];
    NSMutableDictionary *prefix = [NSMutableDictionary dictionary];
    for (NSArray *entry in app_map[@"icons"]) {
        uint32_t codepoint = [entry[1] unsignedIntValue];
        if (codepoint < 0xe000 || codepoint > 0xf8ff) return false;

        UniChar character = (UniChar) codepoint;
        CGGlyph glyph = 0;
        if (!CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) || !glyph) return false;
        NSString *icon = [NSString stringWithCharacters:&character length:1];
        ligatures[entry[0]] = icon;

        if (entry[2] == [NSNull null]) continue;
        for (NSString *app in entry[2]) {
            NSString *key = app.lowercaseString;
            if ([key hasSuffix:@"*"]) {
                prefix[[key substringToIndex:key.length - 1]] = icon;
            } else {
                exact[key] = icon;
            }
        }
    }

    for (NSString *app in aliases) {
        NSString *icon = ligatures[aliases[app]];
        if (!icon) return false;
        exact[app.lowercaseString] = icon;
    }
    NSString *fallback = ligatures[@":default:"];
    if (!fallback) return false;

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

bool indicator_bar_font_available(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @autoreleasepool {
            NSData *data = indicator_bar_embedded_asset("__ind_bar_font");
            if (!data) return;
            CTFontDescriptorRef descriptor = CTFontManagerCreateFontDescriptorFromData((CFDataRef) data);
            if (!descriptor) return;
            CTFontRef font = CTFontCreateWithFontDescriptor(descriptor, 12, NULL);
            CFRelease(descriptor);
            if (indicator_bar_load_icon_mapping(font)) {
                indicator_bar_base_font = font;
                indicator_bar_scaled_fonts = [[NSCache alloc] init];
                indicator_bar_scaled_fonts.countLimit = 8;
            } else {
                CFRelease(font);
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

    NSNumber *size = @(point_size);
    NSFont *font = [indicator_bar_scaled_fonts objectForKey:size];
    if (!font) {
        CTFontRef scaled = CTFontCreateCopyWithAttributes(indicator_bar_base_font, point_size, NULL, NULL);
        font = [(NSFont *) scaled autorelease];
        [indicator_bar_scaled_fonts setObject:font forKey:size];
    }
    return [[[NSAttributedString alloc] initWithString:(icon ?: indicator_bar_default_icon)
                                           attributes:@{ NSFontAttributeName: font }] autorelease];
}
