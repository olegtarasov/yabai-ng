#ifndef INDICATOR_BAR_H
#define INDICATOR_BAR_H

enum indicator_bar_dirty {
    INDICATOR_BAR_FOCUS = 1 << 0,
    INDICATOR_BAR_SPACES = 1 << 1,
    INDICATOR_BAR_STACKS = 1 << 2,
    INDICATOR_BAR_GEOMETRY = 1 << 3,
    INDICATOR_BAR_ALL = (1 << 4) - 1
};

struct indicator_bar_target {
    uint32_t display_id;
    uint64_t space_id;
    uint32_t window_id; // Zero for a space pill.
    pid_t pid;
};

struct indicator_bar_pill {
    struct indicator_bar_target target;
    NSString *title;
    NSArray<NSString *> *apps;
    bool selected;
    bool visible;
    bool fullscreen;
    int group; // One-based stack group, zero for spaces.
};

struct indicator_bar_display {
    uint32_t id;
    CGRect bounds; // Quartz points, constrained before adding the built-in row.
    bool fullscreen;
    uint64_t visible_space_id;
    int visible_window_count;
    struct indicator_bar_pill *spaces;
    int space_count;
    struct indicator_bar_pill *left;
    int left_count;
    struct indicator_bar_pill *right;
    int right_count;
};

struct indicator_bar_padding {
    int top;
    int bottom;
};

struct indicator_bar_snapshot {
    unsigned references;
    uint64_t generation;
    bool enabled;
    bool hidden;
    struct indicator_bar_padding padding;
    struct indicator_bar_display *displays;
    int display_count;
};

struct indicator_bar_snapshot *indicator_bar_capture(unsigned dirty, const struct indicator_bar_snapshot *previous);
void indicator_bar_snapshot_destroy(struct indicator_bar_snapshot *snapshot);
CGRect indicator_bar_base_bounds(uint32_t did);

bool indicator_bar_ui_supported(void);
void indicator_bar_ui_apply(const struct indicator_bar_snapshot *snapshot);
bool indicator_bar_ui_hit_test(CGPoint point);
bool indicator_bar_pass_mouse_event(CGEventType type, CGEventRef event);
void indicator_bar_post_action(uint64_t generation, struct indicator_bar_target target);
void indicator_bar_post_reservation(uint64_t generation, uint32_t did, CGFloat height);
void indicator_bar_post_screen_change(void);

bool indicator_bar_set_enabled(bool enabled);
bool indicator_bar_is_enabled(void);
struct indicator_bar_padding indicator_bar_get_padding(void);
void indicator_bar_set_padding(struct indicator_bar_padding padding);
void indicator_bar_invalidate(unsigned dirty);
void indicator_bar_invalidate_signal(enum signal_type type, void *context);
void indicator_bar_invalidate_event(enum event_type type, void *context);
void indicator_bar_publish_if_needed(bool reached_tail);
CGFloat indicator_bar_reserved_height(uint32_t did);
void indicator_bar_handle_action(void *context);
void indicator_bar_handle_reservation(void *context);

#endif
