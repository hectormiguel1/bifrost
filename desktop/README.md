# desktop

Two ways to run a window. The synchronous one (`open`, `attach`, `frame`, `run`, `close`) does
everything on the calling thread and paints straight into the mapped vertex stream. The threaded
one is opt-in and moves all Vulkan work to a render thread.

## Threaded API

```odin
open_threaded   :: proc(app: ^App, options: Options, hooks := Render_Hooks{}) -> vk.Result
attach_threaded :: proc(app: ^App, window: glfw.WindowHandle, destination: present.Handles,
                        root := bifrost.Style{}, images: []vk.DescriptorImageInfo = nil,
                        hooks := Render_Hooks{}) -> vk.Result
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

// Any thread. `app.render` is the ^Render, stable until close.
render_notify :: proc(r: ^Render) // ask main to repaint and publish
render_wake   :: proc(r: ^Render) // run hooks.poll soon
// Render thread only, from inside a hook.
render_handles   :: proc(r: ^Render) -> gpu.Handles
render_set_image :: proc(r: ^Render, index: u32, image: vk.DescriptorImageInfo) -> vk.Result
render_redraw    :: proc(r: ^Render) // present the current packet again
```

`publish` dispatches queued events, lays out, paints and publishes one frame. It never waits for
the render thread or the GPU. `pump` handles GLFW events, then publishes when input is queued or
render asked for a repaint. A dirty UI alone waits while the pending frame is unread. Render takes
it and posts an event, so main resumes without polling. `timeout < 0` sleeps until an event, `0`
only polls, `> 0` sleeps at most that many seconds. `frame` on a threaded app is `publish`.

`hooks.poll` runs on the render thread each time it wakes. Submit and drain your own I/O there.
Return `0` to sleep until woken, or a duration that bounds only that sleep. A draw between polls can
delay the next poll. [Frame pacing](../docs/embedding.md#frame-pacing) can add a wait of up to 16 ms
before image acquisition. Acquisition waits up to 100 ms. The GPU fence wait has no timeout.

`hooks.poll` runs while the window is idle or minimized, and at least once before `hooks.close`, even if
close has already started (no frame is drawn after stop). `hooks.close` runs on the render thread
after the queue is idle and the swapchain is retired, before the renderer is destroyed. The queue
is waited on even when no frame was ever submitted, so hooks may use it. If the render thread
never starts, neither hook runs. Stop every thread that calls `render_wake` or `render_notify`
before `hooks.close` returns.

## Ownership

| Owner  | State |
| ------ | ----- |
| Main   | GLFW (all calls except `glfw.PostEmptyEvent`), events, `app.ui`, model, `view`, layout, paint, the write slot |
| Render | presenter, renderer, descriptors, the borrowed `images` slice, recording, submit, waits, teardown, the read slot |
| Shared | one atomic mailbox word, wake/stop/done/repaint/failure atomics |
| Immutable | host handles, baked font pixels |

Neither side reads the other's mutable state. Main must not call `set_image` on a threaded app
(it fails). Use `render_set_image` from a hook. The render thread copies the caller's `context`
when the thread starts (at open or attach), so `context.logger`, `context.allocator` and a custom
`context.temp_allocator` are used from both threads. They must be thread-safe and outlive `close`.
A borrowed queue shared with other users needs `lock` and `unlock`. Never hold the queue lock when
calling `close` or any sync `frame`. A frame takes that lock around its submit and present, and render
waits for the queue to go idle under it, so holding it deadlocks.

Main runs `host.open` or the caller supplies a host, then starts the thread.
The render thread creates the swapchain and renderer on the first frame.

Frames pass through three slots. Main writes one, render reads one, and an atomic exchange swaps
the third. A newer frame replaces an unread one. Slots keep their storage and grow only when a
frame is larger than any before. A frame above `MAX_QUADS` is not published and `publish`
returns `.ERROR_OUT_OF_HOST_MEMORY`.

## Errors, retry, resize, close

- `TIMEOUT` and `NOT_READY` mean the render thread retries the newest frame after 16 ms. Wakes and new
  publishes do not shorten that retry deadline.
- `SUBOPTIMAL_KHR` means the first report at an extent rebuilds the swapchain and draws again after
  16 ms. A repeat at the same extent is accepted as presented only if the built swapchain still
  matches what the surface would give now (`currentExtent`, or the requested size clamped to the
  surface limits when `currentExtent` is unbounded). Otherwise it rebuilds again. So a surface
  that truly clamps rebuilds once, then is accepted. A stale swapchain is rebuilt. Sync mode
  follows the same rule.
- `ERROR_OUT_OF_DATE_KHR` means the swapchain is rebuilt, retried after 16 ms, and main is asked to
  repaint with fresh sizes.
- Any other result is fatal. Drawing stops and the next `publish` or `pump` returns it. Call `close`.
- On resize, each frame carries logical and framebuffer sizes. Render rebuilds when the framebuffer
  size changes. A zero size suspends presentation until a nonzero frame arrives.
- On close, main disconnects callbacks, sets stop, and keeps pumping events until the render thread
  has retired GPU work and run `hooks.close`. It then joins the thread and only then closes the
  host. A hook that never returns, or a GPU wait the driver never completes, hangs `close`.

## Tests

With Xvfb and a Vulkan driver installed, run the desktop tests from the repository root.

```sh
mkdir -p build
xvfb-run -a -s "-screen 0 1280x800x24 -noreset" odin test desktop -vet -strict-style -define:BIFROST_WSI=true -define:BIFROST_X11=true \
	-define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
	-sanitize:address -out:build/desktop
```

Pixel readback tests exist only with `-define:BIFROST_X11=true` and need an X11 session. Without
it they are not compiled, so a Wayland run does not report them as passing.

One test thread because GLFW window tests must not run in parallel. `-noreset` keeps Xvfb alive
after the last client disconnects, so the screen and window state survive between test
processes. Without it Xvfb resets on that disconnect.

## Limits

The presenter uses FIFO with one frame in flight. Threaded mode copies each CPU packet into the mapped stream once. The synchronous path paints directly. There is no image upload queue.

Threaded `publish` uses the framebuffer ratio. The main thread does not receive the final swapchain extent. Supply application-scale sizes if the UI appears small on high-density Windows or X11 displays. During modal moves and resizes, a refresh marks the window dirty and layout resumes after the event wait.

Ctrl and Super shortcuts use the active keyboard layout's key labels. Other keys use physical positions. Windows and macOS object builds passed. Native execution remains unverified.
