# desktop

The default desktop loop uses GLFW. `run` handles events, builds the view and submits Vulkan commands on the calling thread. Use `open` or `attach` with `frame` and `close` to drive that loop yourself.

With `run_threaded`, the main thread still handles events, checks widget hashes, runs builders and paints the draw list. A render thread records commands and waits for presentation. For client-side decorations, see the separate [SDL3 loop](sdl/README.md).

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

## Requesting a frame

Cast the `rawptr` passed to `View` once in your view callback. Builders and hashes passed to [`mount`](../docs/views.md#mount-a-widget-model) use typed model pointers.

| What changed | What to call |
| --- | --- |
| A model changed on the UI thread | Call `bifrost.notify(&app.ui)` and let the next `pump` check the model hashes. Use `bifrost.set_state(&app.ui, model.id)` to force a particular builder to run. |
| A worker has data for the UI | Transfer the result through a thread-safe queue and call `render_notify`. Read it on the main thread before building the affected widgets. |
| A worker has data for the render thread | Call `render_wake` to schedule `hooks.poll`. |
| Only an image's contents changed | From a render hook, call `render_redraw` to present the last draw list again without calling the view. Synchronize writes to the image before sampling it. |

`publish` dispatches queued events, builds the view and hands off a draw list without waiting for the GPU. On a threaded app, `frame` calls `publish`.

`pump` processes GLFW events and publishes when input or a repaint request arrives. If only the UI dirty flag is set, it waits for the render thread to take the pending frame. A negative timeout waits for an event, zero polls, and a positive timeout bounds the wait in seconds.

## Render hooks

`hooks.poll` runs on the render thread each time it wakes. Collect ready work there. Blocking the hook also delays presentation.
Return `0` to sleep until woken, or a duration that bounds only that sleep. A draw between polls can
delay the next poll. [Frame pacing](../docs/embedding.md#frame-pacing) can add a wait of up to 16 ms
before image acquisition. Acquisition waits up to 100 ms. The GPU fence wait has no timeout.

`hooks.poll` runs while the window is idle or minimized, and at least once before `hooks.close`, even if
close has already started (no frame is drawn after stop). `hooks.close` runs on the render thread
after the queue is idle and the swapchain is retired, before the renderer is destroyed. The render thread waits for the queue to become idle even if it never submitted a frame. If the render thread
never starts, neither hook runs. Stop every thread that calls `render_wake` or `render_notify`
before `hooks.close` returns.

## Ownership

| Owner  | State |
| ------ | ----- |
| Main   | GLFW (all calls except `glfw.PostEmptyEvent`), events, `app.ui`, model, `view`, layout, paint, the write slot |
| Render | presenter, renderer, descriptors, the borrowed `images` slice, recording, submit, waits, teardown, the read slot |
| Shared | one atomic mailbox word, wake/stop/done/repaint/failure atomics |
| Immutable | host handles, baked font pixels |

Use `render_set_image` from a render hook to replace an image. The synchronous `set_image` call fails on a threaded app.

The render thread copies the caller's `context` at open or attach. The logger, allocator and any custom temporary allocator must support both threads and outlive `close`. For a shared Vulkan queue, provide `lock` and `unlock` callbacks. Release that lock before calling `close` or a synchronous `frame`. Those calls can need the same lock to submit, present or drain the queue.

The main thread opens or borrows the host. The render thread creates the swapchain and renderer on the first frame. Three reusable slots hold draw lists. The main thread writes one while the render thread reads another. A newer frame can replace the pending list before the renderer picks it up. If a list exceeds `MAX_QUADS`, `publish` returns `.ERROR_OUT_OF_HOST_MEMORY` without publishing it.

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
