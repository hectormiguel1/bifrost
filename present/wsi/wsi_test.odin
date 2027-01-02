#+test
package present_wsi

@(require) import "../../host"
@(require) import present ".."
@(require) import "core:mem"
@(require) import "core:testing"
@(require) import sdl "vendor:sdl3"
@(require) import vk "vendor:vulkan"

when #config(BIFROST_WSI, false) {
	sdl_surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
		return sdl.Vulkan_CreateSurface(cast(^sdl.Window)window, instance, nil, out)
	}

	@(test)
	hidden_window :: proc(t: ^testing.T) {
		window: host.Host
		if !testing.expect(t, sdl.InitSubSystem({.VIDEO})) do return
		defer sdl.QuitSubSystem({.VIDEO})
		win := sdl.CreateWindow("Bifröst presenter test", 96, 64, {.VULKAN, .HIDDEN})
		if !testing.expect(t, win != nil) do return
		defer sdl.DestroyWindow(win)
		count: u32
		exts := sdl.Vulkan_GetInstanceExtensions(&count)
		if !testing.expect(t, exts != nil) do return
		loader := rawptr(sdl.Vulkan_GetVkGetInstanceProcAddr())
		result := host.open_vulkan(&window, "Bifröst presenter test", loader, exts[:count], win, sdl_surface)
		if !testing.expect_value(t, result, vk.Result.SUCCESS) do return
		defer host.close_vulkan(&window)

		h := host.present_handles(&window)
		tracker: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracker, context.allocator)
		defer mem.tracking_allocator_destroy(&tracker)

		for _ in 0 ..< 2 {
			p: present.Presenter
			defer present.destroy(&p)
			{
				context.allocator = mem.tracking_allocator(&tracker)
				result = present.init(&p, h, 96, 64)
			}
			if !testing.expect_value(t, result, vk.Result.SUCCESS) do return

			for frame in 0 ..< 12 {
				cmd: vk.CommandBuffer
				cmd, result = present.begin(&p)
				if !testing.expect_value(t, result, vk.Result.SUCCESS) do return
				testing.expect(t, cmd != nil)
				result = present.end(&p)
				if !testing.expect(t, result == .SUCCESS || result == .SUBOPTIMAL_KHR) do return
				if h.present_wait do testing.expect_value(t, p.present_id, u64(frame + 1))
			}
			present.destroy(&p)
			testing.expect_value(t, len(tracker.allocation_map), 0)
		}
	}
}
