package present_wsi

@(require) import "../../host"
@(require) import present ".."
@(require) import "core:mem"
@(require) import "core:testing"
@(require) import vk "vendor:vulkan"

when #config(BIFROST_WSI, false) {
	@(test)
	hidden_window :: proc(t: ^testing.T) {
		window: host.Host
		result := host.open(&window, "Bifröst presenter test", 96, 64, false)
		testing.expect_value(t, result, vk.Result.SUCCESS)
		if result != .SUCCESS do return
		defer host.close(&window)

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
			testing.expect_value(t, result, vk.Result.SUCCESS)
			if result != .SUCCESS do return

			for frame in 0 ..< 12 {
				cmd: vk.CommandBuffer
				cmd, result = present.begin(&p)
				testing.expect_value(t, result, vk.Result.SUCCESS)
				if result != .SUCCESS do return
				testing.expect(t, cmd != nil)

				result = present.end(&p)
				testing.expect(t, result == .SUCCESS || result == .SUBOPTIMAL_KHR)
				if result != .SUCCESS && result != .SUBOPTIMAL_KHR do return
				if h.present_wait do testing.expect_value(t, p.present_id, u64(frame + 1))
			}
			present.destroy(&p)
			testing.expect_value(t, len(tracker.allocation_map), 0)
		}
	}
}
