# Writing views

[Counter](../examples/counter/main.odin) · [Color studio](../examples/studio/main.odin) · [Desktop API](../desktop/README.md) · [Vulkan embedding](embedding.md) · [WebGPU and Metal](renderers.md)

A view builds the screen from your model. A button you build now can receive a click long after the view returns. That difference matters when you decide where to store the button's data.

## Choose a lifetime

| Value | Keep it valid until |
| --- | --- |
| `ui.Element` | End of this frame. Build fresh elements in every view. |
| Label text | `ui.finish` has measured and painted it. |
| `ui.frame_new`, `frame_slice`, `frame_string` and `frame_allocator` storage | The next `begin` or `destroy`. Callbacks can read this storage between frames. |
| A `field` editor or `Style.user` | The next `begin` or `destroy`, unless you invalidate the tree and the current callback has returned. |
| A `Style.scroll` target, such as a list's `ui.Scroll` | Your model, for as long as the element is built. It must outlive each frame that uses it. |
| Model and pointers stored in the desktop root style | `desktop.close` returns. |
| Quads from `finish` or `finish_checked` | The next `begin`, destruction or reuse of the supplied output buffer, whichever comes first. |

Use `ui.notify` when another frame is enough. Use `ui.invalidate` when the old tree can no longer handle input safely. For example, a delete button can mark the row for removal, invalidate the tree, and let the next view release the row. Invalidation suppresses later actions in the same input batch. It keeps focus but clears hover and capture. Clear any application-owned drag or held key at the same time, since its release event may never reach you.

Call `quads, ok := ui.finish_checked(&app.ui, output)` to detect a failed frame. The output buffer is optional and `ok` is true for an empty frame. If the draw order, input targets or quad storage cannot grow, the call returns `nil, false` and invalidates the tree. Bifröst ignores dispatch during build and paint. Rebuild before handling new actions. Callback side effects remain, and other allocations can still fail outside this check. Your buffer can hold a prefix of the draw list after a failure, so consume only the returned quads. `ui.finish` returns nil on failure.

Call `ui.phase(&app.ui)` to inspect the current `ui.Phase` (`.Idle`, `.Dispatch`, `.Build`, `.Paint`, or `.Destroy`), `ui.frame_generation(&app.ui)` for the generation incremented by `begin`, and `ui.is_ui_thread(&app.ui)` to check whether the caller owns an initialized UI. `begin`, `finish_checked`, `dispatch`, and `destroy` require the UI owner thread. `begin` enters `.Build` before draining queued updates, `finish_checked` runs layout, paint, and dropped-state cleanup in `.Paint` and restores `.Idle` on every return including failure, and `destroy` ignores nil or uninitialized UIs. The owner can abandon an unfinished frame at teardown. Never destroy the UI from a callback. Updates applied during the initial drain may update other mounted models synchronously. Calls from tree construction or paint queue for a later drain. `dispatch` ignores calls during `.Build`, `.Paint`, `.Destroy`, and nested `.Dispatch`.

## Mount a widget model

Use `ui.Widget(T)` when a model should own its identity. Give the embedded field the name `widget`. The [counter](../examples/counter/main.odin) uses `ui.stateful` and explicit updates. The snippet below keys on a hash instead. If other code writes to the model, the hash lets Bifröst notice the change.

```odin
Counter :: struct {
    using widget: ui.Widget(Counter),
    count: int,
}

counter_hash :: proc(self: ^Counter) -> u64 {
    return ui.hash_bits(&self.count)
}

counter_body :: proc(parent: ui.Element, self: ^Counter) {
    ui.label(parent, fmt.tprintf("Count   %d", self.count))
}
```

Create the counter once, before starting the desktop loop.

```odin
counter := Counter{widget = ui.widget(counter_hash)}
```

Pass `&counter` to `desktop.run`. Inside the view, call `ui.mount(root, cast(^Counter)model, counter_body)`. The hash and builder both take a `^Counter`. Hash the count and leave the widget metadata out.

The embedded `widget` gives the counter its ID. With `using`, the button can use `counter.id` and a reset button can use `ui.sub(counter.id, "reset")`. With `#subtype`, access the ID through `counter.widget.id`. If you set only `counter.widget.hash` on a zero-initialized model, the first mount assigns the ID. Mounting without a hash panics.

Keep the counter at a stable address. Copying it also copies its ID, so initialize a fresh widget for each placement. If you assign IDs by hand, reserve the high-bit prefix `0xb1f1` for generated IDs.

## Update a mounted widget

Use `ui.stateful(Counter)` when the widget owns its changes. In a UI callback with a mounted `c: ^Counter`, call `c->set_state(change)` with a procedure that takes `^Counter`. To pass an additional value, call `ui.set_state(c, amount, add)` where `add` takes the counter pointer followed by the amount. See the [two-counter example](../examples/updates) for both local and worker updates.

On the UI thread between frames the change runs immediately. Five increments still add five, but the next frame builds that counter once. During a build or paint the change waits for the next batch. Writing directly to a stateful model bypasses the update, so a cached view can keep showing the old value.

On the UI thread, copy `c.target` while the widget is mounted. Give the worker that handle and keep the model pointer on the UI thread. The worker calls `ui.set_state(target, amount, add)`. The first queued change wakes the [desktop loop](../desktop/README.md#requesting-a-frame). Join all senders before destroying the UI.

An immediate update returns `.Applied` or `.Stale`. A deferred update returns `.Queued` on acceptance. If the target has gone away by the time the UI drains the queue, it drops the change without running the callback. The queue holds 64 pending changes. Handle `.Full` and `.Failed` at the call site. The queue copies values shallowly, so keep any referenced data alive until the change has run or been discarded.

### Transfer owned payloads

Use `ui.set_state_owned(target, payload, apply)` or `ui.set_state_owned(&model, payload, apply)` when the submitted value owns heap memory or another resource. The callback signature is `proc(self: ^T, value: C, disposition: ui.Update_Disposition)`.

Refusals return `.Full` or `.Failed`, never invoke `apply`, and leave ownership of `payload` with the caller. Refusal happens when `target.ui` is `nil`, the UI is uninitialized or destroyed, `apply` is `nil`, allocating the queue node fails, or the shared 64-item queue is full.

Accepted calls return `.Applied`, `.Stale`, or `.Queued`. Ownership transfers to Bifröst, and `apply` runs once on the UI thread with one `Update_Disposition`:

- `.Applied`: `self` is the live mounted `^T`. Move `value` into the model and free any replaced model data. Bifröst marks the component dirty.
- `.Stale`: `self` is `nil`. The target was unmounted, remounted, mismatched, or invalidated. Release `value`.
- `.Discard`: `self` is `nil`. `destroy` discarded the queued item before draining. Release `value` and do not submit new updates.

On the UI thread outside a frame, `set_state_owned` runs `apply` before returning `.Applied` or `.Stale`. On a worker thread or during a frame, an accepted call returns `.Queued` and runs `apply` during a later `flush_updates`, `begin`, or `destroy`. Because `apply` runs with the UI thread's `context`, carry the payload's allocator inside `value` or free with a known allocator. Join all senders before calling `destroy`.

## Layout and input

Use [`grid`](../flow/flow.odin) to wrap cells of known widths. For a long list with different row heights, give `variable_list` a cumulative offset array. Three rows of heights 20, 30 and 10 use `{0, 20, 50, 60}`. Update the offsets when heights change. The list locates visible rows by binary search and builds two extra rows on either side where possible.

[`focus_next` and `focus_direction`](../interaction/interaction.odin) limit navigation to a container ID. Use zero for the whole view. For drag and drop, keep a `Drag(T)` on the model. Start it during the captured primary press, finish it on release and take the payload once at the matching target.

[`visit_semantics`](../interaction/semantics.odin) walks the finished tree in paint order. Call it while the frame's label strings are still alive. A visitor can inspect geometry, focus and roles, or supply names for icon buttons through the `labels` map. Editor contents are omitted unless a label override is supplied. It returns false during a build or after invalidation. Applications still need a platform adapter for screen readers.

## Reuse a component

If your model already has an ID or you want to keep UI fields out of it, use `ui.component` directly. It shares the same cache as `ui.mount`.

For example, a job status panel only needs fresh text when the filename or progress changes. Replace `status(root, job)` with the component call below. Both `mount` and `component` build directly under the parent without adding a layout box or an input target.

```odin
Job :: struct {
    name: string,
    done, total: int,
}

status :: proc(parent: ui.Element, job: ^Job) {
    ui.label(parent, fmt.tprintf("%s   %d of %d", job.name, job.done, job.total))
}

status_key :: proc(job: ^Job) -> u64 {
    return ui.hash_values(job.name, job.done, job.total)
}

view :: proc(root: ui.Element, model: rawptr) {
    job := cast(^Job)model
    ui.component(root, 20, status, job, status_key)
}
```

The example uses the [counter's imports](../examples/counter/main.odin). When a job reports progress, [wake the desktop loop](../desktop/README.md#requesting-a-frame) and update the model on the UI thread. Bifröst checks the key the next time the view runs.

### Find out why a component rebuilt

Set `ui.on_component_rebuild` to a procedure taking `(user: rawptr, id: u64, reason: bf.Rebuild_Reason)` and set `ui.on_component_rebuild_user` to your counter or trace state. The callback runs synchronously during the build. Record the reason without mutating the tree. Replays produce no callback. Leave it nil to skip diagnosis.

| Reason | Check first |
| --- | --- |
| `.Update` | Explicit updates, dirty marks or invalidation |
| `.Identity` | First mount or a change to the key, builder, model address or type |
| `.Style_Viewport` | Viewport size, pixel ratio, foreground, font size or disabled state |
| `.Input` | Hover, press or focus queried by the builder |
| `.Non_Cacheable` | Dynamic output or unavailable cache storage |

The [collection example](../examples/collection/) counts rebuilds while adding, reversing and removing rows. Each row keeps its own stable allocation and widget identity. Removal retires the model until the next completed build. A worker holds a copied target so a late result cannot update a replacement row.

### Choose the key

- For a counter or a flat struct of scalars without padding, pass `ui.hash_bits` as the last argument. It reads the stored bits, including the sign of a floating-point zero.
- For a few scalar fields and strings, use `ui.hash_values`. It hashes string contents. For a variable number of fields, start with `h := ui.hash_init()`, call `ui.hash_add(&h, value)` for each field in order and return `ui.hash_finish(h)`.
- For a large collection, return a `u64` revision and increment it on every change that affects the view. This avoids scanning the collection and avoids hash collisions. Two panels can read the same model with different keys.

Equal keys promise equivalent builder output. Include changes to theme, filtering and any other external data the builder reads. A missing input or a hash collision can leave old content visible. Call `ui.set_state(&app.ui, 20)` to force this builder to run on the next frame even if its key matches. Repeated requests before that frame coalesce.

### Keep ownership clear

Give each `component` a unique nonzero ID. Interactive controls have a separate ID namespace. Bifröst copies the label text and borrows the model. Finish the current build before freeing its inputs. If a callback removes a component, follow the [invalidation rules](#choose-a-lifetime).

A cached parent still holds pointers to its child models. If you add, remove or move a child, change the parent key too. For example, growing a dynamic array can move every model in it.

A builder can be skipped, so keep side effects in event handlers. A builder that drains a command queue could leave commands waiting indefinitely.

### Pick a boundary

In a property inspector, cache the group of names and descriptions. Put the editable fields and scrolling list beside that group or in a separate child component. They need fresh references on every build. A builder also runs each time if it allocates frame memory, accesses kept state, calls `notify` or `released_from`, or passes a non-nil `Style.user` other than its model.

Bifröst tracks reads through `hovered`, `pressed`, `captured` and `focused`. If the ID a builder read changes, the builder runs again even when the model key stays the same. Direct reads from `ui.state` bypass this tracking. For a simple highlight, set `Style.hover` or `Style.pressed`. Paint applies these colors without calling the builder.

The root view still runs on every requested frame. Reuse saves work such as formatting and measuring text, at the cost of memory for the saved elements and text. Check the tradeoff with the [component benchmark](performance.md#component-builds).

## Animation state and timing

For playback controls, keep a [`Motion`](../animation/motion.odin) on the model. Start it with `motion_start` and sample it with `animate_motion` in the view. Pause, seek, reverse and resume against the same `ui.frame_time`. Paused and finished motions stop requesting frames. For a repeating animation, enable `motion_repeat` while the control is visible.

A custom paint callback can use the [canvas drawing helpers](../drawing/drawing.odin) for lines, curves, polygon fills, gradients and layered shadows. They emit ordinary quads. Long paths and large gradients can add many quads to the draw list. A paint callback must not call `ui.begin` or `ui.dispatch`. Bifröst ignores a reentrant `ui.dispatch`.

For each moving value, choose where to keep its progress.

- A model field such as `width: ui.Tween` needs no allocation. Pass `&panel.width` to [`ui.animate`](../README.md#animating-a-widget). The transition lives as long as the model. Reset the field to `{}` to start fresh.
- In a control that already has a stable ID, use `ui.animate(root.ui, ui.sub(id, "width"), target)`. Bifröst keeps the tween until you omit that call for a frame. Use a separate ID for each property. Like `ui.keep`, this makes the calling builder run on every visit, even at rest.

Call `animate` while building the view. A target change starts a new transition using the duration and curve you pass that frame. Choose `.Linear`, `.Ease_In_Cubic`, `.Ease_Out_Cubic` or `.Ease_In_Out_Cubic`. A duration of zero jumps straight to the target.

`ui.begin` samples a monotonic clock once per frame. To drive a transition from your own clock, call `value, active := ui.tween_at(&panel.width, target, now)` with a `time.Tick`. This only samples the tween. Schedule the next frame yourself while `active` is true.

Animating a width changes layout. For a moving marker inside a fixed box, use the sampled value in a [paint callback](../view/canvas.odin) to position the marker without resizing the box.

## Layout and lists

A container defaults to a column. Width and height include padding. Zero means automatic size. The root fills the viewport. `grow` distributes spare space and `shrink` opts a child into compression. Use `align` across the row or column and `justify` along it.

A long list only needs enough elements to cover its viewport. This example gives each row a stable ID and keeps the scroll position in the model. Replace the row label with a lookup into your data.

```odin
Rows :: struct {
    scroll: ui.Scroll,
    count:  int,
}

row :: proc(parent: ui.Element, index: int, user: rawptr) {
    id := ui.sub(10, "row", u64(index))
    ui.button(parent, id, fmt.tprintf("Row %d", index + 1))
}

rows_view :: proc(root: ui.Element, model: rawptr) {
    rows := cast(^Rows)model
    ui.list(root, 10, &rows.scroll, rows.count, 32, 320, row, model, {width = 280})
}
```

Import `"core:fmt"` and the same `ui` package as the counter. If rows can move, derive IDs from a stable record key. Bifröst builds two extra rows at each edge. A row outside that range loses hover, press and focus. Keep edits that must outlive scrolling in the model. Layout uses `f32`, so precision starts to matter around 16 million pixels of content.

## Widget state

Use `keep` to retain state for as long as a widget appears. Here the UI owns the editor. When the field disappears, Bifröst calls `drop_editor` to release the text, then frees the editor.

```odin
drop_editor :: proc(data: rawptr) {
    edit.destroy(cast(^edit.Edit)data)
}

search_box :: proc(parent: ui.Element, id: u64) {
    editor, _ := ui.keep(parent.ui, id, edit.Edit, drop_editor)
    ui.field(parent, id, editor, {width = 280, height = 36})
}
```

Import the `edit` package. Call `keep` on every build that still uses the pointer. `finish` drops any entry you skipped. Changing the type at the same ID also drops the old value. `kept` looks up a value without extending its lifetime. `keep_drop` invalidates the pointer immediately.

## Input

Give each interactive element a unique nonzero ID. `ui.sub` derives a child ID from a parent ID, a part name and an optional index. Read state with `hovered`, `pressed`, `focused` and `captured`.

Use Tab and Shift+Tab to move focus, then Enter or Space to activate a button. A shortcut recorder can set `Style.capture_tab` to offer Tab to its focused `on_event` first. Return true to record the chord or false to allow traversal. `ui.focus(&app.ui, id)` scrolls the target into view. ID zero clears focus.

Escape routes to the previously focused element. With no focus, Escape invalidates the tree. Set `app.ui.state.key_fallback` to a container's ID to send key events to it when focus is empty. Use a container that can handle those keys. Page Up and Page Down page the focused scroll container. With nothing focused, they keep paging the last container paged, or else the one under the pointer.

### Finishing a drag

By the time the primary `.Up` handler runs, capture has cleared. Commit the drag if `ui.released_from(&app.ui) == id`, even when the pointer is outside the control. If capture was lost, the call returns zero. It also returns zero outside primary release dispatch.

For middle and secondary drags, set `aux_buttons`. A child without that flag lets the nearest enabled ancestor under the pointer capture the press. Its `on_event` receives the events directly. They neither bubble nor trigger a click.

Clear held keys and drags on `.Blur`, invalidation, removal or disable. A programmatic focus change can end an interaction without a blur callback. Return true from `on_event` to consume an event. Several events can arrive together, so guard one-shot actions and leave rebuilding to the next frame.

## Text and images

A zero-valued `edit.Edit` supports single-line UTF-8 selection and clipboard operations. Call `edit.destroy` when done. The default font covers Latin-1. Other runes load one CJK font on demand, with up to 2,048 cached glyphs. Native builds search the usual system paths for that font. Browser builds use the embedded fonts unless you pass trusted bytes to `text.cjk_load_data` (see [renderers](renderers.md)). Missing glyphs, including those past the cache, fall back to a question mark. `mono` takes priority over `bold`. Both apply to the individual element. Load only trusted font files. Measuring text can update the atlas, so keep a font on one thread.

For a translucent panel over a model, bind a sampled image through [Vulkan](embedding.md#external-images), [WebGPU](renderers.md#embed-a-view) or [experimental Metal](renderers.md#experimental-metal-on-macos). Image indices start at one.

```odin
art := ui.image(root, 1, {grow = 1})
glass := ui.div(art, {backdrop_blur = 3, bg = ui.rgba(0x10182099), radius = 8})
ui.label(glass, "Model controls")
```

The blur samples the nearest image ancestor, up to a radius of eight logical pixels. It adds a quad and covers intervening content. It does not follow the image's rounded corners. For custom drawing, see the [studio canvas](../examples/studio/main.odin).
