# Client-side window decorations

Use the SDL3 host when you want Bifröst to draw a title bar and window controls. SDL handles native drag and resize requests, including Wayland compositor gestures. The same Vulkan renderer draws the bar and your view in a single pass.

![Bifröst counter with a client-drawn title bar and window controls](../../docs/decorations.png)

Install SDL3 development files and a Vulkan driver. On Windows, make `SDL3.lib` available to the linker and ship `SDL3.dll` with the executable. On macOS, use MoltenVK and an SDL3 library built for your target architecture.

```sh
mkdir -p build
odin run examples/decorations -o:speed -out:build/decorations
```

To exercise the native Wayland path from a Wayland session, run `SDL_VIDEO_DRIVER=wayland ./build/decorations`.

## Use an existing view

Import `desktop/sdl` in place of `desktop` in a standalone application. `desktop.View` takes a Bifröst element and an untyped `rawptr` model. Cast the model in the view, as the counter example does.

```odin
result := desktop.run({
    title = "Project", width = 960, height = 640,
    decorations = .Client,
    root = {align = .Stretch, bg = ui.rgb(0x141b28)},
}, view, &model)
```

See the [complete counter](../../examples/decorations/main.odin) for the imports, model, and error handling.

- Omit `decorations` for a system frame. If SDL cannot install a hit-test callback, the host requests a system frame.
- The title bar occupies the top 36 logical units of the window. Element bounds and pointer coordinates share the window origin. Bifröst clips content below the bar. Fullscreen uses the whole window.
- Drag the title to move. Use the edges and corners to resize. The window manager decides where the window can move and how it maximizes. The controls minimize, maximize or restore, and close.
- Call `run` on the main thread. It handles one window, consumes the SDL event queue, and returns after closing the window. Set `root.ui.close_requested` to exit from a view. Call `ui.notify(root.ui)` when the view needs another frame.

This host uses SDL3 for window creation and event handling. It does not initialize GLFW. For a GLFW window, borrowed Vulkan surface, or dedicated rendering thread, use [desktop](../README.md).
