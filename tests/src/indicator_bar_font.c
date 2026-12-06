static UniChar test_indicator_bar_icon_character(NSString *app)
{
    NSAttributedString *icon = indicator_bar_app_icon(app, 13);
    return icon.length == 1 ? [icon.string characterAtIndex:0] : 0;
}

TEST_FUNC(indicator_bar_embedded_font_resolves_aliases_and_fallbacks,
{
    @autoreleasepool {
        TEST_CHECK(indicator_bar_font_available(), true);
        // These codepoints identify the expected glyphs in the pinned v3.0.41 font.
        TEST_CHECK(test_indicator_bar_icon_character(@"BUZZ"), 0xec83);
        TEST_CHECK(test_indicator_bar_icon_character(@"GitHub Desktop"), 0xeaf9);
        TEST_CHECK(test_indicator_bar_icon_character(@"superProductivity"), 0xec7a);
        TEST_CHECK(test_indicator_bar_icon_character(@"Adobe Illustrator Preview"), 0xeb23);
        TEST_CHECK(test_indicator_bar_icon_character(@"Unknown yabai test application"), 0xeaa7);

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
