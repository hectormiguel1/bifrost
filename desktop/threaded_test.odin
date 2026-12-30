package desktop

@(require) import "base:runtime"
import "core:c"
@(require) import "core:math/bits"
@(require) import "core:mem"
@(require) import "core:sync"
@(require) import "core:testing"
@(require) import "core:thread"
@(require) import "core:time"
@(require) import "vendor:glfw"
@(require) import vk "vendor:vulkan"
@(require) import ui ".."
@(require) import "../host"
@(require) import "../present"
@(require) import "../scene"

// The render thread inherits context.user_ptr, so wake needs no global test state.
@(test)
threaded_driver_events_and_lifetime :: proc(t: ^testing.T) {
	Probe :: struct {
		app:              ^App,
		timeout:          f64,
		minimized, quit:  bool,
		woken, drawn:     sync.Sema,
		extent:           vk.Extent2D,
		width, height:    f32,
		calls:            int,
	}
	view :: proc(root: ui.Element, model: rawptr) {
		(cast(^Probe)model).calls += 1
	}
	app: App
	probe := Probe{app = &app, minimized = true}
	context.user_ptr = &probe
	driver := Driver{
		user = &probe,
		size = proc(user: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) {
			if (cast(^Probe)user).minimized do return
			return 160, 90, {320, 180}, true
		},
		wait = proc(user: rawptr, timeout: f64) {
			f := cast(^Probe)user
			f.timeout = timeout
			if f.quit do f.app.ui.close_requested = true
			if !f.minimized do ui.notify(&f.app.ui)
		},
		wake = proc() {
			sync.sema_post(&(cast(^Probe)context.user_ptr).woken)
		},
	}
	// Install a fake draw from the render thread before its first mailbox read.
	hooks := Render_Hooks{user = &probe, poll = proc(r: ^Render, user: rawptr) -> time.Duration {
		r.draw = proc(r: ^Render, p: ^Packet) -> vk.Result {
			f := cast(^Probe)r.hooks.user
			f.extent, f.width, f.height = p.framebuffer, p.width, p.height
			sync.sema_post(&f.drawn)
			return .SUCCESS
		}
		return 0
	}}
	memory :: proc "system" (_: vk.PhysicalDevice, props: ^vk.PhysicalDeviceMemoryProperties) {
		props^ = {}
	}
	resolve :: proc "system" (instance: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
		if name == "vkGetPhysicalDeviceMemoryProperties" do return auto_cast memory
		return stale_resolve(instance, name)
	}
	queue: Queue_Fake
	api := vk.Device_VTable{QueueWaitIdle = queue_fake_wait_idle}
	app.host.surface = vk.SurfaceKHR(7)
	dst := present.Handles{
		instance = vk.Instance(rawptr(&app)), physical = vk.PhysicalDevice(rawptr(&app)),
		device = vk.Device(rawptr(&app)), queue = vk.Queue(rawptr(&queue)),
		surface = app.host.surface, api = &api, resolve = resolve,
	}
	bad_drivers := [?]Driver{
		{size = driver.size, wait = driver.wait},
		{size = driver.size, wake = driver.wake},
		{wait = driver.wait, wake = driver.wake},
	}
	for bad in bad_drivers {
		testing.expect_value(t, attach_driver_threaded(&app, bad, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	testing.expect_value(t, attach_driver_threaded(&app, driver, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
	if !testing.expect_value(t, attach_driver_threaded(&app, driver, dst, {}, hooks), vk.Result.SUCCESS) do return
	defer close(&app)
	testing.expect_value(t, attach_driver_threaded(&app, driver, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, app.window, nil)
	testing.expect_value(t, handles(&app).device, dst.device)
	testing.expect_value(t, app.ui.updates.wake, driver.wake)

	app.ui.dirty = true
	testing.expect_value(t, pump(&app, view, &probe), vk.Result.SUCCESS)
	testing.expect_value(t, probe.timeout, f64(0))
	testing.expect_value(t, probe.calls, 0)
	testing.expect(t, sync.sema_wait_with_timeout(&probe.woken, RENDER_WAIT)) // zero packet acquired
	testing.expect_value(t, pump(&app, view, &probe, 0.25), vk.Result.SUCCESS)
	testing.expect_value(t, probe.timeout, f64(0.25))

	probe.minimized = false
	probe.timeout = -1
	testing.expect_value(t, pump(&app, view, &probe, 0), vk.Result.SUCCESS)
	testing.expect_value(t, probe.timeout, f64(0))
	testing.expect_value(t, probe.calls, 1)
	if !testing.expect(t, sync.sema_wait_with_timeout(&probe.drawn, RENDER_WAIT)) do return
	testing.expect_value(t, probe.extent, vk.Extent2D{320, 180})
	testing.expect(t, probe.width == 160 && probe.height == 90)
	testing.expect(t, sync.sema_wait_with_timeout(&probe.woken, RENDER_WAIT))

	probe.quit = true
	testing.expect_value(t, pump(&app, view, &probe), vk.Result.SUCCESS)
	testing.expect(t, app.ui.close_requested && probe.calls == 1)
	close(&app)
	testing.expect(t, sync.sema_wait_with_timeout(&probe.woken, RENDER_WAIT)) // render shutdown
	testing.expect(t, !attached(&app) && app.render == nil && app.host.surface == dst.surface && queue.waits == 1)
}

when #config(BIFROST_WSI, false) {
	THREADED_WAIT :: 5 * time.Second

	// Poll runs on the render thread; the test reads its atomics.
	Threaded_Probe :: struct {
		gate:      sync.Sema,
		hold:      bool, // poll parks on gate before its first pass
		timeouts:  u64,  // atomic: a park reached THREADED_WAIT without release
		polls:     u64,  // atomic
		early:     u64,  // atomic: close ran before any poll
		submitted: bool, // atomic: presenter.queue_used seen by poll
		extent:    u64,  // atomic: presenter extent, packed by threaded_test_extent
		closes:    u64,  // atomic
	}

	@(private)
	threaded_test_extent :: proc(w, h: u32) -> u64 {
		return u64(w) << 32 | u64(h)
	}

	@(private)
	threaded_test_poll :: proc(r: ^Render, user: rawptr) -> time.Duration {
		f := cast(^Threaded_Probe)user
		if f.hold {
			f.hold = false
			if !sync.sema_wait_with_timeout(&f.gate, THREADED_WAIT) do sync.atomic_store(&f.timeouts, 1)
		}
		sync.atomic_add(&f.polls, 1)
		e := r.presenter.extent
		sync.atomic_store(&f.extent, threaded_test_extent(e.width, e.height))
		sync.atomic_store(&f.submitted, r.presenter.queue_used)
		return 0
	}

	@(private)
	threaded_test_close :: proc(r: ^Render, user: rawptr) {
		f := cast(^Threaded_Probe)user
		if sync.atomic_load(&f.polls) == 0 do sync.atomic_add(&f.early, 1)
		sync.atomic_add(&f.closes, 1)
	}

	@(private)
	threaded_test_hooks :: proc(f: ^Threaded_Probe) -> Render_Hooks {
		return {user = f, poll = threaded_test_poll, close = threaded_test_close}
	}

	@(private)
	threaded_test_open :: proc(
		t: ^testing.T, app: ^App, title: cstring, hooks := Render_Hooks{},
		width := 240, height := 160,
	) -> bool {
		options := Options{title = title, width = width, height = height, hidden = true}
		return testing.expect_value(t, open_threaded(app, options, hooks), vk.Result.SUCCESS)
	}

	@(private)
	threaded_test_view :: proc(root: ui.Element, model: rawptr) {
		ui.button(root, 42, "Bifröst", {radius = 6})
	}

	@(private)
	threaded_test_count_view :: proc(root: ui.Element, model: rawptr) {
		counter := cast(^int)model
		counter^ += 1
		ui.button(root, 42, "Bifröst", {radius = 6})
		if counter^ == 2 {
			root.ui.close_requested = true
		} else {
			ui.notify(root.ui)
		}
	}

	// Animates: asks for another frame on every call.
	@(private)
	threaded_test_animate :: proc(root: ui.Element, model: rawptr) {
		(cast(^int)model)^ += 1
		ui.button(root, 42, "Bifröst", {radius = 6})
		ui.notify(root.ui)
	}

	// Pump and wake the render thread until it presents a w x h framebuffer from a real submit.
	@(private)
	threaded_test_await :: proc(app: ^App, probe: ^Threaded_Probe, w, h: u32) -> bool {
		want := threaded_test_extent(w, h)
		start := time.tick_now()
		for time.tick_since(start) < THREADED_WAIT {
			if pump(app, threaded_test_view, nil, 0.01) != .SUCCESS do return false
			render_wake(app.render)
			fw, fh := glfw.GetFramebufferSize(app.window)
			ready := sync.atomic_load(&probe.extent) == want && sync.atomic_load(&probe.submitted)
			if u32(fw) == w && u32(fh) == h && ready do return true
		}
		return false
	}

	Idle_Probe :: struct {
		image:     vk.Image,
		memory:    vk.DeviceMemory,
		pool:      vk.CommandPool,
		result:    vk.Result, // written on the render thread; read after close joins it
		submitted: bool,
		closes:    int,
	}

	// Submits an image layout transition on the borrowed queue and never waits for it.
	@(private)
	threaded_test_idle_poll :: proc(r: ^Render, user: rawptr) -> time.Duration {
		f := cast(^Idle_Probe)user
		if f.submitted do return 0
		f.submitted = true
		f.result = threaded_test_submit_transition(r, f)
		return 0
	}

	@(private)
	threaded_test_submit_transition :: proc(r: ^Render, f: ^Idle_Probe) -> vk.Result {
		g := render_handles(r)
		a, d := g.api, g.device
		image_info := vk.ImageCreateInfo{
			sType = .IMAGE_CREATE_INFO, imageType = .D2, format = .R8G8B8A8_UNORM,
			extent = {4, 4, 1}, mipLevels = 1, arrayLayers = 1, samples = {._1},
			usage = {.SAMPLED}, initialLayout = .UNDEFINED,
		}
		a.CreateImage(d, &image_info, nil, &f.image) or_return
		req: vk.MemoryRequirements
		a.GetImageMemoryRequirements(d, f.image, &req)
		memory_info := vk.MemoryAllocateInfo{
			sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size,
			memoryTypeIndex = u32(bits.trailing_zeros(req.memoryTypeBits)),
		}
		a.AllocateMemory(d, &memory_info, nil, &f.memory) or_return
		a.BindImageMemory(d, f.image, f.memory, 0) or_return
		pool_info := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = g.family}
		a.CreateCommandPool(d, &pool_info, nil, &f.pool) or_return
		alloc_info := vk.CommandBufferAllocateInfo{
			sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = f.pool,
			level = .PRIMARY, commandBufferCount = 1,
		}
		cmd: vk.CommandBuffer
		a.AllocateCommandBuffers(d, &alloc_info, &cmd) or_return
		begin_info := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
		a.BeginCommandBuffer(cmd, &begin_info) or_return
		barrier := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER, dstAccessMask = {.SHADER_READ},
			newLayout = .SHADER_READ_ONLY_OPTIMAL, image = f.image,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		a.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &barrier)
		a.EndCommandBuffer(cmd) or_return
		submit := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cmd}
		if r.destination.lock != nil do r.destination.lock(r.destination.queue_user)
		result := a.QueueSubmit(r.destination.queue, 1, &submit, {})
		if r.destination.unlock != nil do r.destination.unlock(r.destination.queue_user)
		return result
	}

	@(private)
	threaded_test_idle_close :: proc(r: ^Render, user: rawptr) {
		f := cast(^Idle_Probe)user
		g := render_handles(r)
		g.api.DestroyCommandPool(g.device, f.pool, nil)
		g.api.DestroyImage(g.device, f.image, nil)
		g.api.FreeMemory(g.device, f.memory, nil)
		f.closes += 1
	}

	// Persistent SUBOPTIMAL through the real queue and swapchain calls; counts swapchain creation.
	@(private)
	wsi_present_real: vk.ProcQueuePresentKHR
	@(private)
	wsi_create_real: vk.ProcCreateSwapchainKHR
	@(private)
	wsi_creates: u64 // atomic
	@(private)
	wsi_present_result: vk.Result // what the fake present reports

	@(private)
	wsi_queue_present :: proc "system" (queue: vk.Queue, info: ^vk.PresentInfoKHR) -> vk.Result {
		_ = wsi_present_real(queue, info)
		return wsi_present_result
	}

	@(private)
	wsi_create_swapchain :: proc "system" (
		device: vk.Device, info: ^vk.SwapchainCreateInfoKHR,
		allocator: ^vk.AllocationCallbacks, swapchain: ^vk.SwapchainKHR,
	) -> vk.Result {
		sync.atomic_add(&wsi_creates, 1)
		return wsi_create_real(device, info, allocator, swapchain)
	}

	// Returns a copy of the host table that the caller keeps alive for the app's lifetime.
	@(private)
	wsi_install :: proc(h: ^host.Host) -> vk.Device_VTable {
		table := h.vtable
		wsi_present_real, wsi_create_real = table.QueuePresentKHR, table.CreateSwapchainKHR
		table.QueuePresentKHR, table.CreateSwapchainKHR = wsi_queue_present, wsi_create_swapchain
		sync.atomic_store(&wsi_creates, 0)
		wsi_present_result = .SUBOPTIMAL_KHR
		return table
	}

	// Publishes like publish, but the packet's framebuffer is given instead of the window's.
	@(private)
	wsi_publish_framebuffer :: proc(app: ^App, fb: vk.Extent2D) -> vk.Result {
		r := app.render
		w, h := glfw.GetWindowSize(app.window)
		p := mailbox_write(&r.mail)
		root := ui.begin(&app.ui, f32(w), f32(h), app.root, f32(fb.height) / f32(h))
		threaded_test_view(root, nil)
		quads := ui.finish(&app.ui, p.storage)
		ok := packet_store(&r.mail, p, quads)
		app.ui.quads = nil
		if !ok do return .ERROR_OUT_OF_HOST_MEMORY
		p.width, p.height, p.framebuffer = f32(w), f32(h), fb
		mailbox_publish(&r.mail)
		render_wake(r)
		return .SUCCESS
	}

	@(private)
	wsi_wait_creates :: proc(app: ^App, n: u64) -> bool {
		start := time.tick_now()
		for time.tick_since(start) < THREADED_WAIT {
			if pump(app, threaded_test_view, nil, 0.01) != .SUCCESS do return false
			render_wake(app.render)
			if sync.atomic_load(&wsi_creates) >= n do return true
		}
		return false
	}

	@(private)
	wsi_wait_framebuffer :: proc(app: ^App, w, h: int) -> bool {
		start := time.tick_now()
		for time.tick_since(start) < THREADED_WAIT {
			if pump(app, threaded_test_view, nil, 0.01) != .SUCCESS do return false
			fw, fh := glfw.GetFramebufferSize(app.window)
			if int(fw) == w && int(fh) == h do return true
		}
		return false
	}

	// Helper threads for the pump tests. The watchdog turns a hang into a failure.
	@(private)
	pump_wake_later :: proc(data: rawptr) {
		done := cast(^bool)data
		time.sleep(50 * time.Millisecond)
		sync.atomic_store(done, true)
		glfw.PostEmptyEvent()
	}

	@(private)
	pump_release_later :: proc(data: rawptr) {
		probe := cast(^Threaded_Probe)data
		time.sleep(50 * time.Millisecond)
		sync.sema_post(&probe.gate)
	}

	Watchdog :: struct {
		stop:      sync.Sema, // posted by the test once pump has returned
		timed_out: u64,       // atomic
	}

	@(private)
	pump_watchdog :: proc(data: rawptr) {
		w := cast(^Watchdog)data
		if !sync.sema_wait_with_timeout(&w.stop, THREADED_WAIT) {
			sync.atomic_store(&w.timed_out, 1)
			glfw.PostEmptyEvent()
		}
	}

	@(test)
	threaded_run_loop :: proc(t: ^testing.T) {
		options := Options{title = "Bifröst threaded", width = 240, height = 160, hidden = true}
		count: int
		testing.expect_value(t, run_threaded(options, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, run_threaded(options, threaded_test_count_view, &count), vk.Result.SUCCESS)
		testing.expect_value(t, count, 2)
	}

	@(test)
	threaded_frames_presented :: proc(t: ^testing.T) {
		probe := Threaded_Probe{hold = true}
		app: App
		if !threaded_test_open(t, &app, "Bifröst presented", threaded_test_hooks(&probe)) do return
		defer close(&app)
		// Render is parked in poll: publish must return without waiting for it.
		for _ in 0 ..< 50 {
			testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
		}
		testing.expect_value(t, sync.atomic_load(&probe.timeouts), u64(0))
		testing.expect(t, mailbox_pending(&app.render.mail))
		sync.sema_post(&probe.gate)
		fw, fh := glfw.GetFramebufferSize(app.window)
		testing.expect(t, threaded_test_await(&app, &probe, u32(fw), u32(fh)))
	}

	@(test)
	threaded_pump_paces_animation :: proc(t: ^testing.T) {
		probe := Threaded_Probe{hold = true}
		app: App
		if !threaded_test_open(t, &app, "Bifröst pacing", threaded_test_hooks(&probe)) do return
		defer close(&app)
		calls: int
		testing.expect_value(t, publish(&app, threaded_test_animate, &calls), vk.Result.SUCCESS)
		testing.expect_value(t, calls, 1)
		testing.expect(t, mailbox_pending(&app.render.mail))
		// Render is parked, so the animating UI must not publish again.
		for _ in 0 ..< 50 {
			testing.expect_value(t, pump(&app, threaded_test_animate, &calls, 0), vk.Result.SUCCESS)
		}
		testing.expect_value(t, calls, 1)
		// Input is never throttled.
		append(&app.events, ui.Event{kind = .Move, x = 10, y = 10})
		testing.expect_value(t, pump(&app, threaded_test_animate, &calls, 0), vk.Result.SUCCESS)
		testing.expect_value(t, calls, 2)
		// Releasing render lets the animation continue.
		sync.sema_post(&probe.gate)
		start := time.tick_now()
		for calls == 2 && time.tick_since(start) < THREADED_WAIT {
			testing.expect_value(t, pump(&app, threaded_test_animate, &calls, 0.01), vk.Result.SUCCESS)
		}
		testing.expect(t, calls > 2)
		testing.expect_value(t, sync.atomic_load(&probe.timeouts), u64(0))
	}

	@(test)
	threaded_resize_follows_framebuffer :: proc(t: ^testing.T) {
		probe: Threaded_Probe
		app: App
		if !threaded_test_open(t, &app, "Bifröst resize", threaded_test_hooks(&probe)) do return
		defer close(&app)
		fw, fh := glfw.GetFramebufferSize(app.window)
		testing.expect(t, threaded_test_await(&app, &probe, u32(fw), u32(fh)))
		glfw.SetWindowSize(app.window, 120, 80)
		testing.expect(t, threaded_test_await(&app, &probe, 120, 80))
	}

	@(test)
	threaded_close_in_flight :: proc(t: ^testing.T) {
		probe: Threaded_Probe
		app: App
		if !threaded_test_open(t, &app, "Bifröst in flight", threaded_test_hooks(&probe)) do return
		fw, fh := glfw.GetFramebufferSize(app.window)
		testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
		testing.expect(t, threaded_test_await(&app, &probe, u32(fw), u32(fh)))
		for _ in 0 ..< 8 {
			testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
		}
		close(&app)
		testing.expect_value(t, sync.atomic_load(&probe.closes), u64(1))
		testing.expect(t, app.window == nil && app.render == nil && raw_data(app.events) == nil)
	}

	@(test)
	threaded_close_immediately :: proc(t: ^testing.T) {
		for _ in 0 ..< 20 {
			probe: Threaded_Probe
			app: App
			if !threaded_test_open(t, &app, "Bifröst immediate", threaded_test_hooks(&probe)) do return
			close(&app)
			testing.expect_value(t, sync.atomic_load(&probe.closes), u64(1))
			testing.expect_value(t, sync.atomic_load(&probe.early), u64(0))
		}
	}

	@(test)
	threaded_idle_queue_before_close :: proc(t: ^testing.T) {
		// No frame is ever published: the hook's own submission must finish before its resources go.
		for _ in 0 ..< 8 {
			probe: Idle_Probe
			app: App
			hooks := Render_Hooks{user = &probe, poll = threaded_test_idle_poll, close = threaded_test_idle_close}
			if !threaded_test_open(t, &app, "Bifröst idle", hooks) do return
			close(&app)
			testing.expect_value(t, probe.result, vk.Result.SUCCESS)
			testing.expect_value(t, probe.closes, 1)
		}
	}

	@(test)
	threaded_repaint_publishes_while_pending :: proc(t: ^testing.T) {
		probe := Threaded_Probe{hold = true}
		app: App
		if !threaded_test_open(t, &app, "Bifröst repaint", threaded_test_hooks(&probe)) do return
		defer close(&app)
		calls: int
		testing.expect_value(t, publish(&app, threaded_test_animate, &calls), vk.Result.SUCCESS)
		testing.expect(t, mailbox_pending(&app.render.mail))
		// Render is parked, so only the repaint request can publish.
		render_notify(app.render)
		testing.expect_value(t, pump(&app, threaded_test_animate, &calls, 0), vk.Result.SUCCESS)
		testing.expect_value(t, calls, 2)
		sync.sema_post(&probe.gate)
	}

	@(test)
	threaded_pump_sleeps_when_idle :: proc(t: ^testing.T) {
		app: App
		if !threaded_test_open(t, &app, "Bifröst idle pump") do return
		defer close(&app)
		testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
		done: bool
		worker := thread.create_and_start_with_data(&done, pump_wake_later)
		count: int
		// A pump that never sleeps returns at once and runs into the count limit.
		for !sync.atomic_load(&done) && count < 100 {
			if !testing.expect_value(t, pump(&app, threaded_test_view, nil, -1), vk.Result.SUCCESS) do break
			count += 1
		}
		testing.expect(t, sync.atomic_load(&done))
		thread.join(worker)
		thread.destroy(worker)
		testing.expect(t, count < 100)
	}

	@(test)
	threaded_acquire_wakes_pump :: proc(t: ^testing.T) {
		probe := Threaded_Probe{hold = true}
		app: App
		if !threaded_test_open(t, &app, "Bifröst acquire wake", threaded_test_hooks(&probe)) do return
		defer close(&app)
		calls: int
		testing.expect_value(t, publish(&app, threaded_test_animate, &calls), vk.Result.SUCCESS)
		testing.expect(t, mailbox_pending(&app.render.mail) && app.ui.dirty)
		glfw.PollEvents() // stray window events would wake the pump before the acquire
		watch: Watchdog
		release := thread.create_and_start_with_data(&probe, pump_release_later)
		watchdog := thread.create_and_start_with_data(&watch, pump_watchdog)
		before := calls
		// Only the render thread's acquire wake can return a blocked pump with a publish.
		for calls == before && sync.atomic_load(&watch.timed_out) == 0 {
			testing.expect_value(t, pump(&app, threaded_test_animate, &calls, -1), vk.Result.SUCCESS)
		}
		sync.sema_post(&watch.stop)
		thread.join(release)
		thread.join(watchdog)
		thread.destroy(release)
		thread.destroy(watchdog)
		testing.expect_value(t, sync.atomic_load(&watch.timed_out), u64(0))
		testing.expect(t, calls > before)
	}

	@(test)
	threaded_suboptimal_settles :: proc(t: ^testing.T) {
		h: host.Host
		if !testing.expect_value(t, host.open(&h, "Bifröst suboptimal", 240, 160, false), vk.Result.SUCCESS) do return
		defer host.close(&h)
		table := wsi_install(&h)
		dst := host.present_handles(&h)
		dst.api = &table
		probe: Threaded_Probe
		app: App
		if !testing.expect_value(t, attach_threaded(&app, h.window, dst, {}, nil, threaded_test_hooks(&probe)), vk.Result.SUCCESS) do return
		defer close(&app)
		testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
		// Persistent SUBOPTIMAL on a matching surface: one rebuild, then the repeat is accepted.
		testing.expect(t, wsi_wait_creates(&app, 2))
		for _ in 0 ..< 20 {
			testing.expect_value(t, pump(&app, threaded_test_view, nil, 0.01), vk.Result.SUCCESS)
			render_wake(app.render)
		}
		testing.expect_value(t, sync.atomic_load(&wsi_creates), u64(2))
	}

	@(test)
	threaded_suboptimal_clamped_then_resized :: proc(t: ^testing.T) {
		h: host.Host
		if !testing.expect_value(t, host.open(&h, "Bifröst clamped", 240, 160, false), vk.Result.SUCCESS) do return
		defer host.close(&h)
		table := wsi_install(&h)
		dst := host.present_handles(&h)
		dst.api = &table
		probe: Threaded_Probe
		app: App
		if !testing.expect_value(t, attach_threaded(&app, h.window, dst, {}, nil, threaded_test_hooks(&probe)), vk.Result.SUCCESS) do return
		defer close(&app)
		// The packet asks for 200x120 but the surface gives 240x160: one rebuild, then accepted.
		testing.expect_value(t, wsi_publish_framebuffer(&app, {200, 120}), vk.Result.SUCCESS)
		testing.expect(t, wsi_wait_creates(&app, 2))
		for _ in 0 ..< 20 {
			testing.expect_value(t, pump(&app, threaded_test_view, nil, 0.01), vk.Result.SUCCESS)
			render_wake(app.render)
		}
		testing.expect_value(t, sync.atomic_load(&wsi_creates), u64(2))
		// Window now matches the packet: the swapchain must rebuild to it, and creation stays bounded.
		glfw.SetWindowSize(h.window, 200, 120)
		testing.expect(t, wsi_wait_framebuffer(&app, 200, 120))
		testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
		testing.expect(t, threaded_test_await(&app, &probe, 200, 120))
		testing.expect(t, sync.atomic_load(&wsi_creates) <= 6)
	}

	@(test)
	threaded_borrowed_window_can_reattach :: proc(t: ^testing.T) {
		h: host.Host
		if !testing.expect_value(t, host.open(&h, "Bifröst threaded borrowed", 260, 180, false), vk.Result.SUCCESS) do return
		defer host.close(&h)
		dst := host.present_handles(&h)
		for _ in 0 ..< 2 {
			app, other: App
			probe: Threaded_Probe
			if !testing.expect_value(t, attach_threaded(&app, h.window, dst, {}, nil, threaded_test_hooks(&probe)), vk.Result.SUCCESS) do return
			defer close(&app)
			testing.expect_value(t, attach_threaded(&other, h.window, dst), vk.Result.ERROR_INITIALIZATION_FAILED)
			testing.expect_value(t, publish(&app, threaded_test_view), vk.Result.SUCCESS)
			fw, fh := glfw.GetFramebufferSize(h.window)
			testing.expect(t, threaded_test_await(&app, &probe, u32(fw), u32(fh)))
			close(&app)
			testing.expect_value(t, glfw.GetWindowUserPointer(h.window), rawptr(nil))
			testing.expect_value(t, h.vtable.DeviceWaitIdle(h.device), vk.Result.SUCCESS)
		}
	}

	@(test)
	threaded_frame_and_invalid_calls :: proc(t: ^testing.T) {
		zero: App
		testing.expect_value(t, open_threaded(nil, {}), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, publish(nil, threaded_test_view), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, publish(&zero, threaded_test_view), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, pump(&zero, threaded_test_view), vk.Result.ERROR_INITIALIZATION_FAILED)

		probe: Threaded_Probe
		app: App
		if !threaded_test_open(t, &app, "Bifröst frame", threaded_test_hooks(&probe)) do return
		defer close(&app)
		testing.expect_value(t, frame(&app, threaded_test_view), vk.Result.SUCCESS)
		testing.expect_value(t, set_image(&app, 1, {3, 4, .SHADER_READ_ONLY_OPTIMAL}), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, pump(&app, nil), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
}

// Headless only: GLFW is not initialized, so a fake window reports no area and no events.
when !#config(BIFROST_WSI, false) {
	@(test)
	publish_without_area_sends_empty_packet :: proc(t: ^testing.T) {
		app: App
		r: Render
		testing.expect(t, mailbox_init(&r.mail))
		defer mailbox_destroy(&r.mail)
		app.window = glfw.WindowHandle(rawptr(&app))
		app.driver = glfw_driver(&app)
		app.render = &r
		app.ui.dirty = true
		p := mailbox_write(&r.mail)
		p.count = 3
		p.width, p.height = 9, 9
		p.framebuffer = {9, 9}
		calls: int
		testing.expect_value(t, publish(&app, headless_view, &calls), vk.Result.NOT_READY)
		testing.expect_value(t, calls, 0)
		testing.expect(t, !app.ui.dirty)
		testing.expect(t, sync.atomic_load(&r.wake_pending))
		testing.expect(t, mailbox_acquire(&r.mail))
		read := mailbox_read(&r.mail)
		testing.expect_value(t, read.count, 0)
		testing.expect_value(t, read.width, f32(0))
		testing.expect_value(t, read.height, f32(0))
		testing.expect_value(t, read.framebuffer, vk.Extent2D{})
		// The zero packet is already acquired, so nothing is pending and a dirty UI makes pump publish.
		app.ui.dirty = true
		testing.expect_value(t, pump(&app, headless_view, &calls, 0), vk.Result.SUCCESS)
		testing.expect(t, mailbox_pending(&r.mail))
	}

	@(test)
	render_failure_reaches_publish_and_pump :: proc(t: ^testing.T) {
		app: App
		r: Render
		testing.expect(t, mailbox_init(&r.mail))
		defer mailbox_destroy(&r.mail)
		app.window = glfw.WindowHandle(rawptr(&app))
		app.driver = glfw_driver(&app)
		app.render = &r
		app.ui.dirty = false
		r.failure = i32(vk.Result.ERROR_DEVICE_LOST)
		calls: int
		testing.expect_value(t, pump(&app, headless_view, &calls, 0), vk.Result.ERROR_DEVICE_LOST)
		testing.expect_value(t, publish(&app, headless_view, &calls), vk.Result.ERROR_DEVICE_LOST)
		testing.expect_value(t, calls, 0)
		testing.expect(t, !mailbox_pending(&r.mail))
	}

	@(private)
	publish_oom_boxes :: proc(root: ui.Element, model: rawptr) {
		ui.div(root, {bg = ui.rgb(0xc00000), width = 10, height = 10})
		ui.div(root, {bg = ui.rgb(0x0000c0), width = 10, height = 10})
	}

	@(test)
	publish_allocation_failure_keeps_pending_packet :: proc(t: ^testing.T) {
		app: App
		if !testing.expect(t, ui.init(&app.ui)) do return
		defer ui.destroy(&app.ui)
		app.driver.size = proc(_: rawptr) -> (w, h: c.int, extent: vk.Extent2D, ok: bool) {
			return 100, 100, {100, 100}, true
		}
		r: Render
		if !testing.expect(t, mailbox_init(&r.mail, 1)) do return
		defer mailbox_destroy(&r.mail)
		app.render = &r
		// Known good frame the render thread has not taken yet.
		want := scene.Quad{bounds = {1, 2, 3, 4}}
		seed := mailbox_write(&r.mail)
		seed.count = 1
		seed.width, seed.height = 7, 5
		seed.framebuffer = {11, 13}
		seed.storage[0] = want
		mailbox_publish(&r.mail)
		// Fail the spill from the one-quad packet into owned UI storage.
		storage_alloc := app.ui.storage.allocator
		app.ui.storage.allocator = runtime.nil_allocator()
		result := publish(&app, publish_oom_boxes)
		app.ui.storage.allocator = storage_alloc
		testing.expect_value(t, result, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
		testing.expect(t, app.ui.stale && mailbox_pending(&r.mail))

		// Now let finish succeed but fail packet growth, then atlas snapshotting.
		mail_alloc := r.mail.allocator
		r.mail.allocator = runtime.nil_allocator()
		defer r.mail.allocator = mail_alloc
		testing.expect_value(t, publish(&app, publish_oom_boxes), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
		testing.expect(t, len(app.ui.storage) == 2 && app.ui.stale && mailbox_pending(&r.mail))
		app.ui.font.atlas_gen += 1
		app.root.bg = ui.rgb(0x132338)
		testing.expect_value(t, publish(&app, proc(_: ui.Element, _: rawptr) {}), vk.Result.ERROR_OUT_OF_HOST_MEMORY)
		testing.expect(t, app.ui.stale && mailbox_pending(&r.mail))

		// All three failures leave the original packet intact.
		testing.expect(t, mailbox_acquire(&r.mail))
		read := mailbox_read(&r.mail)
		testing.expect_value(t, read.count, 1)
		testing.expect_value(t, read.width, f32(7))
		testing.expect_value(t, read.height, f32(5))
		testing.expect_value(t, read.framebuffer, vk.Extent2D{11, 13})
		testing.expect(t, read.storage[0] == want)
	}

	// The fail_at-th allocation fails and the rest are forwarded. Zero-size requests are not counted.
	@(private)
	Fail_Alloc :: struct {
		backing:        mem.Allocator,
		count, fail_at: int, // the fail_at-th allocation fails; 0 never fails
	}

	@(private)
	fail_alloc_proc :: proc(
		data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
		old_memory: rawptr, old_size: int, location := #caller_location,
	) -> ([]byte, mem.Allocator_Error) {
		fail := cast(^Fail_Alloc)data
		if (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size > 0 {
			fail.count += 1
			if fail.count == fail.fail_at do return nil, .Out_Of_Memory
		}
		return fail.backing.procedure(fail.backing.data, mode, size, alignment, old_memory, old_size, location)
	}

	@(test)
	attach_threaded_cleans_up_failed_allocations :: proc(t: ^testing.T) {
		tracker: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracker, context.allocator)
		defer mem.tracking_allocator_destroy(&tracker)
		fail := Fail_Alloc{backing = mem.tracking_allocator(&tracker)}
		context.allocator = {fail_alloc_proc, &fail}

		probe: ui.UI
		testing.expect(t, ui.init(&probe))
		ui.destroy(&probe)
		base := fail.count

		table: vk.Device_VTable
		destination := present.Handles{
			instance = vk.Instance(rawptr(uintptr(1))), physical = vk.PhysicalDevice(rawptr(uintptr(1))),
			device = vk.Device(rawptr(uintptr(1))), queue = vk.Queue(rawptr(uintptr(1))),
			surface = vk.SurfaceKHR(1), api = &table, resolve = stale_resolve,
		}
		// Allocations 1 to 4 are the Render and its three mailbox slots, 5 the atlas copy, 6 the render thread object.
		for i in 1 ..= 6 {
			fail.count = 0
			fail.fail_at = base + i
			app: App
			result := attach_threaded(&app, glfw.WindowHandle(rawptr(&table)), destination)
			if result == .SUCCESS do close(&app)
			want := vk.Result.ERROR_OUT_OF_HOST_MEMORY if i < 6 else .ERROR_INITIALIZATION_FAILED
			testing.expect_value(t, result, want)
			testing.expect(t, app.window == nil && app.render == nil)
			testing.expect(t, len(tracker.allocation_map) == 0 && len(tracker.bad_free_array) == 0)
		}
	}
}
