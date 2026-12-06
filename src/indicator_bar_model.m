// Captured on the event loop. AppKit consumes only the copied presentation.
extern int g_connection;
extern struct space_manager g_space_manager;
extern struct window_manager g_window_manager;

struct indicator_bar_ordered_space {
    int order;
    int index;
    struct indicator_bar_pill pill;
};

static NSString *indicator_bar_trim(NSString *value)
{
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *indicator_bar_string(const char *value)
{
    return value ? [NSString stringWithUTF8String:value] : nil;
}

static NSArray<NSString *> *indicator_bar_app_names(const struct managed_space_presentation *presentation,
                                                   const struct view *view, struct window_manager *wm)
{
    NSMutableDictionary<NSString *, NSString *> *remaining = [NSMutableDictionary dictionary];
    bool tiled = view && view->root && view->layout != VIEW_FLOAT;
    NSMutableDictionary<NSNumber *, NSString *> *slots = tiled ? [NSMutableDictionary dictionary] : nil;

    for (int i = 0; i < buf_len(presentation->windows); ++i) {
        struct window *window = window_manager_find_window(wm, presentation->windows[i]);
        if (!window || !window->application) continue;

        NSString *name = indicator_bar_trim(indicator_bar_string(window->application->name));
        if (!name.length) continue;

        NSString *key = [name lowercaseString];
        NSString *existing = remaining[key];
        if (!existing || [name compare:existing options:NSLiteralSearch] == NSOrderedAscending)
            remaining[key] = name;

        if (tiled) {
            struct window *slot = native_tab_managed_window(wm, window);
            slots[@(slot->id)] = key;
        }
    }

    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:remaining.count];
    if (tiled) {
        // The layout tree and logical stack membership survive focus changes.
        for (struct window_node *node = window_node_find_first_leaf(view->root);
             node && remaining.count;
             node = window_node_find_next_leaf(node)) {
            for (int i = 0; i < node->window_count; ++i) {
                NSString *key = slots[@(node->window_list[i])];
                NSString *name = key ? remaining[key] : nil;
                if (!name) continue;
                [names addObject:name];
                [remaining removeObjectForKey:key];
            }
        }
    }

    for (NSString *key in [remaining.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [names addObject:remaining[key]];
    return names;
}

static NSString *indicator_bar_space_title(uint64_t sid, int index, bool fullscreen, NSArray<NSString *> *apps)
{
    if (fullscreen) {
        if (apps.count) return [apps componentsJoinedByString:@", "];
        return [NSString stringWithFormat:@"Full Screen Space %d", index];
    }

    NSString *title = indicator_bar_trim(indicator_bar_string(managed_space_name_for_sid(&g_managed_space, sid)));
    if (title.length) return title;

    struct space_label *label = space_manager_get_label_for_space(&g_space_manager, sid);
    title = label ? indicator_bar_trim(indicator_bar_string(label->label)) : nil;
    return title.length ? title : [NSString stringWithFormat:@"%d", index];
}

static NSString *indicator_bar_window_title(const struct window *window)
{
    NSString *title = indicator_bar_trim((NSString *) window->title);
    if (title.length) return title;

    title = indicator_bar_trim(indicator_bar_string(window->application->name));
    return title.length ? title : [NSString stringWithFormat:@"Window %u", window->id];
}

static int indicator_bar_space_compare(const void *a, const void *b)
{
    const struct indicator_bar_ordered_space *left = a;
    const struct indicator_bar_ordered_space *right = b;
    if (left->pill.fullscreen != right->pill.fullscreen) return left->pill.fullscreen ? 1 : -1;
    if (left->order != right->order) return left->order < right->order ? -1 : 1;
    return left->index - right->index;
}

static bool indicator_bar_space_is_eligible(bool managed_mode, bool managed, bool reserved,
                                            bool fullscreen, bool focused, bool visible, int window_count)
{
    if (fullscreen) return focused || visible || window_count > 0;
    if (managed_mode && !managed) return reserved && visible;
    return visible || window_count > 0;
}

static CFStringRef indicator_bar_reserved_uuid(CFStringRef identifier, uint32_t did)
{
    for (int i = 0; i < buf_len(g_managed_space.secondary_workspaces); ++i) {
        struct managed_secondary_workspace *workspace = &g_managed_space.secondary_workspaces[i];
        if (workspace->space_uuid && CFEqual(workspace->display_uuid, identifier) &&
            managed_space_display_requires_placeholder(&g_managed_space, did)) {
            return workspace->space_uuid;
        }
    }
    return NULL;
}

static uint64_t indicator_bar_space_id(CFDictionaryRef space)
{
    if (!space || CFGetTypeID(space) != CFDictionaryGetTypeID()) return 0;

    CFNumberRef value = CFDictionaryGetValue(space, CFSTR("id64"));
    uint64_t sid = 0;
    if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberSInt64Type, &sid);
    return sid;
}

static bool indicator_bar_stack_is_left(struct area stack, CGRect display, bool single_group,
                                        bool stack_layout, int stack_count, int displayable_count, int group)
{
    if (stack_layout) return true;
    if (single_group && displayable_count > 1 && stack_count == displayable_count) return true;
    if (display.size.width <= 0 || stack.w <= 0) return group == 1;
    if (single_group && stack.w >= 0.95 * display.size.width && stack.h >= 0.85 * display.size.height) return true;
    return stack.x + stack.w / 2 < CGRectGetMidX(display);
}

static void indicator_bar_collect_stacks(struct indicator_bar_display *display)
{
    if (!display->visible_space_id || display->fullscreen) return;

    struct view *view = table_find(&g_space_manager.view, &display->visible_space_id);
    if (!view || view->layout == VIEW_FLOAT) return;

    struct window_node *groups[2];
    int group_count = 0;
    for (struct window_node *node = window_node_find_first_leaf(view->root); node; node = window_node_find_next_leaf(node)) {
        if (node->window_count < 2) continue;
        groups[group_count++] = node;
        if (group_count == array_count(groups)) break;
    }

    CGRect screen = CGDisplayBounds(display->id);
    for (int group = 0; group < group_count; ++group) {
        struct window_node *node = groups[group];
        struct window *members[NODE_MAX_WINDOW_COUNT];
        int member_count = 0;
        for (int i = 0; i < node->window_count; ++i) {
            struct window *window = window_manager_find_window(&g_window_manager, node->window_list[i]);
            if (window && window->application && __atomic_load_n(&window->id_ptr, __ATOMIC_RELAXED)) {
                members[member_count++] = window;
            }
        }
        if (member_count < 2) continue;

        bool left = indicator_bar_stack_is_left(node->area, screen, group_count == 1, view->layout == VIEW_STACK,
                                                member_count, display->visible_window_count, group + 1);
        struct indicator_bar_pill **pills = left ? &display->left : &display->right;
        for (int i = 0; i < member_count; ++i) {
            struct window *window = members[i];
            struct indicator_bar_pill pill = {
                .target = { .display_id = display->id, .space_id = display->visible_space_id,
                            .window_id = window->id, .pid = window->application->pid },
                .title = [indicator_bar_window_title(window) copy],
                .selected = window->id == node->window_order[0],
                .visible = true,
                .group = group + 1,
            };
            buf_push(*pills, pill);
        }
    }
    display->left_count = buf_len(display->left);
    display->right_count = buf_len(display->right);
}

static void indicator_bar_collect_spaces(struct indicator_bar_display *display, CFArrayRef spaces, CFStringRef identifier,
                                         int first_index, uint64_t focused_sid)
{
    bool managed_mode = managed_space_is_enabled(&g_managed_space);
    CFStringRef reserved_uuid = managed_mode ? indicator_bar_reserved_uuid(identifier, display->id) : NULL;
    struct indicator_bar_ordered_space *ordered = NULL;

    for (CFIndex i = 0; i < CFArrayGetCount(spaces); ++i) {
        uint64_t sid = indicator_bar_space_id(CFArrayGetValueAtIndex(spaces, i));
        if (!sid) continue;

        int type = SLSSpaceGetType(g_connection, sid);
        bool fullscreen = type == 4;
        bool visible = sid == display->visible_space_id;
        if (visible) display->fullscreen = fullscreen;
        if (type != 0 && !fullscreen) continue;

        bool focused = sid == focused_sid;
        int order = managed_mode && !fullscreen ? managed_space_order_for_sid(&g_managed_space, sid) : 0;
        bool reserved = false;
        if (reserved_uuid && visible && !fullscreen && !order) {
            CFStringRef uuid = managed_space_uuid_for_sid(sid);
            reserved = uuid && CFEqual(uuid, reserved_uuid);
            if (uuid) CFRelease(uuid);
        }

        // An unmanaged transient Space can still have a visible tiled view.
        if (!visible && managed_mode && !fullscreen && !order) continue;
        struct managed_space_presentation presentation;
        managed_space_capture_presentation(sid, &presentation);
        int window_count = buf_len(presentation.windows);
        if (visible) display->visible_window_count = window_count;

        if (indicator_bar_space_is_eligible(managed_mode, order != 0, reserved, fullscreen, focused, visible, window_count)) {
            int index = first_index + (int)i;
            struct view *view = fullscreen ? NULL : table_find(&g_space_manager.view, &sid);
            NSArray<NSString *> *apps = indicator_bar_app_names(&presentation, view, &g_window_manager);
            struct indicator_bar_ordered_space item = {
                .order = order ? order : index,
                .index = index,
                .pill = {
                    .target = { .display_id = display->id, .space_id = sid },
                    .title = [indicator_bar_space_title(sid, index, fullscreen, apps) copy],
                    .apps = [apps copy],
                    .selected = focused,
                    .visible = visible,
                    .fullscreen = fullscreen,
                },
            };
            buf_push(ordered, item);
        }
        managed_space_destroy_presentation(&presentation);
    }

    int count = buf_len(ordered);
    if (count > 1) qsort(ordered, count, sizeof(*ordered), indicator_bar_space_compare);
    for (int i = 0; i < count; ++i) buf_push(display->spaces, ordered[i].pill);
    display->space_count = count;
    buf_free(ordered);
}

static bool indicator_bar_collect_displays(struct indicator_bar_snapshot *snapshot)
{
    CFArrayRef topology = SLSCopyManagedDisplaySpaces(g_connection);
    if (!topology) return false;

    int index = 1;
    uint64_t focused_sid = g_space_manager.current_space_id;
    for (CFIndex i = 0; i < CFArrayGetCount(topology); ++i) {
        CFDictionaryRef display_info = CFArrayGetValueAtIndex(topology, i);
        CFArrayRef spaces = CFDictionaryGetValue(display_info, CFSTR("Spaces"));
        if (!spaces) continue;

        int first_index = index;
        index += (int)CFArrayGetCount(spaces);
        CFStringRef identifier = CFDictionaryGetValue(display_info, CFSTR("Display Identifier"));
        if (!identifier) continue;

        uint32_t did = display_id(identifier);
        if (!did || !CGDisplayIsActive(did)) continue;

        uint64_t visible_sid = indicator_bar_space_id(CFDictionaryGetValue(display_info, CFSTR("Current Space")));
        if (!visible_sid) visible_sid = SLSManagedDisplayGetCurrentSpace(g_connection, identifier);
        struct indicator_bar_display display = {
            .id = did,
            .bounds = indicator_bar_base_bounds(did),
            .visible_space_id = visible_sid,
        };
        indicator_bar_collect_spaces(&display, spaces, identifier, first_index, focused_sid);
        indicator_bar_collect_stacks(&display);
        buf_push(snapshot->displays, display);
    }
    snapshot->display_count = buf_len(snapshot->displays);
    CFRelease(topology);
    return true;
}

static struct indicator_bar_pill *indicator_bar_copy_pills(const struct indicator_bar_pill *source, int count)
{
    struct indicator_bar_pill *pills = NULL;
    for (int i = 0; i < count; ++i) {
        struct indicator_bar_pill pill = source[i];
        [pill.title retain];
        [pill.apps retain];
        buf_push(pills, pill);
    }
    return pills;
}

static void indicator_bar_update_stack_focus(struct view *view, struct indicator_bar_pill *pills, int count)
{
    int group = 0;
    uint32_t active = 0;
    for (int i = 0; i < count; ++i) {
        if (group != pills[i].group) {
            group = pills[i].group;
            struct window_node *node = view_find_window_node(view, pills[i].target.window_id);
            active = node ? node->window_order[0] : 0;
        }
        pills[i].selected = pills[i].target.window_id == active;
    }
}

static void indicator_bar_update_displays(struct indicator_bar_snapshot *snapshot,
                                         const struct indicator_bar_snapshot *previous, unsigned dirty)
{
    for (int i = 0; i < previous->display_count; ++i) {
        struct indicator_bar_display display = previous->displays[i];
        if (dirty & INDICATOR_BAR_GEOMETRY) display.bounds = indicator_bar_base_bounds(display.id);

        display.spaces = indicator_bar_copy_pills(display.spaces, display.space_count);
        if (dirty & INDICATOR_BAR_FOCUS) {
            for (int j = 0; j < display.space_count; ++j) {
                display.spaces[j].selected = display.spaces[j].target.space_id == g_space_manager.current_space_id;
            }
        }

        if (dirty & (INDICATOR_BAR_GEOMETRY | INDICATOR_BAR_STACKS)) {
            display.left = display.right = NULL;
            display.left_count = display.right_count = 0;
            indicator_bar_collect_stacks(&display);
        } else {
            display.left = indicator_bar_copy_pills(display.left, display.left_count);
            display.right = indicator_bar_copy_pills(display.right, display.right_count);
            if ((dirty & INDICATOR_BAR_FOCUS) && (display.left_count || display.right_count)) {
                struct view *view = table_find(&g_space_manager.view, &display.visible_space_id);
                if (view) {
                    indicator_bar_update_stack_focus(view, display.left, display.left_count);
                    indicator_bar_update_stack_focus(view, display.right, display.right_count);
                }
            }
        }
        buf_push(snapshot->displays, display);
    }
    snapshot->display_count = buf_len(snapshot->displays);
}

struct indicator_bar_snapshot *indicator_bar_capture(unsigned dirty, const struct indicator_bar_snapshot *previous)
{
    struct indicator_bar_snapshot *snapshot = calloc(1, sizeof(*snapshot));
    if (!snapshot) return NULL;
    snapshot->references = 1;
    snapshot->hidden = mission_control_is_active();
    @autoreleasepool {
        bool refreshed = (!previous || (dirty & INDICATOR_BAR_SPACES)) && indicator_bar_collect_displays(snapshot);
        if (!refreshed && previous) indicator_bar_update_displays(snapshot, previous, dirty);
    }
    return snapshot;
}

static void indicator_bar_release_pills(struct indicator_bar_pill *pills, int count)
{
    for (int i = 0; i < count; ++i) {
        [pills[i].title release];
        [pills[i].apps release];
    }
    buf_free(pills);
}

void indicator_bar_snapshot_destroy(struct indicator_bar_snapshot *snapshot)
{
    if (!snapshot || __atomic_sub_fetch(&snapshot->references, 1, __ATOMIC_ACQ_REL)) return;

    for (int i = 0; i < snapshot->display_count; ++i) {
        struct indicator_bar_display *display = &snapshot->displays[i];
        indicator_bar_release_pills(display->spaces, display->space_count);
        indicator_bar_release_pills(display->left, display->left_count);
        indicator_bar_release_pills(display->right, display->right_count);
    }
    buf_free(snapshot->displays);
    free(snapshot);
}
