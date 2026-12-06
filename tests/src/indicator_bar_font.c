static UniChar test_indicator_bar_icon_character(NSString *app)
{
    NSAttributedString *icon = indicator_bar_app_icon(app, 13);
    return icon.length == 1 ? [icon.string characterAtIndex:0] : 0;
}

TEST_FUNC(indicator_bar_font_bounds_checks_app_metadata,
{
    @autoreleasepool {
        uint8_t bytes[30] = "\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01"
                            "APPM\x00\x00\x00\x1c\x00\x00\x00\x02{}";
        NSData *table = [NSData dataWithBytes:bytes length:sizeof(bytes)];
        NSData *mapping = indicator_bar_font_app_mapping(table);
        TEST_CHECK([mapping isEqualToData:[@"{}" dataUsingEncoding:NSUTF8StringEncoding]], YES);
        TEST_CHECK(indicator_bar_font_app_mapping([table subdataWithRange:NSMakeRange(0, 29)]) == nil, true);

        bytes[23] = 27; // A payload may not overlap the record array.
        table = [NSData dataWithBytes:bytes length:sizeof(bytes)];
        TEST_CHECK(indicator_bar_font_app_mapping(table) == nil, true);
    }
});

TEST_FUNC(indicator_bar_installed_font_resolves_aliases_and_fallbacks,
{
    @autoreleasepool {
        if (!indicator_bar_font_available()) {
            TEST_CHECK(getenv("YABAI_TEST_FONT_REQUIRED") == NULL, true);
            TEST_CHECK(indicator_bar_app_icon(@"GitHub Desktop", 13) == nil, true);
            return result;
        }

        UniChar fallback = test_indicator_bar_icon_character(@"Unknown yabai test application");
        TEST_CHECK(fallback >= 0xe000 && fallback <= 0xf8ff, true);
        TEST_CHECK(test_indicator_bar_icon_character(@"GitHub Desktop") != fallback, true);
        TEST_CHECK(test_indicator_bar_icon_character(@"BUZZ"), test_indicator_bar_icon_character(@"T3 Chat"));
        TEST_CHECK(test_indicator_bar_icon_character(@"Adobe Illustrator Preview"),
                   test_indicator_bar_icon_character(@"Adobe Illustrator"));

        NSAttributedString *icon = indicator_bar_app_icon(@"Толк", 13);
        if (!icon) return false;
        CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef) icon);
        CFArrayRef runs = CTLineGetGlyphRuns(line);
        int run_count = (int) CFArrayGetCount(runs);
        TEST_CHECK(run_count, 1);
        if (run_count == 1) {
            CTRunRef run = (CTRunRef) CFArrayGetValueAtIndex(runs, 0);
            NSFont *font = [(NSDictionary *) CTRunGetAttributes(run) objectForKey:NSFontAttributeName];
            TEST_CHECK([font.fontName isEqualToString:@"sketchybar-app-font"], YES);
            CGGlyph glyph = 0;
            CTRunGetGlyphs(run, CFRangeMake(0, 1), &glyph);
            TEST_CHECK(glyph != 0, true);
        }
        CFRelease(line);
    }
});
