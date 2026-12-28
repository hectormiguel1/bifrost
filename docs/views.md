# Writing views

[Counter](../examples/counter/main.odin) · [Color studio](../examples/studio/main.odin) · [Desktop API](../desktop/README.md) · [Embedding](embedding.md)

The application owns the model. Each call to your view describes the current screen. Input arrives against the last finished screen, so a button can handle a click before the next call to the view.

## Choose a lifetime

| Value | Keep it valid until |
| --- | --- |
| `ui.Element` | End of this frame. Build fresh elements in every view. |
| Label text | `ui.finish` has measured and painted it. |
| `ui.frame_new`, `frame_slice`, `frame_string` and `frame_allocator` storage | The next `begin` or `destroy`. Callbacks can read this storage between frames. |
| A scroll offset, editor or `Style.user` | The next `begin` or `destroy`, unless you invalidate the tree and the current callback has returned. |
| Model and pointers stored in the desktop root style | `desktop.close` returns. |
| Quads from `finish` | The next `begin`, destruction or reuse of the supplied output buffer, whichever comes first. |

Use `ui.notify` when another frame is enough. Use `ui.invalidate` when the old tree can no longer handle input safely. For example, a delete button can mark the row for removal, invalidate the tree, and let the next view release the row. Invalidation suppresses later actions in the same input batch. It keeps focus but clears hover and capture. Clear any application-owned drag or held key at the same time, since its release event may never reach you.

## Mount a widget model

Use `ui.Widget(T)` when a model should own its identity. Give the embedded field the name `widget`. The [counter](../examples/counter/main.odin) creates its model once before the event loop starts. Here is the part that displays the count.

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

1. Initialize once with `counter := Counter{widget = ui.widget(counter_hash)}`. This gives the instance a nonzero ID. Alternatively, set `counter.widget.hash = counter_hash` on a zero-initialized model. The first mount then assigns the ID.
2. Pass `&counter` to `desktop.run`. In the view callback, call `ui.mount(root, cast(^Counter)model, counter_body)`. Both the builder and the hash take `^Counter` directly. Hash the values that affect the output. Leave the widget metadata out of the hash.
3. Change `counter.count` on the UI thread. If the host is idle, request a frame with `ui.notify(&app.ui)`. To force a rebuild even with an unchanged hash, call `ui.set_state(&app.ui, counter.id)`.

`using` makes `counter.id` available directly. With `#subtype widget: ui.Widget(Counter)`, use `counter.widget.id`. You can use that ID for one control and derive more with `ui.sub(counter.id, "reset")`. Generated IDs use the high 16 bits `0xb1f1`. Leave this range free when assigning IDs by hand.

Keep the model at a stable address while mounted. Copying an initialized widget copies its ID. Give each placement a fresh widget, even when two views share the same underlying data. The compiler checks the hash signature. Mounting with a nil hash panics. See [ownership](#keep-ownership-clear) for nested models and removal.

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

Use the imports from the [counter](../examples/counter/main.odin). Update the model on the UI thread, then call `ui.notify(&app.ui)` if the host needs a frame. For work completed in the background, deliver the result to the UI thread first. Bifröst reads the key when the view runs. It never polls idle models.

### Choose the key

- For a counter or a flat struct of scalars without padding, pass `ui.hash_bits` as the last argument. It reads the stored bits, including the sign of a floating-point zero.
- For a few scalar fields and strings, use `ui.hash_values`. It hashes string contents. For a variable number of fields, start with `h := ui.hash_init()`, call `ui.hash_add(&h, value)` for each field in order and return `ui.hash_finish(h)`.
- For a large collection, return a `u64` revision and increment it on every change that affects the view. This avoids scanning the collection and avoids hash collisions. Two panels can read the same model with different keys.

Equal keys promise equivalent builder output. Include changes to theme, filtering and any other external data the builder reads. A missing input or a hash collision can leave old content visible. Call `ui.set_state(&app.ui, 20)` to force this builder to run on the next frame even if its key matches. Repeated requests before that frame coalesce.

### Keep ownership clear

When calling `component` directly, supply a stable, nonzero ID unique among components in this UI. With `mount`, the widget supplies this ID. Interactive element IDs have a separate namespace. Keep the model at a stable address while mounted. Bifröst copies label bytes and borrows the model. Replacing a model, removing a component or freeing callback data during input requires the same `invalidate` precautions as other views. Finish an active build before freeing its inputs.

A parent can mount other components. Bifröst checks each child key even when the parent builder is skipped. When adding, removing or relocating child models, change the parent key as well. Otherwise a cached parent can revisit the old child pointer. Keep the builder free of side effects such as consuming commands. Attach handlers to the model and let them run during dispatch.

### Pick a boundary

In a property inspector, cache the group of names and descriptions. Put the editable fields and scrolling list beside that group or in a separate child component. They need fresh references on every build. A builder also runs each time if it allocates frame memory, accesses kept state, calls `notify` or `released_from`, or passes a non-nil `Style.user` other than its model.

Bifröst tracks reads through `hovered`, `pressed`, `captured` and `focused`. If the ID a builder read changes, the builder runs again even when the model key stays the same. Direct reads from `ui.state` bypass this tracking. For a simple highlight, set `Style.hover` or `Style.pressed`. Paint applies these colors without calling the builder.

The root view still runs on every requested frame. Reuse saves work such as formatting and measuring text, at the cost of memory for the saved elements and text. Check the tradeoff with the [component benchmark](performance.md#component-builds).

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

Import `"core:fmt"` and the same `ui` package as the counter. If rows can move, derive IDs from a stable record key. Bifröst builds two extra rows at each edge. A row outside that range loses focus. Keep edits that must outlive scrolling in the model. Layout uses `f32`, so precision starts to matter around 16 million pixels of content.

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

Import the checkout's `edit` package. Call `keep` on every build that still uses the pointer. `finish` drops any entry you skipped. Changing the type at the same ID also drops the old value. `kept` looks up a value without extending its lifetime. `keep_drop` invalidates the pointer immediately.

## Input

Give each interactive element a unique nonzero ID. `ui.sub` derives a child ID from a parent ID, a part name and an optional index. Read state with `hovered`, `pressed`, `focused` and `captured`.

- During a primary `.Up` callback, `ui.released_from(&ctx)` returns the ID that held the press, even if the pointer moved outside its bounds. Use `ui.released_from(&ctx) == id` to decide whether a drag can commit. Capture has already cleared by then. An uncaptured release over the same element returns zero, as does a call outside primary release dispatch.
- Tab and Shift+Tab move focus. Press Enter or Space to activate a focused button. `ui.focus(&ctx, id)` reveals the target in vertical scroll containers. ID zero clears focus.
- Escape routes to the previously focused element. Without focus, Escape invalidates the tree. `state.key_fallback` can direct key events to a container when focus is empty.
- Page Up and Page Down move the focused scroll container by one viewport. Without focus, they use the last paged container or the one under the pointer.
- Set `aux_buttons` for middle and secondary drags. If a child under the pointer has no auxiliary handler enabled, the nearest enabled ancestor with `aux_buttons` under the pointer can capture the press. The capturing element receives those events through `on_event` without bubbling or clicking. Drop held input on `.Blur`, invalidation, removal and disable. A programmatic focus change can also end the interaction without a blur callback.
- A batch can contain several events. Guard one-shot actions and return true from `on_event` when the event is consumed. Never rebuild the view from a callback.

## Text and images

A zero-valued `edit.Edit` supports single-line UTF-8 selection and clipboard operations. Call `edit.destroy` when done. The default font covers Latin-1. Other runes use a system CJK font on demand, up to 2,048 cached glyphs. Missing glyphs fall back to a question mark. `mono` takes priority over `bold`. Both apply to the individual element. Load only trusted font files. Measuring text can update the atlas, so keep a font on one thread.

For a translucent panel over a model, bind a sampled image as described in [external images](embedding.md#external-images). Image indices start at one.

```odin
art := ui.image(root, 1, {grow = 1})
glass := ui.div(art, {backdrop_blur = 3, bg = ui.rgba(0x10182099), radius = 8})
ui.label(glass, "Model controls")
```

The blur samples the nearest image ancestor, up to a radius of eight logical pixels. It adds a quad and covers intervening content. It does not follow the image's rounded corners. For custom drawing, see the [studio canvas](../examples/studio/main.odin).
