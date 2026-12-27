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

Use `keep` to retain state for as long as a widget appears. The following field owns an editor. Its cleanup releases the editor's contents. Bifröst frees the state object.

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
