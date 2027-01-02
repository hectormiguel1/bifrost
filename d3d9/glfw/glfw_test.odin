#+test
#+build windows, linux
package d3d9_glfw

import "core:dynlib"
@(require) import "core:fmt"
import "core:log"
@(require) import "core:os"
import "core:testing"
@(require) import g "vendor:glfw"
import d3d9 ".."

@(test)
unit_glfw_open_guards :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	testing.expect(t, !open(nil))
	busy := d3d9.Device{library = dynlib.Library(rawptr(uintptr(1)))}
	testing.expect(t, !open(&busy) && busy.error == "d3d9: driver busy")
	close_glfw_window(nil)
	when ODIN_OS == .Linux && !#config(BIFROST_D3D9_GLFW_LIVE, false) && !#config(BIFROST_D3D9_LIVE, false) && !#config(BIFROST_WSI, false) {
		saved, found := os.lookup_env("DXVK_WSI_DRIVER", context.temp_allocator)
		defer if found { _ = os.set_env("DXVK_WSI_DRIVER", saved) } else { _ = os.unset_env("DXVK_WSI_DRIVER") }
		testing.expect_value(t, os.set_env("DXVK_WSI_DRIVER", "SDL3"), nil)
		sdl_driver: d3d9.Device
		testing.expect(t, !open(&sdl_driver) && sdl_driver.error == "d3d9: DXVK_WSI_DRIVER must be GLFW")
		testing.expect_value(t, os.set_env("DXVK_WSI_DRIVER", "GLFW"), nil)
		no_glfw: d3d9.Device
		testing.expect(t, !open(&no_glfw) && no_glfw.window == nil)
		testing.expect(t, no_glfw.error == "d3d9: Vulkan unavailable" || no_glfw.error == "d3d9: library not found")
	}
}

when #config(BIFROST_D3D9_GLFW_LIVE, false) {
	BIFROST_D3D9_VISIBLE_HINTS :: #config(BIFROST_D3D9_VISIBLE_HINTS, false)

	@(test)
	live_glfw_open_and_hints_restored :: proc(t: ^testing.T) {
		if !bool(g.Init()) {
			testing.expect(t, false, "glfw.Init failed")
			return
		}
		defer g.Terminate()
		dev: d3d9.Device
		if !testing.expect(t, open(&dev), fmt.tprintf("d3d9.open failed: %s", dev.error)) do return
		tgt: d3d9.Target
		if testing.expect(t, d3d9.target_init(&tgt, &dev, 32, 32)) {
			testing.expect(t, d3d9.begin(&tgt) && d3d9.end(&tgt))
		}
		d3d9.target_destroy(&tgt)
		testing.expect(t, d3d9.close(&dev))
		when !BIFROST_D3D9_VISIBLE_HINTS do g.WindowHint(g.VISIBLE, false)
		w := g.CreateWindow(64, 64, "hint-check", nil, nil)
		g.DefaultWindowHints()
		if w == nil {
			testing.expect(t, false, "after successful open: could not create probe window")
			return
		}
		defer g.DestroyWindow(w)
		testing.expect(t, g.GetWindowAttrib(w, g.CLIENT_API) != g.NO_API, "CLIENT_API restored")
		when BIFROST_D3D9_VISIBLE_HINTS {
			testing.expect(t, g.GetWindowAttrib(w, g.VISIBLE) == 1, "VISIBLE restored")
		} else {
			fmt.eprintln("skip: VISIBLE-restored check needs BIFROST_D3D9_VISIBLE_HINTS (private Xvfb)")
		}
	}
}
