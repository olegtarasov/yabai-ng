extern struct event_loop g_event_loop;
extern struct space_manager g_space_manager;
extern struct window_manager g_window_manager;

struct indicator_bar_action {
    uint64_t generation;
    struct indicator_bar_target target;
};

struct indicator_bar_reservation {
    uint64_t generation;
    uint32_t did;
    CGFloat height;
};

// The event thread owns the model and insets. The main thread takes the latest
// snapshot from this mailbox and owns all AppKit objects.
static bool g_indicator_bar_enabled;
static struct indicator_bar_padding g_indicator_bar_padding = { .top = 4, .bottom = 4 };
static unsigned g_indicator_bar_dirty;
static unsigned g_indicator_bar_dirty_events;
static uint64_t g_indicator_bar_generation;
static struct indicator_bar_snapshot *g_indicator_bar_model;
static struct indicator_bar_reservation *g_indicator_bar_reservations;
static pthread_mutex_t g_indicator_bar_mailbox_lock = PTHREAD_MUTEX_INITIALIZER;
static struct indicator_bar_snapshot *g_indicator_bar_pending;

bool indicator_bar_is_enabled(void)
{
    return g_indicator_bar_enabled;
}

struct indicator_bar_padding indicator_bar_get_padding(void)
{
    return g_indicator_bar_padding;
}

void indicator_bar_set_padding(struct indicator_bar_padding padding)
{
    if (padding.top == g_indicator_bar_padding.top &&
        padding.bottom == g_indicator_bar_padding.bottom) return;

    g_indicator_bar_padding = padding;
    indicator_bar_invalidate(INDICATOR_BAR_GEOMETRY);
}

void indicator_bar_invalidate(unsigned dirty)
{
    if (g_indicator_bar_enabled) g_indicator_bar_dirty |= dirty;
}

void indicator_bar_invalidate_signal(enum signal_type type, void *context)
{
    if (!g_indicator_bar_enabled) return;

    switch (type) {
    case SIGNAL_WINDOW_FOCUSED:
    case SIGNAL_SPACE_STACK_FOCUSED:
        indicator_bar_invalidate(INDICATOR_BAR_FOCUS);
        break;
    case SIGNAL_SPACE_STACKS_CHANGED:
        indicator_bar_invalidate(INDICATOR_BAR_STACKS);
        break;
    case SIGNAL_WINDOW_RESIZED: {
        struct window *window = context;
        if (window_manager_find_managed_window(&g_window_manager, window))
            indicator_bar_invalidate(INDICATOR_BAR_STACKS);
    } break;
    case SIGNAL_APPLICATION_LAUNCHED:
    case SIGNAL_APPLICATION_TERMINATED:
    case SIGNAL_APPLICATION_VISIBLE:
    case SIGNAL_APPLICATION_HIDDEN:
    case SIGNAL_WINDOW_CREATED:
    case SIGNAL_WINDOW_DESTROYED:
    case SIGNAL_WINDOW_MINIMIZED:
    case SIGNAL_WINDOW_DEMINIMIZED:
    case SIGNAL_SPACE_CREATED:
    case SIGNAL_SPACE_DESTROYED:
    case SIGNAL_MANAGED_SPACES_CHANGED:
        indicator_bar_invalidate(INDICATOR_BAR_SPACES);
        break;
    case SIGNAL_DISPLAY_ADDED:
    case SIGNAL_DISPLAY_REMOVED:
    case SIGNAL_DISPLAY_MOVED:
    case SIGNAL_DISPLAY_RESIZED:
    case SIGNAL_DOCK_DID_RESTART:
    case SIGNAL_SYSTEM_WOKE:
    case SIGNAL_MISSION_CONTROL_EXIT:
        indicator_bar_invalidate(INDICATOR_BAR_ALL);
        break;
    case SIGNAL_MENU_BAR_HIDDEN_CHANGED:
    case SIGNAL_DOCK_DID_CHANGE_PREF:
        indicator_bar_invalidate(INDICATOR_BAR_GEOMETRY | INDICATOR_BAR_STACKS);
        break;
    case SIGNAL_MISSION_CONTROL_ENTER:
        indicator_bar_invalidate(INDICATOR_BAR_FOCUS);
        break;
    default:
        break;
    }
}

void indicator_bar_invalidate_event(enum event_type type, void *context)
{
    if (!g_indicator_bar_enabled) return;

    switch (type) {
    case SPACE_CHANGED:
    case DISPLAY_CHANGED:
    case DISPLAY_MAIN_CHANGED:
        indicator_bar_invalidate(INDICATOR_BAR_ALL);
        break;
    case SLS_WINDOW_ORDERED:
    case SLS_WINDOW_VISIBILITY_CHANGED: {
        uint32_t wid = (uint32_t)(uintptr_t) context;
        if (!mission_control_is_active() && window_manager_find_window(&g_window_manager, wid))
            indicator_bar_invalidate(INDICATOR_BAR_SPACES);
    } break;
    default:
        break;
    }
}

CGFloat indicator_bar_reserved_height(uint32_t did)
{
    for (int i = 0; i < buf_len(g_indicator_bar_reservations); ++i) {
        if (g_indicator_bar_reservations[i].did == did)
            return g_indicator_bar_reservations[i].height;
    }
    return 0;
}

static void indicator_bar_refresh_layout(uint32_t did)
{
    if (CGDisplayIsActive(did)) space_manager_mark_spaces_invalid_for_display(&g_space_manager, did);
}

bool indicator_bar_set_enabled(bool enabled)
{
    if (enabled == g_indicator_bar_enabled) return true;
    if (enabled && !indicator_bar_ui_supported()) return false;

    g_indicator_bar_enabled = enabled;
    ++g_indicator_bar_generation;
    g_indicator_bar_dirty = INDICATOR_BAR_ALL;

    if (!enabled) {
        struct indicator_bar_reservation *old = g_indicator_bar_reservations;
        g_indicator_bar_reservations = NULL;
        for (int i = 0; i < buf_len(old); ++i) indicator_bar_refresh_layout(old[i].did);
        buf_free(old);
    }
    return true;
}

static void indicator_bar_render_pending(void *unused)
{
    (void) unused;
    pthread_mutex_lock(&g_indicator_bar_mailbox_lock);
    struct indicator_bar_snapshot *snapshot = g_indicator_bar_pending;
    g_indicator_bar_pending = NULL;
    pthread_mutex_unlock(&g_indicator_bar_mailbox_lock);

    indicator_bar_ui_apply(snapshot);
    indicator_bar_snapshot_destroy(snapshot);
}

void indicator_bar_publish_if_needed(bool reached_tail)
{
    if (!g_indicator_bar_dirty) return;
    if (!reached_tail && ++g_indicator_bar_dirty_events < 32) return;
    g_indicator_bar_dirty_events = 0;

    struct indicator_bar_snapshot *snapshot;
    if (g_indicator_bar_enabled) {
        snapshot = indicator_bar_capture(g_indicator_bar_dirty, g_indicator_bar_model);
    } else {
        snapshot = calloc(1, sizeof(*snapshot));
        if (snapshot) snapshot->references = 1;
    }
    g_indicator_bar_dirty = 0;
    if (!snapshot) return;

    snapshot->generation = g_indicator_bar_generation;
    snapshot->enabled = g_indicator_bar_enabled;
    snapshot->padding = g_indicator_bar_padding;
    indicator_bar_snapshot_destroy(g_indicator_bar_model);
    g_indicator_bar_model = snapshot;

    __atomic_add_fetch(&snapshot->references, 1, __ATOMIC_RELAXED);
    pthread_mutex_lock(&g_indicator_bar_mailbox_lock);
    struct indicator_bar_snapshot *previous = g_indicator_bar_pending;
    g_indicator_bar_pending = snapshot;
    pthread_mutex_unlock(&g_indicator_bar_mailbox_lock);

    if (previous) {
        indicator_bar_snapshot_destroy(previous);
    } else {
        dispatch_async_f(dispatch_get_main_queue(), NULL, indicator_bar_render_pending);
    }
}

bool indicator_bar_pass_mouse_event(CGEventType type, CGEventRef event)
{
    static unsigned buttons;

    // Let AppKit finish each click that starts on a pill. A drag that starts
    // elsewhere must still reach yabai after the pointer crosses the bar.
    switch (type) {
    case kCGEventLeftMouseDown:
    case kCGEventRightMouseDown: {
        unsigned button = type == kCGEventLeftMouseDown ? 1 : 2;
        if (indicator_bar_ui_hit_test(CGEventGetLocation(event))) {
            buttons |= button;
            return true;
        }
        buttons &= ~button;
    } break;
    case kCGEventLeftMouseDragged:
    case kCGEventRightMouseDragged:
        return buttons & (type == kCGEventLeftMouseDragged ? 1 : 2);
    case kCGEventLeftMouseUp:
    case kCGEventRightMouseUp: {
        unsigned button = type == kCGEventLeftMouseUp ? 1 : 2;
        bool handled = buttons & button;
        buttons &= ~button;
        return handled;
    }
    case kCGEventMouseMoved:
        return indicator_bar_ui_hit_test(CGEventGetLocation(event));
    default:
        break;
    }
    return false;
}

void indicator_bar_post_action(uint64_t generation, struct indicator_bar_target target)
{
    struct indicator_bar_action *action = malloc(sizeof(*action));
    if (!action) return;
    *action = (struct indicator_bar_action) { .generation = generation, .target = target };
    event_loop_post(&g_event_loop, INDICATOR_BAR_ACTION, action, 0);
}

void indicator_bar_handle_action(void *context)
{
    struct indicator_bar_action action = *(struct indicator_bar_action *) context;
    free(context);
    if (!g_indicator_bar_enabled || action.generation != g_indicator_bar_generation || mission_control_is_active()) return;

    struct indicator_bar_target target = action.target;
    if (!target.space_id || space_display_id(target.space_id) != target.display_id) return;
    if (!target.window_id) {
        space_manager_focus_space(target.space_id);
        return;
    }

    if (display_space_id(target.display_id) != target.space_id) return;
    struct window *window = window_manager_find_window(&g_window_manager, target.window_id);
    if (!window || window->application->pid != target.pid) return;
    if (!__sync_bool_compare_and_swap(&window->id_ptr, &window->id, &window->id)) return;

    struct view *view = window_manager_find_managed_window(&g_window_manager, window);
    if (!view || view->sid != target.space_id) return;
    struct window_node *node = view_find_window_node(view, target.window_id);
    if (node && node->window_count > 1)
        window_manager_focus_window_with_raise(&window->application->psn, window->id, window->ref);
}

void indicator_bar_post_reservation(uint64_t generation, uint32_t did, CGFloat height)
{
    struct indicator_bar_reservation *reservation = malloc(sizeof(*reservation));
    if (!reservation) return;
    *reservation = (struct indicator_bar_reservation) { .generation = generation, .did = did, .height = height };
    event_loop_post(&g_event_loop, INDICATOR_BAR_RESERVATION, reservation, 0);
}

void indicator_bar_post_screen_change(void)
{
    event_loop_post(&g_event_loop, INDICATOR_BAR_SCREEN_CHANGE, NULL, 0);
}

void indicator_bar_handle_reservation(void *context)
{
    struct indicator_bar_reservation reservation = *(struct indicator_bar_reservation *) context;
    free(context);
    if (!g_indicator_bar_enabled || reservation.generation != g_indicator_bar_generation) return;

    int i = 0;
    while (i < buf_len(g_indicator_bar_reservations) && g_indicator_bar_reservations[i].did != reservation.did) ++i;
    if (i < buf_len(g_indicator_bar_reservations)) {
        if (reservation.height == g_indicator_bar_reservations[i].height) return;
        if (reservation.height > 0) {
            g_indicator_bar_reservations[i].height = reservation.height;
        } else {
            buf_del(g_indicator_bar_reservations, i);
        }
    } else if (reservation.height > 0 && CGDisplayIsActive(reservation.did)) {
        buf_push(g_indicator_bar_reservations, reservation);
    } else {
        return;
    }
    indicator_bar_refresh_layout(reservation.did);
}
