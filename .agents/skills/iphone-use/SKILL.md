---
name: iphone-use
description: Drive a real iPhone through macOS iPhone Mirroring via the iphone MCP server or scripts/device/iphone. Use when verifying real-device UI, permissions, or hardware flows that iOS Simulator tools cannot cover.
---

# iphone-use

Use this skill to inspect and drive a physical iPhone over macOS iPhone Mirroring with no code signing or WebDriverAgent. Prefer the `iphone` MCP server tools (`iphone_open`, `iphone_screenshot`, `iphone_elements`, `iphone_tap`, `iphone_tap_text`, `iphone_type`, `iphone_scroll`, `iphone_swipe`, `iphone_key`, `iphone_launch`) or call `scripts/device/iphone` directly.

## When to use it

- Testing real-device features (on-device models, speech, microphone, EventKit permissions, physical layout) where Simulator tools are not enough.
- Driving apps on a connected iPhone without building or signing a UI test runner.

## The look-act-look loop

1. Connect: call `iphone_open` once if iPhone Mirroring is not already on screen.
2. Look: call `iphone_elements` to get visible text with centre `(x, y)` and bounding boxes in phone points. Call `iphone_screenshot` when you need visual layout, icons, or non-text controls.
3. Act: prefer `iphone_tap_text` for labeled buttons and tabs (pass `nth` if ambiguous). Use `iphone_tap` for icons or exact coordinates, `iphone_type` after focusing a field, `iphone_scroll` to scroll, and `iphone_key` for Home, Switcher, or Spotlight.
4. Look again: call `iphone_elements` or `iphone_screenshot` after each action to confirm the screen changed before taking the next step.

Coordinates are always phone points from the top-left of the Mirroring window, even though `iphone_screenshot` downscales images to at most 800 px tall.

## Gotchas

- The iPhone must be locked and nearby for Mirroring to connect.
- `devicectl` launch works during Mirroring; `iphone_launch` can also open apps via Spotlight.
- Text fields need a press, not a bare click. `iphone_tap` holds for 100 ms to focus them.
- Scrolling uses scroll-wheel events (`iphone_scroll`), not touch drags. Positive `dy` scrolls down the page.
- System alerts need taps on the lower half of a button.
- Avoid long-press on Home Screen icons, which opens the Delete App menu.
- Mirroring does not show the Dynamic Island. Check Live Activities on the unlocked phone with `devicectl device capture screenshot`.
- The `.mcp.json` entry uses a relative path, so the MCP server must start from the repo root or be configured with an absolute path.
