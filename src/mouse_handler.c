extern struct event_loop g_event_loop;
extern volatile bool __pending_gesture;
extern volatile uint64_t __last_gesture_time;

static inline uint8_t mouse_mod_from_cgflags(uint32_t cgflags)
{
    uint8_t flags = 0;

    if ((cgflags & kCGEventFlagMaskAlternate)   == kCGEventFlagMaskAlternate)   flags |= MOUSE_MOD_ALT;
    if ((cgflags & kCGEventFlagMaskShift)       == kCGEventFlagMaskShift)       flags |= MOUSE_MOD_SHIFT;
    if ((cgflags & kCGEventFlagMaskCommand)     == kCGEventFlagMaskCommand)     flags |= MOUSE_MOD_CMD;
    if ((cgflags & kCGEventFlagMaskControl)     == kCGEventFlagMaskControl)     flags |= MOUSE_MOD_CTRL;
    if ((cgflags & kCGEventFlagMaskSecondaryFn) == kCGEventFlagMaskSecondaryFn) flags |= MOUSE_MOD_FN;

    return flags;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wswitch"
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static MOUSE_HANDLER(mouse_handler)
{
    struct mouse_state *mouse_state = context;
    if (indicator_bar_pass_mouse_event(type, event)) return event;

    switch (type) {
    case kCGEventTapDisabledByTimeout:
    case kCGEventTapDisabledByUserInput: {
        CFMachPortRef handle = __atomic_load_n(&mouse_state->handle, __ATOMIC_RELAXED);
        if (handle) CGEventTapEnable(handle, true);
    } break;
    case kCGEventLeftMouseDown:
    case kCGEventRightMouseDown: {
        uint8_t mod = mouse_mod_from_cgflags(CGEventGetFlags(event));
        event_loop_post(&g_event_loop, MOUSE_DOWN, (void *) CFRetain(event), mod);

        if (mod == mouse_state->modifier) {
            mouse_state->consume_mouse_click = true;
            mouse_state->consumed_event = (CGEventRef) CFRetain(event);
            return NULL;
        }
    } break;
    case kCGEventLeftMouseUp:
    case kCGEventRightMouseUp: {
        uint8_t mod = mouse_mod_from_cgflags(CGEventGetFlags(event));
        event_loop_post(&g_event_loop, MOUSE_UP, (void *) CFRetain(event), mod);

        if (mouse_state->consume_mouse_click) {
            if (!mouse_state->drag_detected) {
                CGEventTapPostEvent(proxy, mouse_state->consumed_event);
                CGEventTapPostEvent(proxy, event);
            }

            mouse_state->drag_detected = false;
            mouse_state->consume_mouse_click = false;
            CFRelease(mouse_state->consumed_event);
            return NULL;
        }
    } break;
    case kCGEventLeftMouseDragged:
    case kCGEventRightMouseDragged: {
        uint8_t mod = mouse_mod_from_cgflags(CGEventGetFlags(event));
        mouse_state->drag_detected = true;
        event_loop_post(&g_event_loop, MOUSE_DRAGGED, (void *) CFRetain(event), mod);
    } break;
    case kCGEventMouseMoved: {
        uint8_t mod = mouse_mod_from_cgflags(CGEventGetFlags(event));
        if (mod == mouse_state->modifier) return event;

        event_loop_post(&g_event_loop, MOUSE_MOVED, (void *) CFRetain(event), mod);
    } break;
    case /* kCGSEventDockControl */ 30: {
        int type = CGEventGetIntegerValueField(event, /* kCGEventGestureHIDType */ 110);
        if (type == /* kIOHIDEventTypeDockSwipe */ 23) {
            int motion = CGEventGetIntegerValueField(event, /* kCGEventGestureSwipeMotion */ 123);
            if (motion == /* kCGGestureMotionHorizontal */ 1) {
                int phase = CGEventGetIntegerValueField(event, /* kCGEventGesturePhase */ 132);
                if (phase == /* kCGSGesturePhaseBegan */ 1) {
                    __atomic_store_n(&__pending_gesture, true, __ATOMIC_RELEASE);
                } else if (phase == /* kCGSGesturePhaseEnded */ 4 || phase == /* kCGSGesturePhaseCancelled */ 8) {
                    __atomic_store_n(&__pending_gesture, false, __ATOMIC_RELEASE);
                    __atomic_store_n(&__last_gesture_time, read_os_timer(), __ATOMIC_RELEASE);
                }
            }
        }
    } break;
    }

    return event;
}
#pragma clang diagnostic pop

void mouse_window_info_populate(struct mouse_state *ms, struct mouse_window_info *info)
{
    CGRect frame = ms->window->frame;

    info->dx = frame.origin.x    - ms->window_frame.origin.x;
    info->dy = frame.origin.y    - ms->window_frame.origin.y;
    info->dw = frame.size.width  - ms->window_frame.size.width;
    info->dh = frame.size.height - ms->window_frame.size.height;

    info->changed_x = info->dx != 0.0f;
    info->changed_y = info->dy != 0.0f;
    info->changed_w = info->dw != 0.0f;
    info->changed_h = info->dh != 0.0f;

    info->changed_position = info->changed_x || info->changed_y;
    info->changed_size     = info->changed_w || info->changed_h;
}

void mouse_begin_drag(struct mouse_state *ms, struct window *window, CGPoint point)
{
    mouse_cancel_drag(ms, 0);
    managed_space_begin_window_drag(&g_managed_space, window);
    ms->window = window;
    ms->window_frame = window->frame;
    ms->down_location = point;
    ms->direction = 0;
}

void mouse_end_drag(struct mouse_state *ms, bool commit)
{
    mouse_clear_drop_feedback(ms);
    managed_space_end_window_drag(&g_managed_space, commit);
    ms->window = NULL;
    ms->current_action = MOUSE_MODE_NONE;
    ms->direction = 0;
}

void mouse_cancel_drag(struct mouse_state *ms, uint32_t window_id)
{
    struct window *window = ms->window;
    struct window *managed = window ? native_tab_managed_window(&g_window_manager, window) : NULL;
    if (window_id && (!window || (window->id != window_id && (!managed || managed->id != window_id)))) {
        if (managed_space_cancel_window_drag(&g_managed_space, window_id)) mouse_end_drag(ms, false);
        return;
    }

    mouse_end_drag(ms, false);
}

enum mouse_drop_action mouse_determine_drop_action(struct mouse_state *ms, struct window_node *src_node, struct window *dst_window, CGPoint point, uint8_t mod)
{
    CGRect  f    = dst_window->frame;
    CGPoint wp   = { point.x - f.origin.x, point.y - f.origin.y };
    CGRect  c    = {{ 0.25f * f.size.width, 0.25f * f.size.height }, { 0.50f * f.size.width, 0.50f * f.size.height }};
    CGPoint t[3] = {{ 0.0f, 0.0f}, { 0.5f * f.size.width, 0.5f * f.size.height }, { f.size.width, 0.0f }};
    CGPoint r[3] = {{ f.size.width, 0.0f }, { 0.5f * f.size.width, 0.5f * f.size.height }, { f.size.width, f.size.height }};
    CGPoint b[3] = {{ f.size.width, f.size.height }, { 0.5f * f.size.width, 0.5f * f.size.height }, { 0.0f, f.size.height }};
    CGPoint l[3] = {{ 0.0f, f.size.height }, { 0.5f * f.size.width, 0.5f * f.size.height }, { 0.0f, 0.0f }};

    if ((CGRectContainsPoint(c, wp)) && (src_node->window_count == 1)) {
        enum mouse_mode action = (mod == ms->modifier && ms->drop_action_modifier_configured) ? ms->drop_action_modifier : ms->drop_action;
        return action == MOUSE_MODE_STACK ? MOUSE_DROP_ACTION_STACK : MOUSE_DROP_ACTION_SWAP;
    } else if (triangle_contains_point(t, wp)) {
        return MOUSE_DROP_ACTION_WARP_TOP;
    } else if (triangle_contains_point(r, wp)) {
        return MOUSE_DROP_ACTION_WARP_RIGHT;
    } else if (triangle_contains_point(b, wp)) {
        return MOUSE_DROP_ACTION_WARP_BOTTOM;
    } else if (triangle_contains_point(l, wp)) {
        return MOUSE_DROP_ACTION_WARP_LEFT;
    }

    return MOUSE_DROP_ACTION_NONE;
}

static int mouse_drop_feedback_direction(enum mouse_drop_action action)
{
    switch (action) {
    case MOUSE_DROP_ACTION_STACK:
    case MOUSE_DROP_ACTION_SWAP:        return STACK;
    case MOUSE_DROP_ACTION_WARP_TOP:    return DIR_NORTH;
    case MOUSE_DROP_ACTION_WARP_RIGHT:  return DIR_EAST;
    case MOUSE_DROP_ACTION_WARP_BOTTOM: return DIR_SOUTH;
    case MOUSE_DROP_ACTION_WARP_LEFT:   return DIR_WEST;
    case MOUSE_DROP_ACTION_NONE:        return 0;
    }

    return 0;
}

static bool mouse_empty_drop_feedback_area(struct view *src_view, struct view *dst_view, struct area *area)
{
    if (!src_view || !dst_view || src_view->sid == dst_view->sid) return false;
    if (dst_view->layout != VIEW_BSP && dst_view->layout != VIEW_STACK) return false;
    if (!dst_view->root || dst_view->root->left || dst_view->root->right || dst_view->root->window_count) return false;
    if (dst_view->root->area.w <= 0.0f || dst_view->root->area.h <= 0.0f) return false;

    *area = dst_view->root->area;
    return true;
}

static bool mouse_owns_drop_feedback(struct mouse_state *ms, struct window_node *node)
{
    return ms->feedback_window_id && node == ms->feedback_node &&
           node->feedback_window.id == ms->feedback_window_id;
}

void mouse_clear_drop_feedback(struct mouse_state *ms)
{
    // Nodes can be removed or replaced while a drag is in progress. Look up the
    // live feedback instead of dereferencing the retained target-node pointer.
    struct window_node *feedback_node = NULL;
    if (ms->feedback_node || ms->feedback_window_id) {
        table_for (struct window_node *node, g_window_manager.insert_feedback, {
            if (mouse_owns_drop_feedback(ms, node)) feedback_node = node;
        })
    }

    ms->feedback_node = NULL;
    ms->feedback_window_id = 0;
    if (feedback_node) {
        feedback_node->insert_dir = 0;
        insert_feedback_destroy(feedback_node);
    }

    insert_feedback_destroy(&ms->empty_feedback_node);
    memset(&ms->empty_feedback_node, 0, sizeof(ms->empty_feedback_node));
    ms->empty_feedback_sid = 0;
}

void mouse_update_drop_feedback(struct mouse_state *ms, struct view *src_view, struct view *dst_view, struct window_node *src_node, struct window_node *dst_node, struct window *dst_window, CGPoint point, uint8_t mod)
{
    if (!ms->window || !src_node || !src_view || !dst_view ||
        !space_is_user(dst_view->sid) || space_is_fullscreen(dst_view->sid) ||
        (dst_view->layout != VIEW_BSP && dst_view->layout != VIEW_STACK)) {
        mouse_clear_drop_feedback(ms);
        return;
    }

    if (dst_node && dst_window && src_node != dst_node) {
        int direction = mouse_drop_feedback_direction(mouse_determine_drop_action(ms, src_node, dst_window, point, mod));
        if (!direction) {
            mouse_clear_drop_feedback(ms);
            return;
        }

        if (!mouse_owns_drop_feedback(ms, dst_node) || ms->empty_feedback_sid) mouse_clear_drop_feedback(ms);
        if (dst_node->insert_dir != direction || !dst_node->feedback_window.id) {
            dst_node->insert_dir = direction;
            insert_feedback_show(dst_node);
        }
        ms->feedback_node = dst_node;
        ms->feedback_window_id = dst_node->feedback_window.id;
        return;
    }

    if (!view_check_flag(dst_view, VIEW_IS_VALID)) view_update(dst_view);
    struct area area;
    if (!mouse_empty_drop_feedback_area(src_view, dst_view, &area)) {
        mouse_clear_drop_feedback(ms);
        return;
    }

    struct window_node *empty_node = &ms->empty_feedback_node;
    if (ms->empty_feedback_sid == dst_view->sid &&
        empty_node->area.x == area.x && empty_node->area.y == area.y &&
        empty_node->area.w == area.w && empty_node->area.h == area.h &&
        empty_node->window_order[0] == ms->window->id) return;

    mouse_clear_drop_feedback(ms);
    empty_node->area = area;
    empty_node->insert_dir = STACK;
    empty_node->window_order[0] = ms->window->id;
    empty_node->feedback_is_transient = true;
    ms->empty_feedback_sid = dst_view->sid;
    insert_feedback_show(empty_node);
}

static void mouse_drop_move_window_to_space(struct window *window, uint64_t sid)
{
    native_tab_move_window_group_to_space(&g_window_manager, window, sid);
    SLSSpaceSetFrontPSN(g_connection, sid, window->application->psn);
}

void mouse_drop_action_stack(struct window_manager *wm, struct view *src_view, struct window *src_window, struct view *dst_view, struct window *dst_window)
{
    struct window_node *dst_node = view_find_window_node(dst_view, dst_window->id);
    if (!dst_node || dst_node->window_count+1 >= NODE_MAX_WINDOW_COUNT) {
        struct window_node *src_node = view_find_window_node(src_view, src_window->id);
        if (src_node) window_node_flush(src_node);
        return;
    }

    space_manager_untile_window(src_view, src_window);
    window_manager_remove_managed_window(wm, src_window->id);

    dst_node = view_find_window_node(dst_view, dst_window->id);
    if (dst_node->window_count+1 < NODE_MAX_WINDOW_COUNT) {
        if (src_view->sid != dst_view->sid) mouse_drop_move_window_to_space(src_window, dst_view->sid);
        view_stack_window_node(dst_node, src_window);
        window_manager_add_managed_window(wm, src_window, dst_view);
        window_manager_adjust_layer(src_window, LAYER_BELOW);
        window_node_order_stack_windows(dst_node);

        if (dst_node->zoom) {
            window_manager_animate_window((struct window_capture) { src_window, dst_node->zoom->area.x, dst_node->zoom->area.y, dst_node->zoom->area.w, dst_node->zoom->area.h });
        } else {
            window_manager_animate_window((struct window_capture) { src_window, dst_node->area.x, dst_node->area.y, dst_node->area.w, dst_node->area.h });
        }

        event_signal_push(SIGNAL_SPACE_STACKS_CHANGED, (void *)(uintptr_t) dst_view->sid);
    }
}

void mouse_drop_action_swap(struct window_manager *wm, struct view *src_view, struct window_node *src_node, struct window *src_window, struct view *dst_view, struct window_node *dst_node, struct window *dst_window)
{
    if (window_node_contains_window(src_node, src_view->insertion_point)) {
        src_view->insertion_point = dst_window->id;
    } else if (window_node_contains_window(dst_node, dst_view->insertion_point)) {
        dst_view->insertion_point = src_window->id;
    }

    bool swaps_stack = src_node->window_count > 1 || dst_node->window_count > 1;
    window_node_swap_window_list(src_node, dst_node);

    if (src_view->sid != dst_view->sid) {
        for (int i = 0; i < src_node->window_count; ++i) {
            struct window *window = window_manager_find_window(wm, src_node->window_list[i]);
            window_manager_remove_managed_window(wm, src_node->window_list[i]);
            mouse_drop_move_window_to_space(window, src_view->sid);
            window_manager_add_managed_window(wm, window, src_view);
        }

        for (int i = 0; i < dst_node->window_count; ++i) {
            struct window *window = window_manager_find_window(wm, dst_node->window_list[i]);
            window_manager_remove_managed_window(wm, dst_node->window_list[i]);
            mouse_drop_move_window_to_space(window, dst_view->sid);
            window_manager_add_managed_window(wm, window, dst_view);
        }
    }

    struct window_capture *window_list = NULL;
    window_node_capture_windows(src_node, &window_list);
    window_node_capture_windows(dst_node, &window_list);
    window_manager_animate_window_list(window_list, ts_buf_len(window_list));

    if (swaps_stack) {
        event_signal_push(SIGNAL_SPACE_STACKS_CHANGED, (void *)(uintptr_t) src_view->sid);
        if (src_view->sid != dst_view->sid) {
            event_signal_push(SIGNAL_SPACE_STACKS_CHANGED, (void *)(uintptr_t) dst_view->sid);
        }
    }
}

void mouse_drop_action_warp(struct window_manager *wm, struct view *src_view, struct window_node *src_node, struct window *src_window, struct view *dst_view, struct window_node *dst_node, struct window *dst_window, enum window_node_split split, enum window_node_child child)
{
    if ((src_node->parent && dst_node->parent) &&
        (src_node->parent == dst_node->parent) &&
        (src_node->window_count == 1)) {
        if (dst_node->parent->split == split) {
            mouse_drop_action_swap(wm, src_view, src_node, src_window, dst_view, dst_node, dst_window);
            return;
        } else {
            dst_node->parent->split = split;
            dst_node->parent->child = child;
        }
    } else {
        dst_node->split = split;
        dst_node->child = child;
    }

    struct window_node *src_node_rm = view_remove_window_node(src_view, src_window);
    window_manager_remove_managed_window(wm, src_window->id);
    window_manager_purify_window(wm, src_window);

    if (src_view->sid != dst_view->sid) mouse_drop_move_window_to_space(src_window, dst_view->sid);
    struct window_node *src_node_add = view_add_window_node_with_insertion_point(dst_view, src_window, dst_window->id);
    window_manager_add_managed_window(wm, src_window, dst_view);

    struct window_capture *window_list = NULL;

    if (src_node_rm) {
        window_node_capture_windows(src_node_rm, &window_list);
    }

    if (src_node_rm != src_node_add && src_node_rm != src_node_add->parent) {
        window_node_capture_windows(src_node_add, &window_list);
    }

    window_manager_animate_window_list(window_list, ts_buf_len(window_list));
}

void mouse_drop_no_target(struct space_manager *sm, struct window_manager *wm, struct view *src_view, struct view *dst_view, struct window *window, struct window_node *node)
{
    if (src_view->sid == dst_view->sid) {
        window_node_flush(node);
    } else {
        space_manager_untile_window(src_view, window);
        window_manager_remove_managed_window(wm, window->id);
        window_manager_purify_window(wm, window);

        mouse_drop_move_window_to_space(window, dst_view->sid);
        struct view *view = space_manager_tile_window_on_space(sm, window, dst_view->sid);
        window_manager_add_managed_window(wm, window, view);
    }
}

void mouse_drop_try_adjust_bsp_grid(struct window_manager *wm, struct view *view, struct window *window, struct mouse_window_info *info)
{
    bool success = true;

    if (view->layout != VIEW_BSP) {
        success = false;
        goto end;
    }

    if (info->changed_position) {
        uint8_t direction = 0;
        if (info->changed_x) direction |= HANDLE_LEFT;
        if (info->changed_y) direction |= HANDLE_TOP;
        if (window_manager_resize_window_relative(wm, window, direction, info->dx, info->dy, true) == WINDOW_OP_ERROR_INVALID_DST_NODE) {
            success = false;
        }
    }

    if (info->changed_size) {
        uint8_t direction = 0;
        if (info->changed_w && !info->changed_x) direction |= HANDLE_RIGHT;
        if (info->changed_h && !info->changed_y) direction |= HANDLE_BOTTOM;
        if (window_manager_resize_window_relative(wm, window, direction, info->dw, info->dh, true) == WINDOW_OP_ERROR_INVALID_DST_NODE) {
            success = false;
        }
    }

end:
    if (!success) {
        struct window_node *node = view_find_window_node(view, window->id);
        if (node) window_node_flush(node);
    }
}

void mouse_state_init(struct mouse_state *state)
{
    state->modifier    = MOUSE_MOD_FN;
    state->action1     = MOUSE_MODE_MOVE;
    state->action2     = MOUSE_MODE_RESIZE;
    state->drop_action = MOUSE_MODE_SWAP;
    state->drop_action_modifier = MOUSE_MODE_SWAP;
    state->drop_action_modifier_configured = false;
}

bool mouse_handler_begin(struct mouse_state *mouse_state, uint32_t mask)
{
    if (mouse_state->handle) return true;

    mouse_state->handle = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, mouse_handler, mouse_state);
    if (!mouse_state->handle) return false;

    if (!CGEventTapIsEnabled(mouse_state->handle)) {
        CFMachPortInvalidate(mouse_state->handle);
        CFRelease(mouse_state->handle);
        return false;
    }

    mouse_state->runloop_source = CFMachPortCreateRunLoopSource(NULL, mouse_state->handle, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), mouse_state->runloop_source, kCFRunLoopCommonModes);

    return true;
}

void mouse_handler_end(struct mouse_state *mouse_state)
{
    mouse_cancel_drag(mouse_state, 0);
    if (!mouse_state->handle) return;

    CGEventTapEnable(mouse_state->handle, false);
    CFMachPortInvalidate(mouse_state->handle);
    CFRunLoopRemoveSource(CFRunLoopGetMain(), mouse_state->runloop_source, kCFRunLoopCommonModes);
    CFRelease(mouse_state->runloop_source);
    CFRelease(mouse_state->handle);
    __atomic_store_n(&mouse_state->handle, NULL, __ATOMIC_RELEASE);
}
