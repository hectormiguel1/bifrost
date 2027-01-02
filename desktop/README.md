# Running a desktop window

`desktop` opens an SDL3 window by default. It runs the event loop, builds the view and submits Vulkan commands on the main thread. On macOS this host uses MoltenVK. The [experimental Metal example](../docs/renderers.md#experimental-metal-on-macos) has its own window loop. To use GLFW instead, see the [GLFW host](glfw/README.md).

## Dependencies

Install SDL3 development files and a Vulkan driver. On Windows, make `SDL3.lib` available to the linker and ship `SDL3.dll` with the executable. On macOS, install MoltenVK for this Vulkan host and use an SDL3 library built for your target architecture.

## Open a window

`desktop.run` opens a window, calls `view` for each UI update and returns when the window or the view requests close.

```odin
result := desktop.run({
    title = "Project", width = 960, height = 640,
    decorations = .Client,
    root = {align = .Stretch, bg = ui.rgb(0x141b28)},
}, view, &model)
```

When nothing is pending, the loop waits for the next event. Call `ui.notify(root.ui)` in `view` to request another frame, or set `root.ui.close_requested` to exit. `run` creates its own app, so it cannot set `app.scale` or `app.resize`. Use `open` or `open_threaded` for those.

## Entry points

```odin
// Main thread. Synchronous: call frame for each update.
open   :: proc(app: ^App, options: Options) -> vk.Result
attach :: proc(app: ^App, window: ^sdl.Window, destination: present.Handles,
               root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
               decorations := Decorations.System, fullscreen_shortcut := false) -> vk.Result
frame  :: proc(app: ^App, view: View, model: rawptr = nil, manual_bar := false) -> vk.Result
wait   :: proc(app: ^App, timeout: f64 = -1) -> bool
run    :: proc(options: Options, view: View, model: rawptr = nil) -> vk.Result
close  :: proc(app: ^App) // both modes
```

`sdl` is `vendor:sdl3`. `Options` has `title`, `width`, `height`, `hidden`, `root`, `decorations`, `fullscreen` and `fullscreen_shortcut`. `wait` dispatches events on the main thread. A timeout of zero polls, a positive value waits up to that many seconds, and a negative value waits for an event. It returns false after a native window error.

## Client-side decorations

Set `decorations = .Client` to draw a title bar and window controls inside Bifröst. SDL handles native drag and resize requests, including Wayland compositor gestures. The same Vulkan renderer draws the bar and your view in a single pass. `.System`, the default, keeps the system frame.

![Bifröst counter with a client-drawn title bar and window controls](../docs/decorations.png)

```sh
mkdir -p build
odin run examples/decorations -collection:shared=vendor -o:speed -out:build/decorations
```

To select Wayland explicitly, run `SDL_VIDEO_DRIVER=wayland ./build/decorations`.

With `.Client`, the title bar takes the top 36 logical units. SDL sets a minimum window size of 176 × 72 logical units, scaled by `app.scale`. By default, the `root` element passed to `view` is the content container below the bar, styled with `options.root`. This applies to `run`, and to `frame` and `pump` when `manual_bar` is false. `root.ui.viewport` and pointer coordinates cover the entire window, including the bar. If SDL cannot install the hit test, the window falls back to the system border.

Double-click the empty part of the title bar to maximize or restore the window. Dragging and edge resizing stay with the window manager. The controls and the content below the bar keep their own clicks.

On Linux, SDL consumes the press when it starts a native drag. Bifröst uses SDL hit-test events on X11. On Wayland it observes the pointer on SDL's display and waits for the compositor to finish the move before toggling. This requires `libwayland-client.so.0` with `wl_proxy_marshal_array_flags` and a pointer on the first supported seat (version 5 or newer). If those are unavailable, the maximize button still works.

## Fullscreen

Set `fullscreen = true` in `Options` to start at the display's current resolution. SDL hides the system frame. With client decorations, the title bar takes zero space and the view receives pointer input all the way to the edges.

Set `fullscreen_shortcut = true` to let F11 enter and leave fullscreen, as in the [decorations example](../examples/decorations/main.odin). Both options default to false. Modified shortcuts such as Ctrl+F11 still reach your view.

Call `desktop.toggle_fullscreen(&app)` from a menu action, or call `desktop.set_fullscreen(&app, enabled)` on the main thread. A true return means SDL accepted the request. The window manager may apply it later. All three fullscreen helpers return false for a nil or uncreated window.

To update a menu checkmark when the window changes, read `desktop.is_fullscreen(&app)` in your `resize` callback. Set `app.resize` before `open`. SDL calls `resize` on size, pixel-size, maximize, restore and fullscreen events.

## Scale and overlays

Set `app.scale` before `open` or `attach`, or before pumping. It scales the title bar, content and input together. Zero or negative selects 1. SDL's minimum window size follows the scale. The framebuffer keeps its native pixel extent. For views that size from the full viewport, subtract `desktop.bar_height(&app)` from the available height.

If a view uses window-relative overlay anchors, pass `manual_bar = true` to `frame` or `pump`. Start the overlay stack on the full root, call `desktop.title_bar(page, &app)` once in its base layer, and subtract the returned height from page content. This keeps menus and pointer positions in the same coordinates. With `.Client` and `manual_bar = true`, `options.root` is not applied to the outer root, so style the page inside `view`.

## Debug HUD

Set `BIFROST_HUD=1` to draw the overlay in any window. Bifröst reads `bifrost.conf` (HOCON) from the working directory and uses the defaults below when the file is missing or invalid.

```hocon
hud {
  stats = true       # FPS, 1% and 0.1% lows, latest frame time
  graph = false      # 120 frame time bars under stats (requires stats)
  tree = false       # build time, node, component and quad counts
  process = false    # CPU, GPU, RSS, commit and GPU memory
  rebuilds = false   # recent widget rebuilds, colored boxes and reason tags
  bounds = false     # 1 px outline around every element
  inspect = false    # outline, box metrics and colors under the pointer
  budget_ms = 16.7   # frame time bars above this are red
  x = 8              # overlay left position in logical pixels
  y = 8              # overlay top position in logical pixels
}
```

The overlay updates only when a frame is drawn, and gaps over 250 ms count as idle. With client-side decorations, raise `y` to keep it off the title bar. CPU is percent of one core, so it can exceed 100%. GPU busy and memory come from Linux DRM `fdinfo` for Intel and AMD drivers. Commit is private writable memory: data and stack on Linux, `PrivateUsage` on Windows and `ri_phys_footprint` on macOS. Rebuild boxes are yellow for `Update`, blue for `Identity`, green for `Input`, purple for `Style_Viewport` and red for `Non_Cacheable`.

## Borrow a window

Use `attach` when your code owns the SDL window. Create the window with `.VULKAN`, and add `.BORDERLESS` when you pass `decorations = .Client`, because `attach` leaves the window's border as it is. Pass an empty `present.Handles{}` to let the window own a Vulkan host and surface. Pass handles from your own Vulkan setup to share a device.

`attach_driver` and `attach_driver_threaded` borrow a host's event loop through a `Driver`. `attach_driver_threaded` requires `size`, `wait` and `wake`. `drain` and `pending` are optional.

`attach` rejects a window that already belongs to another app. Leave presentation to the app until `close`. Release borrowed resources after `close` and before you destroy the window. If attach fails, it undoes its own changes. The caller still owns the window and any Vulkan resources it supplied.

## Threaded rendering

Use `open_threaded`, `attach_threaded`, `attach_driver_threaded` or `run_threaded` to move presentation to a render thread. The main thread keeps events, layout and the model. `pump` requires a threaded app, and `frame` calls `publish` on one.

If presentation stalls input, try `run_threaded`. The main thread still builds and paints the view. The render thread picks up the latest draw list, records commands and waits for presentation.

```odin
open_threaded   :: proc(app: ^App, options: Options, hooks := Render_Hooks{}) -> vk.Result
attach_threaded :: proc(app: ^App, window: ^sdl.Window, destination: present.Handles,
                        root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
                        hooks := Render_Hooks{}, decorations := Decorations.System,
                        fullscreen_shortcut := false) -> vk.Result
attach_driver_threaded :: proc(app: ^App, driver: Driver, destination: present.Handles,
                               root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
                               hooks := Render_Hooks{}) -> vk.Result
publish      :: proc(app: ^App, view: View, model: rawptr = nil, manual_bar := false) -> vk.Result
pump         :: proc(app: ^App, view: View, model: rawptr = nil, timeout: f64 = -1, manual_bar := false) -> vk.Result
run_threaded :: proc(options: Options, view: View, model: rawptr = nil, hooks := Render_Hooks{}) -> vk.Result
close        :: proc(app: ^App) // both modes

Render_Hooks :: struct {
	user:  rawptr,
	poll:  proc(render: ^Render, user: rawptr) -> time.Duration,
	close: proc(render: ^Render, user: rawptr),
}

// Any thread. Pass a live app.render and stop callers before close.
render_notify :: proc(r: ^Render) // ask main to repaint and publish
render_wake   :: proc(r: ^Render) // run hooks.poll soon
// Render thread only, from inside a hook.
render_handles   :: proc(r: ^Render) -> gpu.Handles
render_set_image :: proc(r: ^Render, index: u32, image: vk.DescriptorImageInfo) -> vk.Result
render_redraw    :: proc(r: ^Render) // present the current packet again
```

Read `desktop.frame_status(&app)` on the UI thread to compare frame generations. `built` advances after a successful build. `published` advances when the mailbox takes the packet or the synchronous renderer finishes recording. `submitted` advances when presentation returns success or suboptimal. A newer packet can replace an unread one. Use a fence to decide when GPU resources can be reused.

`publish` flushes driver input, builds the view and hands off a draw list without waiting for the GPU. On a minimized window it publishes a zero-size packet and returns `.NOT_READY` without rebuilding.

`pump` waits for events from SDL3, GLFW or a custom `Driver.wait`, and publishes when input or a repaint request arrives. If only the UI dirty flag is set, it waits for the render thread to take the pending frame. A negative timeout waits for an event, zero polls, and a positive timeout bounds the wait in seconds. `pump` converts `.NOT_READY` from `publish` to `.SUCCESS`.

## Requesting a frame

For a mounted widget, copy `counter.target` on the UI thread and pass the copy to the worker. The worker calls `bifrost.set_state(target, amount, add)`. The callback receives the current model pointer and the amount on the UI thread. A worker should never read the live counter to find its target.

The first queued change wakes the desktop loop. Up to 64 changes can wait per UI. A result of `.Queued` means the queue accepted the change. On the UI thread outside a frame, `set_state` runs immediately and returns `.Applied` or `.Stale`. If the widget disappears or the tree is invalidated before delivery, Bifröst drops the change. Handle `.Full` or `.Failed` at the producer. For example, a progress reporter can keep its latest value for the next attempt.

The UI drains a batch before rebuilding the view. Hiding a child in one callback leaves it mounted for the remaining callbacks in that batch. If you need to free its model immediately, call `bifrost.invalidate` first. That also drops the remaining changes for the old tree.

Values are copied shallowly. Keep any referenced memory alive through delivery or shutdown. Stop and join all senders before destroying the UI. The [updates example](../examples/updates) uses `open` and `close` so the application controls that order.

If you drive a custom event loop, install `ui.updates.wake` before starting workers. This callback runs on the sending thread. Have it wake the loop, then call `bifrost.flush_updates` on the UI thread before checking the dirty flag. `begin` also drains queued changes.

With `open_threaded` or `attach_threaded`, pass `app.render` to workers that need to signal the window. Keep `app.ui` on the main thread.

| What changed | What to call |
| --- | --- |
| A model changed on the UI thread | Call `bifrost.notify(&app.ui)` and let the next `pump` check the model hashes. Use `bifrost.set_state(&app.ui, model.id)` to force a particular builder to run. |
| A worker has data for the UI | Transfer the result through a thread-safe queue and call `render_notify(render)`. Read it on the main thread before building the affected widgets. |
| A worker has data for the render thread | Call `render_wake` to schedule `hooks.poll`. |
| Only an image's contents changed | From a render hook, call `render_redraw` to present the last draw list again without calling the view. Synchronize writes to the image before sampling it. |

If you use your own queue, wake the loop after enqueueing a result. Call `desktop.wake()` with SDL3, or post an empty event with GLFW. Drain the queue on the UI thread and call `frame` after applying the changes.

## Render hooks

Collect ready work in `hooks.poll`. Returning zero lets the render thread sleep until something wakes it or a 16 ms retry is pending. A positive duration limits that sleep. Drawing can still delay the next poll, so avoid blocking inside the hook.

The hook can run while the window is minimized and even during shutdown. Once the render thread starts, it calls `poll` at least once before `hooks.close`. If startup fails before the thread starts, neither callback runs.

## Ownership

Keep the window, the model and `app.ui` on the main thread. Keep `app` at a stable address. The renderer owns the swapchain and uses the borrowed image descriptors on its thread. Replace an image from a hook with `render_set_image`. The synchronous `set_image` call fails with `.ERROR_INITIALIZATION_FAILED` on a threaded app.

If `open_threaded`, `attach_threaded` or `attach_driver_threaded` fails after opening or attaching, it calls `close` automatically. The app releases its own host and window. The caller retains borrowed handles.

The render thread inherits the caller's context. Use a thread-safe logger and allocators that outlive `close`. If you share a Vulkan queue, supply both `lock` and `unlock`. Release the lock before calling `close` or a synchronous `frame`, since each can take it again.

Three slots let the main thread write a draw list while the renderer reads another. A newer frame can replace the third, pending list. Don't rely on every intermediate frame reaching the display.

If [finish_checked](../docs/views.md) fails, `frame` returns `.ERROR_OUT_OF_HOST_MEMORY` and skips submission. Threaded `publish` returns the same error if the draw list exceeds `MAX_QUADS` or a slot or atlas snapshot cannot grow. These failures invalidate input for the failed tree and leave any pending packet available to the render thread. Input normally uses the latest finished tree, which can be newer than the image on screen.

## Resize and shutdown

A zero framebuffer size suspends presentation. When the window returns, the renderer recreates the swapchain if the size changed. During a modal move or resize, layout resumes when the window system returns control to the event loop.

The render thread retries the latest frame after 16 ms on `.TIMEOUT` or `.NOT_READY`. It rebuilds an out-of-date swapchain and asks the main thread for a fresh frame. A repeated `.SUBOPTIMAL_KHR` is harmless if the rebuilt swapchain already matches the size the surface allows. For other failures, `publish` and `pump` keep returning the error. Call `close`.

During shutdown the main thread pumps events while the renderer finishes submitted GPU work. Unread mailbox packets may be discarded. The renderer calls `hooks.close` after retiring the swapchain and waiting for the queue to go idle, and before destroying the renderer. Stop workers that call `render_wake` or `render_notify` before starting `close`. A blocked hook or GPU fence can keep `close` waiting indefinitely.

## Display scale and keyboard shortcuts

Threaded layout uses the framebuffer ratio. On high-density Windows and X11 displays, supply scaled logical dimensions if controls appear too small. Ctrl and Super shortcuts follow the active keyboard layout. Other keys use physical positions.

## GLFW host

Import `desktop/glfw` (`package desktop_glfw`) instead of `desktop` when your app keeps GLFW. It exports `open`, `open_threaded`, `attach`, `attach_threaded`, `close`, `frame`, `publish`, `pump`, `handles`, `set_image`, `frame_status`, `run` and `run_threaded` for GLFW windows. The [GLFW host README](glfw/README.md) covers its window rules.
