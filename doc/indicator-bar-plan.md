# Built-in Liquid Glass indicators

The yabai-ng daemon renders space pills at the center of each display and stack
window pills at its left and right edges. Use `yabai -m config indicator_bar on`
to enable it, `off` to disable it, and omit the value to read the setting. The
default is off. Rendering, updates, clicks, and layout reservation are part of
the daemon. The bar is available on macOS 26 and later in builds with the
Liquid Glass SDK. The daemon keeps its existing deployment target.

## 1. Prototype the panel

- Use the daemon's existing AppKit main loop. Make small borderless,
  non-activating panels with `NSGlassEffectView` and semantic system colors.
  Prove backdrop sampling on the desktop and above a window. Verify appearance
  under foreground and LaunchAgent startup.
- Size each panel to its group and let the existing mouse tap pass pill clicks
  through to AppKit. Clicks in the gaps between groups reach the desktop or
  application underneath. Verify that clicks don't activate yabai or begin
  window drags.
- Observe space switches, native fullscreen, Mission Control, and App Exposé.
  Show the fullscreen overlay when eligible and hide the panels during
  system overviews.

## 2. Derive and present the pills

- In managed mode, show visible or occupied managed spaces in managed order.
  Use the managed name, ordinary label, or Mission Control index in that
  order. Follow with unique displayable app glyphs.
- In ordinary mode, use Mission Control order for visible or occupied user
  spaces. Show a reserved secondary workspace while visible in managed mode.
  Its presence on the bar leaves reconciliation and window placement intent
  under the managed-space subsystem.
- Put native fullscreen spaces in a distinct icon-only group in Mission
  Control order when visible, focused, or occupied. Highlight the focused
  space and distinguish other spaces visible on their displays.
- Show up to two multi-window groups on the display's visible tiled space.
  Place a full-space stack on the left. Assign split stacks by their frame
  midpoint. Keep logical tab order and highlight the stack's active window.
  Use cached window titles with the app name and window ID as fallbacks.
- Keep the row height fixed. Shorten stack titles and condense app glyphs
  before using an overflow menu. Preserve access to entries through overflow
  and give all controls accessible names.

## 3. Connect events and actions

- Derive a read-only snapshot on the daemon event thread. Reuse the
  displayable-window rules, managed identities, and existing layout tree.
  Collect a coherent topology and cache the snapshot for focus-only updates.
- Invalidate on space, window, layout, and display events. Coalesce queued
  changes and publish the latest immutable snapshot to the main thread.
  Keep AppKit only on the main thread. The enable generation protects
  reservations and actions from older snapshots.
- Send a clicked space or window ID through the internal event queue. Check
  current membership and use the existing focus routines. Apply highlights
  from observed focus.

## 4. Reserve the row in tiling geometry

- Derive the panel origin from the same constrained display bounds used by
  tiling. Account for the system menu bar, notch, Dock, and any separate
  external bar. Add the built-in row height and gaps before per-space padding.
- Apply each display's inset when the corresponding AppKit surface is
  available. Refresh visible tiled layouts and invalidate inactive ones.
  Holding the inset during Mission Control avoids window movement during
  the overview. Reserve zero on a native fullscreen display and keep the
  built-in row clear when using yabai's windowed fullscreen command.
- Use the existing screen and system events for geometry changes. Clear
  reservations when panels are torn down or a display disappears.

## 5. Install the icon font as a Homebrew dependency

- Use the official `font-sketchybar-app-font` Homebrew cask. List the yabai-ng
  formula and the font cask in the Brewfile so Homebrew Bundle can install both.
  Include the cask install command in the formula and standalone installer.
- Open the installed font with Core Text. Resolve codepoints from the file's
  `APPM` metadata and give existing app aliases precedence when the font
  contains their glyphs. Keep space labels usable when the font is absent.
- Read the installed font on first use. Restart yabai after installing or
  upgrading the font.
- Select an SDK with native Liquid Glass in the release build and retain
  runtime availability guards.

## 6. Verify and deliver

- Run `make clean-build && make`, `make -C tests`, the managed provider
  boundary check, and `git diff --check`. Cover pill visibility/order,
  stack side, focus-only snapshots, compact layout, glyphs, and insets.
- Verify on the desktop using a local build. Exercise the center and both
  edges, clickable focus, stack edits, native fullscreen, appearance, overflow,
  and repeated toggles. Check that the inset matches the row with the menu
  bar and notch. Where the hardware and services are available, exercise
  display reconnects, native tab handoff, and managed UUID retention across
  a Dock restart.
- Restore the desktop and remove test fixtures. Commit and push to the
  remote. Publication is deferred for this task.
