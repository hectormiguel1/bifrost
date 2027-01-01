#+build windows, linux
package d3d9_glfw

import g "vendor:glfw"
import d3d9 ".."

// Main thread only, with GLFW initialized by the caller. Never calls g.Init or g.Terminate.
// Linux: on success DXVK_WSI_DRIVER stays set to GLFW process-wide; do not switch while live.
open :: proc(d: ^d3d9.Device) -> bool {
	return d3d9.open_with(d, "GLFW", open_glfw_window)
}

@(private)
close_glfw_window :: proc(window: rawptr) {
	if window != nil do g.DestroyWindow(g.WindowHandle(window))
}

@(private)
open_glfw_window :: proc(d: ^d3d9.Device) -> (window: rawptr, failure: string) {
	when ODIN_OS == .Linux {
		// Empty when GLFW is not initialized. DXVK aborts the process without Vulkan surface extensions.
		if len(g.GetRequiredInstanceExtensions()) == 0 do return nil, "d3d9: Vulkan unavailable"
	}
	g.WindowHint(g.CLIENT_API, g.NO_API)
	g.WindowHint(g.VISIBLE, false)
	win := g.CreateWindow(1, 1, "Bifrost D3D9", nil, nil)
	// GLFW has no hint getter, so the defaults are restored right after the window is made.
	g.DefaultWindowHints()
	if win == nil do return nil, "d3d9: window failed"
	d.window = rawptr(win)
	d.window_close = close_glfw_window
	when ODIN_OS == .Windows {
		return rawptr(g.GetWin32Window(win)), ""
	} else {
		return rawptr(win), ""
	}
}
