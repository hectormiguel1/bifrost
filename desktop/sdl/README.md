# Client-side window decorations

Use the SDL3 host when you want Bifröst to draw a title bar and window controls. SDL handles native drag and resize requests, including Wayland compositor gestures. The same Vulkan renderer draws the bar and your view in a single pass.

![Bifröst counter with a client-drawn title bar and window controls](../../docs/decorations.png)

Install SDL3 development files and a Vulkan driver. On Windows, make `SDL3.lib` available to the linker and ship `SDL3.dll` with the executable. On macOS, use MoltenVK and an SDL3 library built for your target architecture.

```sh
mkdir -p build
odin run examples/decorations -o:speed -out:build/decorations
```

To select Wayland explicitly, run `SDL_VIDEO_DRIVER=wayland ./build/decorations`.

## Use an existing view

The [decorations example](../../examples/decorations/main.odin) imports `desktop/sdl` as `desktop`. Keep the same view signature and mounted widgets you use with GLFW. Select `.Client` when you open the window.

```odin
result := desktop.run({
    title = "Project", width = 960, height = 640,
    decorations = .Client,
    root = {align = .Stretch, bg = ui.rgb(0x141b28)},
}, view, &model)
```

With `.Client`, the title bar takes the top 36 logical units. Use the root element for content layout. `root.ui.viewport` and pointer coordinates cover the entire window, including the bar. Fullscreen uses the whole window. Omit `decorations` to keep the system frame. SDL also requests a system frame if it can't install the hit test.

Call `run` on the main thread. It owns the SDL event queue for one window. Call `ui.notify(root.ui)` to request another frame or set `root.ui.close_requested` to exit. For a borrowed GLFW window, use [desktop](../README.md).

## Use a render thread

Import this package as `sdl` and its parent as `desktop`. Keep the window and app at stable addresses. On the main thread, create the window, attach the renderer and pump events until close. An empty destination lets the window own the Vulkan device and surface.

```odin
w: sdl.Window
app: desktop.App
sdl.create(&w, {title = "Project", width = 960, height = 640, decorations = .Client}) or_return
defer sdl.destroy(&w)
sdl.attach(&w, &app, {}, {}) or_return
defer desktop.close(&app)
for !app.ui.close_requested {
    sdl.pump(&w, view, &model) or_return
}
```

To share a device, use `w.handle` to create the Vulkan surface after `create`. Pass the populated `present.Handles` and render hooks to `attach`. Release borrowed resources after `desktop.close` and before `sdl.destroy`. If attachment fails, the caller still owns the window and any supplied Vulkan resources.

Set `w.scale` before pumping to scale the title bar, content and input together. Zero selects 1. The framebuffer keeps its native pixel extent. For views that size from the full viewport, subtract `sdl.bar_height(&w)` from the available height. Call `sdl.wake()` from a worker to interrupt the main thread's wait. A zero pump timeout polls, a positive value waits up to that many seconds and a negative value waits for an event.

If a view uses window-relative overlay anchors, pass `manual_bar = true` to
`sdl.pump`. Start the overlay stack on the full root, call `sdl.title_bar(page, &w)`
once in its base layer, and subtract the returned height from page content.
This keeps menus and pointer positions in the same coordinates.

## Fullscreen

Set `fullscreen = true` in the window options to start at the display's current resolution. SDL hides the system frame. With client decorations, the title bar takes zero space and the view receives pointer input all the way to the edges.

Set `fullscreen_shortcut = true` to let F11 enter and leave fullscreen, as in the [decorations example](../../examples/decorations/main.odin). Both options default to false. Modified shortcuts such as Ctrl+F11 still reach your view.

If you own the window, call `sdl.toggle_fullscreen(&w)` from a menu action or use `sdl.set_fullscreen(&w, enabled)` on the main thread. A true return means SDL accepted the request. The window manager may apply it later. Read `sdl.is_fullscreen(w)` in your `resize` callback to update a menu checkmark when the window changes.
