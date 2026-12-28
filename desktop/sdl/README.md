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

Import `desktop/sdl` in place of `desktop` in a standalone application. `desktop.View` takes a Bifröst element and a `rawptr` model. Cast the model in the view, as the counter example does.

```odin
result := desktop.run({
    title = "Project", width = 960, height = 640,
    decorations = .Client,
    root = {align = .Stretch, bg = ui.rgb(0x141b28)},
}, view, &model)
```

See the [complete counter](../../examples/decorations/main.odin) for the imports, model, and error handling.

With `.Client`, the title bar takes the top 36 logical units. Bounds and pointer coordinates still start at the window origin. Fullscreen uses the whole window. Omit `decorations` to keep the system frame. SDL also requests a system frame if it can't install the hit test.

Call `run` on the main thread. It owns the SDL event queue for one window. Call `ui.notify(root.ui)` to request another frame or set `root.ui.close_requested` to exit. For a borrowed GLFW window or a dedicated render thread, use [desktop](../README.md).
