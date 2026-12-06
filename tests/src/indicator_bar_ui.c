#if __has_include(<AppKit/NSGlassEffectView.h>)
TEST_FUNC(indicator_bar_fullscreen_skips_panel_creation,
{
    @autoreleasepool {
        if (@available(macOS 26.0, *)) {
            IndicatorBarScreen *state = [[[IndicatorBarScreen alloc] init] autorelease];
            IndicatorBarEntry *entry = [[[IndicatorBarEntry alloc] init] autorelease];
            struct indicator_bar_display display = { .fullscreen = true };
            struct indicator_bar_snapshot snapshot = {0};
            bool ready = indicator_bar_layout_panel(state, INDICATOR_BAR_CENTER, (@[entry]),
                                                     0, 0, &display, nil, &snapshot);
            TEST_CHECK(ready, false);
            TEST_CHECK(state->panels[INDICATOR_BAR_CENTER] == nil, true);
        }
    }
});

TEST_FUNC(indicator_bar_overflow_keeps_all_pills_reachable,
{
    @autoreleasepool {
        struct indicator_bar_pill pills[35] = {0};
        NSArray<NSString *> *apps = (@[@"Safari", @"Zed", @"Firefox", @"Terminal", @"Mail"]);
        for (int i = 0; i < array_count(pills); ++i) {
            pills[i].target.space_id = i + 1;
            pills[i].title = ([NSString stringWithFormat:@"Workspace %d", i + 1]);
            pills[i].apps = apps;
            pills[i].selected = i == 30;
            pills[i].visible = pills[i].selected;
            pills[i].fullscreen = i >= 32;
        }

        for (NSNumber *width in (@[@32, @101, @265, @600, @1300, @2400])) {
            NSArray<IndicatorBarEntry *> *fit =
                indicator_bar_strip(pills, array_count(pills), INDICATOR_BAR_CENTER, width.doubleValue);
            TEST_CHECK(indicator_bar_strip_width(fit) <= width.doubleValue, true);

            NSMutableIndexSet *seen = [NSMutableIndexSet indexSet];
            bool selected_on_row = false;
            for (IndicatorBarEntry *entry in fit) {
                if (entry.overflow.count) {
                    for (IndicatorBarEntry *overflow_entry in entry.overflow) {
                        NSUInteger target = overflow_entry.target.space_id;
                        TEST_CHECK([seen containsIndex:target], false);
                        [seen addIndex:target];
                    }
                } else {
                    NSUInteger target = entry.target.space_id;
                    TEST_CHECK([seen containsIndex:target], false);
                    [seen addIndex:target];
                    selected_on_row |= entry.selected;
                }
            }
            TEST_CHECK(seen.count == array_count(pills), true);
            if (width.doubleValue >= 265) {
                TEST_CHECK(selected_on_row, true);
            }
        }
    }
});
#else
static TEST_SIG(indicator_bar_fullscreen_skips_panel_creation)
{
    return true;
}

static TEST_SIG(indicator_bar_overflow_keeps_all_pills_reachable)
{
    return true;
}
#endif
