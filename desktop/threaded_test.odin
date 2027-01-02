#+test
package desktop

@(require) import "base:runtime"
import "core:c"
@(require) import "core:log"
@(require) import "core:mem"
import "core:sync"
import "core:testing"
@(require) import "core:thread"
import "core:time"
import s "vendor:sdl3"
import vk "vendor:vulkan"
import ui ".."
@(require) import "../host"
import "../present"
@(require) import "../scene"

@(test)
threaded_driver_events_and_lifetime :: proc(t: ^testing.T) {
	Probe :: struct { app: ^App, min, quit: bool, woken, drawn: sync.Sema, calls: int }
	view :: proc(root: ui.Element, model: rawptr) { (cast(^Probe)model).calls += 1 }
	app := App{}
	p := Probe{app = &app, min = true}
	context.user_ptr = &p
	drv := Driver{
		user = &p,
		size = proc(u: rawptr) -> (w, h: c.int, e: vk.Extent2D, ok: bool) {
			if (cast(^Probe)u).min do return
			return 160, 90, {320, 180}, true
		},
		wait = proc(u: rawptr, _: f64) {
			f := cast(^Probe)u
			if f.quit do f.app.ui.close_requested = true
			if !f.min do ui.notify(&f.app.ui)
		},
		wake = proc() { sync.sema_post(&(cast(^Probe)context.user_ptr).woken) },
	}
	hooks := Render_Hooks{user = &p, poll = proc(r: ^Render, _: rawptr) -> time.Duration {
		r.draw = proc(r: ^Render, _: ^Packet) -> vk.Result {
			sync.sema_post(&(cast(^Probe)r.hooks.user).drawn)
			return .SUCCESS
		}
		return 0
	}}
	mem_props :: proc "system" (_: vk.PhysicalDevice, pr: ^vk.PhysicalDeviceMemoryProperties) { pr^ = {} }
	resolve :: proc "system" (i: vk.Instance, n: cstring) -> vk.ProcVoidFunction {
		return auto_cast mem_props if n == "vkGetPhysicalDeviceMemoryProperties" else stale_resolve(i, n)
	}
	q, api := Queue_Fake{}, vk.Device_VTable{QueueWaitIdle = queue_fake_wait_idle}
	surface := vk.SurfaceKHR(7)
	h := rawptr(&app)
	dst := present.Handles{
		instance = vk.Instance(h), physical = vk.PhysicalDevice(h), device = vk.Device(h),
		// Safe: close(&app) finishes the borrow before this local table leaves scope.
		queue = vk.Queue(rawptr(&q)), surface = surface, api = (^vk.Device_VTable)(rawptr(&api)), resolve = resolve,
	}
	dst_ok := true
	for bad in ([?]Driver{
		{size = drv.size, wait = drv.wait}, {size = drv.size, wake = drv.wake}, {wait = drv.wait, wake = drv.wake},
	}) {
		dst_ok &= attach_driver_threaded(&app, bad, dst) == .ERROR_INITIALIZATION_FAILED
	}
	testing.expect(t, dst_ok && attach_driver_threaded(&app, drv, dst, {}, nil, hooks) == .SUCCESS)
	defer close(&app)
	app.ui.dirty = true
	testing.expect(t, pump(&app, view, &p) == .SUCCESS && sync.sema_wait_with_timeout(&p.woken, RENDER_WAIT))
	p.min = false
	testing.expect(t, pump(&app, view, &p, 0) == .SUCCESS && p.calls == 1)
	testing.expect(t, sync.sema_wait_with_timeout(&p.drawn, RENDER_WAIT))
	p.quit = true
	testing.expect_value(t, pump(&app, view, &p), vk.Result.SUCCESS)
	close(&app)
	testing.expect(t, !attached(&app) && q.waits == 1)
}

when #config(BIFROST_WSI, false) {
	Threaded_Probe :: struct { gate, parked: sync.Sema, hold, submitted: bool, extent, closes, timeouts: u64 }
	Watchdog :: struct { stop: sync.Sema, timed_out: u64 }
	@(private) wsi_present_real: vk.ProcQueuePresentKHR
	@(private) wsi_create_real: vk.ProcCreateSwapchainKHR
	@(private) wsi_creates: u64
	@(private) wsi_present_result: vk.Result
	@(private) t_extent :: proc(w, h: u32) -> u64 { return u64(w) << 32 | u64(h) }
	@(private) t_poll :: proc(r: ^Render, u: rawptr) -> time.Duration {
		f := cast(^Threaded_Probe)u
		if sync.atomic_exchange(&f.hold, false) {
			sync.sema_post(&f.parked)
			if !sync.sema_wait_with_timeout(&f.gate, RENDER_WAIT) do sync.atomic_store(&f.timeouts, 1)
		}
		e := r.presenter.extent
		sync.atomic_store(&f.extent, t_extent(e.width, e.height))
		sync.atomic_store(&f.submitted, r.presenter.queue_used)
		return 0
	}
	@(private) t_close :: proc(_: ^Render, u: rawptr) { sync.atomic_add(&(cast(^Threaded_Probe)u).closes, 1) }
	@(private) t_hooks :: proc(f: ^Threaded_Probe) -> Render_Hooks { return {user = f, poll = t_poll, close = t_close} }
	@(private) t_animate :: proc(root: ui.Element, model: rawptr) {
		(cast(^int)model)^ += 1
		ui.button(root, 42, "Bifröst", {radius = 6})
		ui.notify(root.ui)
	}
	@(private) t_park :: proc(app: ^App, p: ^Threaded_Probe) -> bool {
		sync.atomic_store(&p.hold, true)
		render_wake(app.render)
		return sync.sema_wait_with_timeout(&p.parked, RENDER_WAIT)
	}
	@(private) t_await :: proc(app: ^App, p: ^Threaded_Probe, w, h: u32) -> bool {
		st := time.tick_now()
		for time.tick_since(st) < RENDER_WAIT {
			if pump(app, test_view, nil, 0.01) != .SUCCESS do return false
			render_wake(app.render)
			lw, lh, pw, ph: c.int
			if !s.GetWindowSize(app.window, &lw, &lh) || !s.GetWindowSizeInPixels(app.window, &pw, &ph) do continue
			if u32(lw) == w && u32(lh) == h && sync.atomic_load(&p.extent) == t_extent(u32(pw), u32(ph)) && sync.atomic_load(&p.submitted) {
				return true
			}
		}
		return false
	}
	@(private) wsi_queue_present :: proc "system" (q: vk.Queue, i: ^vk.PresentInfoKHR) -> vk.Result {
		_ = wsi_present_real(q, i)
		return wsi_present_result
	}
	@(private) wsi_create_swapchain :: proc "system" (
		d: vk.Device, i: ^vk.SwapchainCreateInfoKHR, a: ^vk.AllocationCallbacks, sw: ^vk.SwapchainKHR,
	) -> vk.Result {
		sync.atomic_add(&wsi_creates, 1)
		return wsi_create_real(d, i, a, sw)
	}
	wsi_install :: proc(h: ^host.Host) -> vk.Device_VTable {
		table := h.vtable
		wsi_present_real, wsi_create_real = table.QueuePresentKHR, table.CreateSwapchainKHR
		table.QueuePresentKHR, table.CreateSwapchainKHR = wsi_queue_present, wsi_create_swapchain
		sync.atomic_store(&wsi_creates, 0)
		wsi_present_result = .SUBOPTIMAL_KHR
		return table
	}

	@(test)
	threaded_live_suite :: proc(t: ^testing.T) {
		opts := Options{title = "Bifröst threaded", width = 240, height = 160, hidden = true}
		count: int
		testing.expect(t, run_threaded(opts, test_view, &count) == .SUCCESS && count == 2)
		probe, app := Threaded_Probe{hold = true}, App{}
		if !testing.expect_value(t, open_threaded(&app, opts, t_hooks(&probe)), vk.Result.SUCCESS) do return
		defer close(&app)
		testing.expect(t, sync.sema_wait_with_timeout(&probe.parked, RENDER_WAIT))
		for _ in 0 ..< 10 do testing.expect(t, publish(&app, test_view) == .SUCCESS)
		testing.expect(t, sync.atomic_load(&probe.timeouts) == 0 && mailbox_pending(&app.render.mail))
		sync.sema_post(&probe.gate)
		lw, lh: c.int
		testing.expect(t, s.GetWindowSize(app.window, &lw, &lh))
		testing.expect(t, t_await(&app, &probe, u32(lw), u32(lh)))
		testing.expect(t, t_park(&app, &probe))
		calls: int
		testing.expect(t, publish(&app, t_animate, &calls) == .SUCCESS)
		for _ in 0 ..< 10 do testing.expect(t, pump(&app, t_animate, &calls, 0) == .SUCCESS)
		motion: s.Event
		motion.motion = {windowID = s.GetWindowID(app.window), x = 10, y = 10}
		motion.type = .MOUSE_MOTION
		testing.expect(t, s.PushEvent(&motion))
		testing.expect(t, pump(&app, t_animate, &calls, 0) == .SUCCESS)
		render_notify(app.render)
		testing.expect(t, pump(&app, t_animate, &calls, 0) == .SUCCESS && calls == 3)
		sync.sema_post(&probe.gate)
		done, n := false, 0
		wk := thread.create_and_start_with_data(&done, proc(d: rawptr) {
			time.sleep(50 * time.Millisecond)
			sync.atomic_store(cast(^bool)d, true)
			wake()
		})
		for !sync.atomic_load(&done) && n < 100 {
			if !testing.expect(t, pump(&app, test_view, nil, -1) == .SUCCESS) do break
			n += 1
		}
		thread.join(wk)
		thread.destroy(wk)
		testing.expect(t, sync.atomic_load(&done) && n < 100)
		testing.expect(t, t_park(&app, &probe))
		testing.expect(t, publish(&app, t_animate, &calls) == .SUCCESS)
		testing.expect(t, mailbox_pending(&app.render.mail) && app.ui.dirty)
		wait(&app, 0)
		watch: Watchdog
		rel := thread.create_and_start_with_data(&probe, proc(d: rawptr) {
			time.sleep(50 * time.Millisecond)
			sync.sema_post(&(cast(^Threaded_Probe)d).gate)
		})
		wd := thread.create_and_start_with_data(&watch, proc(d: rawptr) {
			w := cast(^Watchdog)d
			if !sync.sema_wait_with_timeout(&w.stop, RENDER_WAIT) {
				sync.atomic_store(&w.timed_out, 1)
				wake()
			}
		})
		before := calls
		for calls == before && sync.atomic_load(&watch.timed_out) == 0 {
			testing.expect(t, pump(&app, t_animate, &calls, -1) == .SUCCESS)
		}
		sync.sema_post(&watch.stop)
		thread.join(rel)
		thread.join(wd)
		thread.destroy(rel)
		thread.destroy(wd)
		testing.expect(t, sync.atomic_load(&watch.timed_out) == 0 && sync.atomic_load(&probe.timeouts) == 0)
		_ = s.SetWindowSize(app.window, 120, 80)
		testing.expect(t, calls > before && t_await(&app, &probe, 120, 80) && frame(&app, test_view) == .SUCCESS)
		close(&app)
		testing.expect_value(t, sync.atomic_load(&probe.closes), u64(1))
		if !testing.expect(t, s.InitSubSystem({.VIDEO})) do return
		defer s.QuitSubSystem({.VIDEO})
		win := s.CreateWindow("Bifröst WSI", 240, 160, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN})
		if !testing.expect(t, win != nil) do return
		h: host.Host
		defer { host.close_vulkan(&h); s.DestroyWindow(win) }
		vcount: u32
		exts := s.Vulkan_GetInstanceExtensions(&vcount)
		loader := rawptr(s.Vulkan_GetVkGetInstanceProcAddr())
		if !testing.expect_value(t, host.open_vulkan(&h, "Bifröst WSI", loader, exts[:vcount], win, sdl_surface), vk.Result.SUCCESS) do return
		table := wsi_install(&h)
		dst_wsi, dst := host.present_handles(&h), host.present_handles(&h)
		dst_wsi.api = &table
		for pass in 0 ..< 3 {
			probe = {}
			d := dst_wsi if pass == 0 else dst
			res := attach_threaded(&app, win, d, {}, nil, t_hooks(&probe))
			if !testing.expect_value(t, res, vk.Result.SUCCESS) do return
			testing.expect_value(t, publish(&app, test_view), vk.Result.SUCCESS)
			if pass == 0 {
				st := time.tick_now()
				for time.tick_since(st) < RENDER_WAIT && sync.atomic_load(&wsi_creates) < 2 {
					_ = pump(&app, test_view, nil, 0.01)
					render_wake(app.render)
				}
				testing.expect_value(t, sync.atomic_load(&wsi_creates), u64(2))
				_ = s.SetWindowSize(win, 200, 120)
				testing.expect(t, t_await(&app, &probe, 200, 120) && sync.atomic_load(&wsi_creates) <= 6)
			} else {
				testing.expect(t, s.GetWindowSize(win, &lw, &lh))
				testing.expect(t, t_await(&app, &probe, u32(lw), u32(lh)))
			}
			close(&app)
			testing.expect_value(t, h.vtable.DeviceWaitIdle(h.device), vk.Result.SUCCESS)
		}
		zero: App
		testing.expect_value(t, publish(nil, test_view), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, pump(&zero, test_view), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
}

when !#config(BIFROST_WSI, false) {
	@(test)
	headless_publish_oom_and_cleanup :: proc(t: ^testing.T) {
		prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
		app, r := App{}, Render{}
		if !testing.expect(t, mailbox_init(&r.mail, 1)) do return
		defer mailbox_destroy(&r.mail)
		drv := Driver{
			user = &app,
			size = proc(_: rawptr) -> (w, h: c.int, e: vk.Extent2D, ok: bool) { return },
			wait = proc(_: rawptr, _: f64) {},
			wake = proc() {},
		}
		app.window, app.driver, app.render, app.ui.dirty = cast(^s.Window)rawptr(&app), drv, &r, true
		p := mailbox_write(&r.mail)
		p.count, p.width, p.height, p.framebuffer = 3, 9, 9, {9, 9}
		calls: int
		testing.expect(t, publish(&app, headless_view, &calls) == .NOT_READY && !app.ui.dirty)
		testing.expect(t, sync.atomic_load(&r.wake_pending) && mailbox_acquire(&r.mail) && mailbox_read(&r.mail).count == 0)
		app.ui.dirty = true
		testing.expect(t, pump(&app, headless_view, &calls, 0) == .SUCCESS && mailbox_pending(&r.mail))
		r.failure = i32(vk.Result.ERROR_DEVICE_LOST)
		testing.expect(t, pump(&app, headless_view, &calls, 0) == .ERROR_DEVICE_LOST)
		testing.expect(t, publish(&app, headless_view, &calls) == .ERROR_DEVICE_LOST)
		r.failure = 0
		if !testing.expect(t, ui.init(&app.ui)) do return
		defer ui.destroy(&app.ui)
		app.driver.size = proc(_: rawptr) -> (w, h: c.int, e: vk.Extent2D, ok: bool) { return 100, 100, {100, 100}, true }
		want := scene.Quad{bounds = {1, 2, 3, 4}}
		seed := mailbox_write(&r.mail)
		seed.count, seed.storage[0] = 1, want
		mailbox_publish(&r.mail)
		sa, ma := app.ui.storage.allocator, r.mail.allocator
		app.ui.storage.allocator = runtime.nil_allocator()
		err1 := publish(&app, test_boxes)
		app.ui.storage.allocator, r.mail.allocator = sa, runtime.nil_allocator()
		err2 := publish(&app, test_boxes)
		r.mail.allocator = ma
		testing.expect(t, err1 == .ERROR_OUT_OF_HOST_MEMORY && err2 == .ERROR_OUT_OF_HOST_MEMORY)
		testing.expect(t, mailbox_acquire(&r.mail) && mailbox_read(&r.mail).storage[0] == want)
		Fail :: struct { backing: mem.Allocator, count, fail_at: int }
		tr: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tr, context.allocator)
		defer mem.tracking_allocator_destroy(&tr)
		fail := Fail{backing = mem.tracking_allocator(&tr)}
		context.allocator = {proc(
			d: rawptr, m: mem.Allocator_Mode, sz, al: int, old: rawptr, osz: int, loc := #caller_location,
		) -> ([]byte, mem.Allocator_Error) {
			fa := cast(^Fail)d
			if (m == .Alloc || m == .Alloc_Non_Zeroed) && sz > 0 {
				fa.count += 1
				if fa.count == fa.fail_at do return nil, .Out_Of_Memory
			}
			return fa.backing.procedure(fa.backing.data, m, sz, al, old, osz, loc)
		}, &fail}
		probe: ui.UI
		testing.expect(t, ui.init(&probe))
		ui.destroy(&probe)
		one := rawptr(uintptr(1))
		base, table := fail.count, vk.Device_VTable{}
		dst := present.Handles{
			instance = vk.Instance(one), physical = vk.PhysicalDevice(one), device = vk.Device(one),
			// Safe: attach failure closes the app, and success is closed below.
			queue = vk.Queue(one), surface = vk.SurfaceKHR(1), api = (^vk.Device_VTable)(rawptr(&table)), resolve = stale_resolve,
		}
		for i in 1 ..= 6 {
			fail.count, fail.fail_at = 0, base + i
			a: App
			res := attach_driver_threaded(&a, drv, dst)
			if res == .SUCCESS do close(&a)
			want_r := vk.Result.ERROR_OUT_OF_HOST_MEMORY if i < 6 else .ERROR_INITIALIZATION_FAILED
			testing.expect(t, res == want_r && len(tr.allocation_map) == 0)
		}
	}
}
