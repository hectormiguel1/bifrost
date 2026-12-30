# Running a desktop window

`desktop.run` handles GLFW events, builds the view and submits Vulkan commands on the main thread. On macOS this host uses MoltenVK. The [experimental Metal example](../docs/renderers.md#experimental-metal-on-macos) has its own window loop. To drive the loop yourself, use `open` or `attach`, then `frame` and `close`. For a client-drawn title bar, see the [SDL3 host](sdl/README.md).

If presentation stalls input, try `run_threaded`. The main thread still builds and paints the view. The render thread picks up the latest draw list, records commands and waits for presentation.

Read `desktop.frame_status(&app)` on the UI thread to compare frame generations. `built` advances after a successful build. `published` advances when the mailbox takes the packet or the synchronous renderer finishes recording. `submitted` advances when presentation returns success or suboptimal. A newer packet can replace an unread one. Use a fence to decide when GPU resources can be reused.

## Threaded API

```odin
open_threaded   :: proc(app: ^App, options: Options, hooks := Render_Hooks{}) -> vk.Result
attach_threaded :: proc(app: ^App, window: glfw.WindowHandle, destination: present.Handles,
                        root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
                        hooks := Render_Hooks{}) -> vk.Result
attach_driver_threaded :: proc(app: ^App, driver: Driver, destination: present.Handles,
                               root := bifrost.Style{}, hooks := Render_Hooks{}) -> vk.Result
publish      :: proc(app: ^App, view: View, model: rawptr = nil) -> vk.Result
pump         :: proc(app: ^App, view: View, model: rawptr = nil, timeout: f64 = -1) -> vk.Result
run_threaded :: proc(options: Options, view: View, model: rawptr = nil,
                     hooks := Render_Hooks{}) -> vk.Result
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

## Requesting a frame

For a mounted widget, copy `counter.target` on the UI thread and pass the copy to the worker. The worker calls `bifrost.set_state(target, amount, add)`. The callback receives the current model pointer and the amount on the UI thread. A worker should never read the live counter to find its target.

The first queued change wakes the GLFW or SDL3 loop. Up to 64 changes can wait per UI. A result of `.Queued` means the queue accepted the change. On the UI thread outside a frame, `set_state` runs immediately and returns `.Applied` or `.Stale`. If the widget disappears or the tree is invalidated before delivery, Bifröst drops the change. Handle `.Full` or `.Failed` at the producer. For example, a progress reporter can keep its latest value for the next attempt.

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

If you use your own queue with a single-threaded GLFW window, post an empty event after enqueueing a result. Drain the queue on the UI thread and call `frame` after applying the changes.

`publish` dispatches queued events, builds the view and hands off a draw list without waiting for the GPU. On a minimized window it publishes a zero-size packet and returns `.NOT_READY` without rebuilding. On a threaded app, `frame` calls `publish`.

`pump` processes events (GLFW or a custom `Driver.wait`) and publishes when input or a repaint request arrives. If only the UI dirty flag is set, it waits for the render thread to take the pending frame. A negative timeout waits for an event, zero polls, and a positive timeout bounds the wait in seconds. `pump` converts `.NOT_READY` from `publish` to `.SUCCESS`.

## Render hooks

Collect ready work in `hooks.poll`. Returning zero lets the render thread sleep until something wakes it or a 16 ms retry is pending. A positive duration limits that sleep. Drawing can still delay the next poll, so avoid blocking inside the hook.

The hook can run while the window is minimized and even during shutdown. Once the render thread starts, it calls `poll` at least once before `hooks.close`. If startup fails before the thread starts, neither callback runs.

## Ownership

Keep GLFW, the model and `app.ui` on the main thread. Keep `app` at a stable address. The renderer owns the swapchain and uses the borrowed image descriptors on its thread. Replace an image from a hook with `render_set_image`. The synchronous `set_image` call fails with `.ERROR_INITIALIZATION_FAILED` on a threaded app.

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
