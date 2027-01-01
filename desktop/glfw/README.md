# Opt-in GLFW backend

The `desktop` package uses SDL3 as the default host. It creates the window, pumps SDL events, and presents Vulkan frames.

This folder adds an opt-in backend for programs that already use GLFW. You create and own the GLFW window. This package installs the input callbacks on that window and feeds events into `desktop` through `desktop.Driver`. Package `host/glfw` (`package host_glfw`) opens a GLFW window and a Vulkan host when you do not want to create one yourself. This package is `package desktop_glfw`, not `package glfw`. Odin rejects a second package with the same name as `vendor:glfw`.

## Run a window this package opens

```odin
package main

import ui "../.."
import desktop_glfw "../../desktop/glfw"

view :: proc(root: ui.Element, model: rawptr) {
	ui.label(root, "Hello from GLFW")
}

main :: proc() {
	if res := desktop_glfw.run({title = "My window", width = 800, height = 600}, view); res != .SUCCESS {
		panic("run failed")
	}
}
```

Adjust the import paths to your folder layout. The `run` call blocks until the user closes the window.

## Attach a window your program owns

Open a Vulkan host on the window first, then pass its handles to `attach`. Keep the window and the host alive until you call `close`.

```odin
app: desktop_glfw.App
if res := desktop_glfw.attach(&app, window, host_glfw.present_handles(&host)); res != .SUCCESS {
	panic("attach failed")
}
defer desktop_glfw.close(&app)
```

Call `desktop_glfw.frame` each time you want to draw, or call `attach_threaded` and then `publish` and `pump` to present on a render thread. `open`, `open_threaded`, and `run_threaded` work like `run` and `attach`, except that this package opens the window through `host_glfw` for you.
