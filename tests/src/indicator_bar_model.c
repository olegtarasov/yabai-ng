TEST_FUNC(indicator_bar_space_visibility_filters_empty_desktops,
{
    TEST_CHECK(indicator_bar_space_is_eligible(true, true, false, false, false, false, 0), false);
    TEST_CHECK(indicator_bar_space_is_eligible(true, true, false, false, false, false, 1), true);
    TEST_CHECK(indicator_bar_space_is_eligible(true, true, false, false, false, true, 0), true);
    TEST_CHECK(indicator_bar_space_is_eligible(true, false, false, false, true, true, 1), false);
    TEST_CHECK(indicator_bar_space_is_eligible(true, false, true, false, false, true, 0), true);
    TEST_CHECK(indicator_bar_space_is_eligible(true, false, true, false, false, false, 1), false);
    TEST_CHECK(indicator_bar_space_is_eligible(false, false, false, false, false, false, 1), true);
    TEST_CHECK(indicator_bar_space_is_eligible(false, false, false, false, false, false, 0), false);
    TEST_CHECK(indicator_bar_space_is_eligible(true, false, false, true, true, false, 0), true);
    TEST_CHECK(indicator_bar_space_is_eligible(true, false, false, true, false, false, 0), false);
});

TEST_FUNC(indicator_bar_space_order_groups_fullscreen_last,
{
    struct indicator_bar_ordered_space spaces[4] = {0};
    spaces[0].order = spaces[0].index = 5;
    spaces[0].pill.fullscreen = true;
    spaces[1].order = 2;
    spaces[1].index = 3;
    spaces[2].order = spaces[2].index = 1;
    spaces[2].pill.fullscreen = true;
    spaces[3].order = 1;
    spaces[3].index = 4;

    qsort(spaces, array_count(spaces), sizeof(*spaces), indicator_bar_space_compare);
    TEST_CHECK(spaces[0].index, 4);
    TEST_CHECK(spaces[1].index, 3);
    TEST_CHECK(spaces[2].index, 1);
    TEST_CHECK(spaces[3].index, 5);
});

TEST_FUNC(indicator_bar_stack_placement_tracks_display_geometry,
{
    CGRect display = CGRectMake(-1600, 0, 1600, 900);
    struct area stack = {0};
    stack.x = -1596;
    stack.w = 700;
    stack.h = 860;
    TEST_CHECK(indicator_bar_stack_is_left(stack, display, false, false, 2, 4, 2), true);

    stack.x = -704;
    TEST_CHECK(indicator_bar_stack_is_left(stack, display, false, false, 2, 4, 1), false);
    TEST_CHECK(indicator_bar_stack_is_left(stack, display, true, true, 2, 4, 1), true);
    TEST_CHECK(indicator_bar_stack_is_left(stack, display, true, false, 2, 2, 1), true);

    stack.x = -1588;
    stack.w = 1576;
    TEST_CHECK(indicator_bar_stack_is_left(stack, display, true, false, 2, 3, 1), true);
    TEST_CHECK(indicator_bar_stack_is_left(stack, display, false, false, 2, 3, 1), false);
    TEST_CHECK(indicator_bar_stack_is_left(stack, CGRectZero, false, false, 2, 3, 2), false);
});

TEST_FUNC(indicator_bar_apps_deduplicate_in_first_seen_order,
{
    @autoreleasepool {
        struct managed_space_presentation presentation = {0};
        buf_push(presentation.apps, "Safari");
        buf_push(presentation.apps, "Terminal");
        buf_push(presentation.apps, " safari ");
        buf_push(presentation.apps, "\n");
        NSArray<NSString *> *apps = indicator_bar_app_names(&presentation);
        TEST_CHECK(apps.count == 2, true);
        TEST_CHECK([apps.firstObject isEqualToString:@"Safari"], true);
        TEST_CHECK([apps.lastObject isEqualToString:@"Terminal"], true);
        buf_free(presentation.apps);
    }
});

TEST_FUNC(indicator_bar_focus_update_preserves_previous_snapshot,
{
    @autoreleasepool {
        struct indicator_bar_pill old_pill = {0};
        old_pill.target.space_id = 71;
        old_pill.title = @"Workspace";
        old_pill.apps = @[@"Safari"];
        struct indicator_bar_display display = {0};
        display.spaces = &old_pill;
        display.space_count = 1;
        struct indicator_bar_snapshot previous = {0};
        previous.displays = &display;
        previous.display_count = 1;

        uint64_t saved_focus = g_space_manager.current_space_id;
        g_space_manager.current_space_id = 71;
        struct indicator_bar_snapshot *snapshot = indicator_bar_capture(INDICATOR_BAR_FOCUS, &previous);
        g_space_manager.current_space_id = saved_focus;

        TEST_CHECK(snapshot->display_count, 1);
        TEST_CHECK(snapshot->displays[0].spaces[0].selected, true);
        TEST_CHECK(snapshot->displays[0].spaces[0].apps == old_pill.apps, true);
        TEST_CHECK(old_pill.selected, false);
        indicator_bar_snapshot_destroy(snapshot);
    }
});
