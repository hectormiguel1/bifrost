#+private file
package host

import "core:log"
import "core:mem"
import "core:sync"
import "core:testing"
import "vendor:glfw"
import vk "vendor:vulkan"

BIFROST_WSI :: #config(BIFROST_WSI, false)

vk_test_mu: sync.Mutex

Mock_Phys :: struct {
	handle:                vk.PhysicalDevice,
	kind:                  vk.PhysicalDeviceType,
	exts:                  []vk.ExtensionProperties,
	families:              []vk.QueueFamilyProperties,
	present:               []b32,
	exts_err, support_err: vk.Result,
}

mk: struct {
	inst_exts:                                        []vk.ExtensionProperties,
	devices:                                          []Mock_Phys,
	inst_flags:                                       vk.InstanceCreateFlags,
	inst_ext_count, dev_ext_count:                    u32,
	dev_exts:                                         [4]cstring,
	dev_chained, reject_chained:                      bool,
	feat_id, feat_wait, return_vtable_procs:          bool,
	enum_err, create_dev_res:                         vk.Result,
	queue:                                            vk.Queue,
	incomplete_inst, incomplete_phys, incomplete_dev: int,
	close_log:                                        [4]int,
	close_log_n:                                      int,
}

reset_mock :: proc() {
	mk = {enum_err = .SUCCESS, create_dev_res = .SUCCESS, queue = vk.Queue(rawptr(uintptr(0x200)))}
}
make_ext :: proc(name: string) -> (ext: vk.ExtensionProperties) {
	n := min(len(name), len(ext.extensionName) - 1)
	copy(ext.extensionName[:n], name[:n])
	return
}
mp :: proc(
	id: uintptr, kind: vk.PhysicalDeviceType, exts: []vk.ExtensionProperties,
	fams: []vk.QueueFamilyProperties = nil, present: []b32 = nil,
	exts_err: vk.Result = .SUCCESS, support_err: vk.Result = .SUCCESS,
) -> Mock_Phys {
	return {
		handle = vk.PhysicalDevice(rawptr(id)), kind = kind, exts = exts,
		families = fams, present = present, exts_err = exts_err, support_err = support_err,
	}
}
expect_no_leaks :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expect_value(t, len(tr.allocation_map), 0, loc = loc)
	testing.expect_value(t, len(tr.bad_free_array), 0, loc = loc)
}
expect_closes :: proc(t: ^testing.T, n: int, want: [4]int, loc := #caller_location) {
	testing.expect_value(t, mk.close_log_n, n, loc = loc)
	testing.expect_value(t, mk.close_log, want, loc = loc)
}
log_close :: proc "contextless" (v: int) {
	if mk.close_log_n < len(mk.close_log) {
		mk.close_log[mk.close_log_n] = v
		mk.close_log_n += 1
	}
}
find_phys :: proc "contextless" (dev: vk.PhysicalDevice) -> ^Mock_Phys {
	for &m in mk.devices {
		if m.handle == dev do return &m
	}
	return nil
}
enum_gate :: proc "contextless" (
	count: ^u32, out: rawptr, n: int, incomplete: ^int,
) -> (fill: bool, res: vk.Result) {
	if out == nil {
		count^ = u32(n)
		return false, .SUCCESS
	}
	if incomplete^ > 0 {
		incomplete^ -= 1
		count^ = min(count^, u32(n))
		return false, .INCOMPLETE
	}
	return true, .SUCCESS
}
fill_exts :: proc "contextless" (
	count: ^u32, out: [^]vk.ExtensionProperties, src: []vk.ExtensionProperties, incomplete: ^int,
) -> vk.Result {
	fill, res := enum_gate(count, out, len(src), incomplete)
	if !fill do return res
	n := min(int(count^), len(src))
	for i in 0 ..< n do out[i] = src[i]
	count^ = u32(n)
	return .SUCCESS
}
mock_enum_inst_exts :: proc "system" (_: cstring, count: ^u32, out: [^]vk.ExtensionProperties) -> vk.Result {
	return fill_exts(count, out, mk.inst_exts, &mk.incomplete_inst)
}
mock_create_inst :: proc "system" (
	info: ^vk.InstanceCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Instance,
) -> vk.Result {
	mk.inst_flags, mk.inst_ext_count = info.flags, info.enabledExtensionCount
	out^ = vk.Instance(rawptr(uintptr(0x50)))
	return .SUCCESS
}
mock_enum_phys :: proc "system" (_: vk.Instance, count: ^u32, out: [^]vk.PhysicalDevice) -> vk.Result {
	if mk.enum_err != .SUCCESS do return mk.enum_err
	fill, res := enum_gate(count, out, len(mk.devices), &mk.incomplete_phys)
	if !fill do return res
	n := min(int(count^), len(mk.devices))
	for i in 0 ..< n do out[i] = mk.devices[i].handle
	count^ = u32(n)
	return .SUCCESS
}
mock_get_phys_props :: proc "system" (dev: vk.PhysicalDevice, props: [^]vk.PhysicalDeviceProperties) {
	props[0] = {}
	if m := find_phys(dev); m != nil do props[0].deviceType = m.kind
}
mock_enum_dev_exts :: proc "system" (
	dev: vk.PhysicalDevice, _: cstring, count: ^u32, out: [^]vk.ExtensionProperties,
) -> vk.Result {
	m := find_phys(dev)
	if m == nil {
		count^ = 0
		return .SUCCESS
	}
	if m.exts_err != .SUCCESS do return m.exts_err
	return fill_exts(count, out, m.exts, &mk.incomplete_dev)
}
mock_get_qf_props :: proc "system" (dev: vk.PhysicalDevice, count: ^u32, out: [^]vk.QueueFamilyProperties) {
	m := find_phys(dev)
	if m == nil {
		count^ = 0
		return
	}
	if out == nil {
		count^ = u32(len(m.families))
		return
	}
	n := min(int(count^), len(m.families))
	for i in 0 ..< n do out[i] = m.families[i]
	count^ = u32(n)
}
mock_surface_support :: proc "system" (
	dev: vk.PhysicalDevice, family: u32, _: vk.SurfaceKHR, supported: ^b32,
) -> vk.Result {
	m := find_phys(dev)
	if m != nil && m.support_err != .SUCCESS do return m.support_err
	supported^ = m != nil && int(family) < len(m.present) && m.present[family]
	return .SUCCESS
}
mock_create_device :: proc "system" (
	_: vk.PhysicalDevice, info: ^vk.DeviceCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Device,
) -> vk.Result {
	mk.dev_exts, mk.dev_ext_count, mk.dev_chained = {}, info.enabledExtensionCount, info.pNext != nil
	for i in 0 ..< min(info.enabledExtensionCount, u32(len(mk.dev_exts))) {
		mk.dev_exts[i] = info.ppEnabledExtensionNames[i]
	}
	if mk.create_dev_res != .SUCCESS && (!mk.reject_chained || mk.dev_chained) {
		return mk.create_dev_res
	}
	out^ = vk.Device(rawptr(uintptr(0x100)))
	return .SUCCESS
}
mock_get_device_queue :: proc "system" (_: vk.Device, _: u32, _: u32, out: ^vk.Queue) {
	out^ = mk.queue
}
mock_features2 :: proc "system" (_: vk.PhysicalDevice, features: [^]vk.PhysicalDeviceFeatures2) {
	wait := (^vk.PhysicalDevicePresentWaitFeaturesKHR)(features[0].pNext)
	wait.presentWait = b32(mk.feat_wait)
	(^vk.PhysicalDevicePresentIdFeaturesKHR)(wait.pNext).presentId = b32(mk.feat_id)
}
fake_wait_idle :: proc "system" (_: vk.Device) -> vk.Result {
	log_close(1)
	return .SUCCESS
}
fake_destroy_device :: proc "system" (_: vk.Device, _: ^vk.AllocationCallbacks) { log_close(2) }
fake_destroy_surface :: proc "system" (_: vk.Instance, _: vk.SurfaceKHR, _: ^vk.AllocationCallbacks) {
	log_close(3)
}
fake_destroy_instance :: proc "system" (_: vk.Instance, _: ^vk.AllocationCallbacks) { log_close(4) }
fake_wait_for_present :: proc "system" (_: vk.Device, _: vk.SwapchainKHR, _: u64, _: u64) -> vk.Result {
	return .SUCCESS
}
mock_surface_ok :: proc(_: rawptr, _: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	out^ = vk.SurfaceKHR(9)
	return true
}
mock_bare_loader :: proc "system" (_: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
	no_exts :: proc "system" (_: cstring, count: ^u32, _: [^]vk.ExtensionProperties) -> vk.Result {
		count^ = 0
		return .SUCCESS
	}
	fail :: proc "system" (
		_: ^vk.InstanceCreateInfo, _: ^vk.AllocationCallbacks, _: ^vk.Instance,
	) -> vk.Result {
		return .ERROR_INCOMPATIBLE_DRIVER
	}
	switch name {
	case "vkEnumerateInstanceExtensionProperties": return vk.ProcVoidFunction(no_exts)
	case "vkCreateInstance":                       return vk.ProcVoidFunction(fail)
	}
	return nil
}
mock_get_device_proc_addr :: proc "system" (_: vk.Device, name: cstring) -> vk.ProcVoidFunction {
	if !mk.return_vtable_procs do return nil
	switch name {
	case "vkGetDeviceQueue": return vk.ProcVoidFunction(mock_get_device_queue)
	case "vkDestroyDevice":  return vk.ProcVoidFunction(fake_destroy_device)
	case "vkDeviceWaitIdle": return vk.ProcVoidFunction(fake_wait_idle)
	}
	return nil
}
mock_full_loader :: proc "system" (_: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
	switch name {
	case "vkEnumerateInstanceExtensionProperties":   return vk.ProcVoidFunction(mock_enum_inst_exts)
	case "vkCreateInstance":                         return vk.ProcVoidFunction(mock_create_inst)
	case "vkDestroyInstance":                        return vk.ProcVoidFunction(fake_destroy_instance)
	case "vkDestroySurfaceKHR":                      return vk.ProcVoidFunction(fake_destroy_surface)
	case "vkEnumeratePhysicalDevices":               return vk.ProcVoidFunction(mock_enum_phys)
	case "vkGetPhysicalDeviceProperties":            return vk.ProcVoidFunction(mock_get_phys_props)
	case "vkEnumerateDeviceExtensionProperties":     return vk.ProcVoidFunction(mock_enum_dev_exts)
	case "vkGetPhysicalDeviceQueueFamilyProperties": return vk.ProcVoidFunction(mock_get_qf_props)
	case "vkGetPhysicalDeviceSurfaceSupportKHR":     return vk.ProcVoidFunction(mock_surface_support)
	case "vkGetPhysicalDeviceFeatures2KHR":          return vk.ProcVoidFunction(mock_features2)
	case "vkCreateDevice":                           return vk.ProcVoidFunction(mock_create_device)
	case "vkGetDeviceProcAddr":                      return vk.ProcVoidFunction(mock_get_device_proc_addr)
	}
	return nil
}
with_mock_vk :: proc(t: ^testing.T, fn: proc(t: ^testing.T)) {
	sync.mutex_guard(&vk_test_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	s := [14]rawptr{
		rawptr(vk.GetInstanceProcAddr), rawptr(vk.EnumerateInstanceExtensionProperties),
		rawptr(vk.CreateInstance), rawptr(vk.DestroyInstance), rawptr(vk.DestroySurfaceKHR),
		rawptr(vk.EnumeratePhysicalDevices), rawptr(vk.GetPhysicalDeviceProperties),
		rawptr(vk.EnumerateDeviceExtensionProperties),
		rawptr(vk.GetPhysicalDeviceQueueFamilyProperties),
		rawptr(vk.GetPhysicalDeviceSurfaceSupportKHR),
		rawptr(vk.GetPhysicalDeviceFeatures2KHR), rawptr(vk.CreateDevice),
		rawptr(vk.DestroyDevice), rawptr(vk.GetDeviceProcAddr),
	}
	defer {
		vk.GetInstanceProcAddr = auto_cast s[0]
		vk.EnumerateInstanceExtensionProperties = auto_cast s[1]
		vk.CreateInstance, vk.DestroyInstance = auto_cast s[2], auto_cast s[3]
		vk.DestroySurfaceKHR, vk.EnumeratePhysicalDevices = auto_cast s[4], auto_cast s[5]
		vk.GetPhysicalDeviceProperties = auto_cast s[6]
		vk.EnumerateDeviceExtensionProperties = auto_cast s[7]
		vk.GetPhysicalDeviceQueueFamilyProperties = auto_cast s[8]
		vk.GetPhysicalDeviceSurfaceSupportKHR = auto_cast s[9]
		vk.GetPhysicalDeviceFeatures2KHR, vk.CreateDevice = auto_cast s[10], auto_cast s[11]
		vk.DestroyDevice, vk.GetDeviceProcAddr = auto_cast s[12], auto_cast s[13]
		reset_mock()
	}
	reset_mock()
	vk.EnumeratePhysicalDevices = mock_enum_phys
	vk.GetPhysicalDeviceProperties = mock_get_phys_props
	vk.EnumerateDeviceExtensionProperties = mock_enum_dev_exts
	vk.GetPhysicalDeviceQueueFamilyProperties = mock_get_qf_props
	vk.GetPhysicalDeviceSurfaceSupportKHR = mock_surface_support
	vk.GetPhysicalDeviceFeatures2KHR = mock_features2
	vk.CreateDevice, vk.GetDeviceProcAddr, vk.DestroyDevice =
		mock_create_device, mock_get_device_proc_addr, fake_destroy_device
	fn(t)
	expect_no_leaks(t, &tracker)
}
guard_probe_calls: int
guard_probe_surface :: proc(_: rawptr, _: vk.Instance, _: ^vk.SurfaceKHR) -> bool {
	guard_probe_calls += 1
	return false
}
use_bare_null_glfw :: proc() {
	glfw.InitHint(glfw.PLATFORM, glfw.PLATFORM_NULL)
	glfw.InitVulkanLoader(mock_bare_loader)
}
restore_glfw_platform :: proc() {
	glfw.InitVulkanLoader(nil)
	glfw.InitHint(glfw.PLATFORM, glfw.ANY_PLATFORM)
}

@(test)
args_live_close_glfw :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	sync.mutex_guard(&vk_test_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)
	h: Host
	testing.expect_value(t, open(nil, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	for bad in ([?][2]int{{0, 64}, {64, -1}}) {
		testing.expect_value(t, open(&h, "x", bad[0], bad[1], false), vk.Result.ERROR_INITIALIZATION_FAILED)
	}
	when size_of(int) == 8 {
		h.family = 7
		for bad in ([?][2]int{{0x80000000, 64}, {64, 0x80000000}}) {
			testing.expect_value(t, open(&h, "x", bad[0], bad[1], false), vk.Result.ERROR_INITIALIZATION_FAILED)
			testing.expect_value(t, h.family, u32(7))
		}
	}
	h.glfw_owned = true
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	h = {}
	close(nil)
	close(&h)
	expect_no_leaks(t, &tracker)
	reset_mock()
	guard_probe_calls = 0
	inst := vk.Instance(rawptr(uintptr(1)))
	h = Host{instance = inst, destroy_instance = fake_destroy_instance}
	res := open_vulkan(&h, "x", rawptr(uintptr(1)), nil, rawptr(uintptr(2)), guard_probe_surface)
	testing.expect(t, open(&h, "x", 64, 64, false) == .ERROR_INITIALIZATION_FAILED)
	testing.expect(t, res == .ERROR_INITIALIZATION_FAILED && h.instance == inst && guard_probe_calls == 0)
	h.window = glfw.WindowHandle(rawptr(uintptr(3)))
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	h.window = nil
	close(&h)
	expect_closes(t, 1, {4, 0, 0, 0})
	saved := vk.DestroyDevice
	defer { vk.DestroyDevice = saved }
	vk.DestroyDevice = fake_destroy_device
	reset_mock()
	h = Host{
		instance = vk.Instance(rawptr(uintptr(1))), surface = vk.SurfaceKHR(2),
		destroy_surface = fake_destroy_surface, destroy_instance = fake_destroy_instance,
		device = vk.Device(rawptr(uintptr(3))),
		vtable = {DeviceWaitIdle = fake_wait_idle, DestroyDevice = fake_destroy_device},
	}
	close(&h)
	expect_closes(t, 4, {1, 2, 3, 4})
	testing.expect(t, h == Host{})
	close(&h)
	testing.expect_value(t, mk.close_log_n, 4)
	reset_mock()
	h = Host{device = vk.Device(rawptr(uintptr(5)))}
	close(&h)
	expect_closes(t, 1, {2, 0, 0, 0})
	use_bare_null_glfw()
	defer restore_glfw_platform()
	testing.expect(t, acquire_glfw())
	glfw.DefaultWindowHints()
	glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
	glfw.WindowHint(glfw.VISIBLE, b32(false))
	h = Host{
		window = glfw.CreateWindow(64, 64, "x", nil, nil),
		instance = vk.Instance(rawptr(uintptr(1))),
		destroy_surface = fake_destroy_surface, destroy_instance = fake_destroy_instance, glfw_owned = true,
	}
	reset_mock()
	testing.expect_value(t, open_surface_device(&h), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
	expect_closes(t, 1, {4, 0, 0, 0})
	testing.expect(t, h == Host{} && glfw_refs == 0)
	release_glfw()
	release_glfw()
	testing.expect_value(t, glfw_refs, 0)
	glfw.InitHint(glfw.PLATFORM, glfw.PLATFORM_NULL)
	defer glfw.InitHint(glfw.PLATFORM, glfw.ANY_PLATFORM)
	if !testing.expect(t, bool(glfw.Init())) do return
	testing.expect(t, acquire_glfw())
	testing.expect(t, acquire_glfw())
	release_glfw()
	release_glfw()
	testing.expect(t, glfw_refs == 0 && glfw.GetPlatform() == glfw.PLATFORM_NULL)
	glfw.Terminate()
	testing.expect(t, acquire_glfw())
	testing.expect_value(t, glfw.GetPlatform(), glfw.PLATFORM_NULL)
	release_glfw()
	sg, sc, se := vk.GetInstanceProcAddr, vk.CreateInstance, vk.EnumerateInstanceExtensionProperties
	defer {
		vk.GetInstanceProcAddr, vk.CreateInstance, vk.EnumerateInstanceExtensionProperties = sg, sc, se
	}
	use_bare_null_glfw()
	h = {}
	for _ in 0 ..< 2 {
		testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
		testing.expect(t, h.window == nil && !h.glfw_owned && glfw_refs == 0)
	}
}

@(test)
mocked_host_paths :: proc(t: ^testing.T) {
	prev_log := context.logger; context.logger = log.nil_logger(); defer context.logger = prev_log
	with_mock_vk(t, proc(t: ^testing.T) {
		defer mk.inst_exts, mk.devices = nil, nil
		fams := []vk.QueueFamilyProperties{{queueFlags = {.GRAPHICS}, queueCount = 1}}
		pres := []b32{true}
		swap := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain")}
		kinds := [5]vk.PhysicalDeviceType{.OTHER, .CPU, .VIRTUAL_GPU, .INTEGRATED_GPU, .DISCRETE_GPU}
		rank: [5]Mock_Phys
		for k, i in kinds do rank[i] = mp(uintptr(i + 1), k, swap, fams, pres)
		mk.devices, mk.return_vtable_procs = rank[:], true
		win := rawptr(uintptr(0x99))
		h: Host
		mk.inst_exts = []vk.ExtensionProperties{make_ext("VK_KHR_surface")}
		for req in ([][]cstring{nil, {"VK_KHR_surface", "VK_EXT_metal_surface"}}) {
			r := open_vulkan(&h, "x", rawptr(mock_full_loader), req, win, mock_surface_ok)
			testing.expect_value(t, r, vk.Result.ERROR_EXTENSION_NOT_PRESENT)
		}
		mk.inst_exts = []vk.ExtensionProperties{make_ext("VK_KHR_surface"), make_ext("VK_KHR_win32_surface")}
		req := []cstring{"VK_KHR_surface", "VK_KHR_win32_surface", "VK_KHR_surface"}
		testing.expect_value(t, open_vulkan(&h, "x", rawptr(mock_full_loader), req, win, mock_surface_ok), .SUCCESS)
		testing.expect(t, mk.inst_ext_count == 2 && h.physical == rank[4].handle)
		close_vulkan(&h)
		mk.inst_exts = []vk.ExtensionProperties{
			make_ext("VK_KHR_surface"),
			make_ext(string(vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)),
			make_ext(string(vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME)),
		}
		mk.incomplete_inst, mk.incomplete_phys, mk.incomplete_dev = 1, 1, 1
		r := open_vulkan(&h, "x", rawptr(mock_full_loader), []cstring{"VK_KHR_surface"}, win, mock_surface_ok)
		testing.expect(t, r == .SUCCESS && .ENUMERATE_PORTABILITY_KHR in mk.inst_flags && h.props2_enabled)
		testing.expect(t, mk.incomplete_inst + mk.incomplete_phys + mk.incomplete_dev == 0)
		close_vulkan(&h)
		for len(mk.devices) > 0 {
			phys, _, _, _, pick := pick_physical_device(vk.Instance(rawptr(uintptr(1))), vk.SurfaceKHR(2), false)
			testing.expect(t, pick == .SUCCESS && phys == mk.devices[len(mk.devices) - 1].handle)
			mk.devices = mk.devices[:len(mk.devices) - 1]
		}
		inst, surf := vk.Instance(rawptr(uintptr(1))), vk.SurfaceKHR(2)
		exts_sw := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain")}
		exts_mv := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain"), make_ext("VK_KHR_portability_subset")}
		qf := []vk.QueueFamilyProperties{
			{queueFlags = {.TRANSFER}, queueCount = 1}, {queueFlags = {.GRAPHICS}, queueCount = 0},
			{queueFlags = {.GRAPHICS}, queueCount = 1}, {queueFlags = {.GRAPHICS, .COMPUTE}, queueCount = 1},
		}
		p3, p0 := []b32{true, true, false, true}, []b32{false, false, false, false}
		devs := []Mock_Phys{
			mp(10, .DISCRETE_GPU, []vk.ExtensionProperties{make_ext("VK_KHR_maintenance1")}),
			mp(11, .DISCRETE_GPU, exts_sw, qf, p0), mp(12, .INTEGRATED_GPU, exts_sw, qf, p3),
			mp(13, .DISCRETE_GPU, exts_mv, qf, p3),
		}
		mk.devices, mk.enum_err = nil, .ERROR_OUT_OF_HOST_MEMORY
		_, _, _, _, res := pick_physical_device(inst, surf, false)
		testing.expect_value(t, res, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
		mk.enum_err, mk.devices = .SUCCESS, devs
		g, fam, port, _, res2 := pick_physical_device(inst, surf, false)
		testing.expect(t, res2 == .SUCCESS && g == devs[3].handle && fam == 3 && port)
		good := devs[2]
		bad_e := mp(20, .DISCRETE_GPU, exts_sw, qf, p3, .ERROR_INITIALIZATION_FAILED)
		bad_s := mp(21, .DISCRETE_GPU, exts_sw, qf, p3, support_err = .ERROR_OUT_OF_DEVICE_MEMORY)
		mk.devices = []Mock_Phys{bad_e, good}
		g, fam, _, _, res = pick_physical_device(inst, surf, false)
		testing.expect(t, res == .SUCCESS && g == good.handle && fam == 3)
		mk.devices = []Mock_Phys{bad_e, bad_s}
		_, _, _, _, res = pick_physical_device(inst, surf, false)
		testing.expect_value(t, res, vk.Result.ERROR_INITIALIZATION_FAILED)
		vk.DestroyDevice = vk.ProcDestroyDevice(rawptr(uintptr(0xCAFE)))
		h = Host{physical = devs[3].handle, family = 3}
		Q := vk.Queue(rawptr(uintptr(0x200)))
		mk.return_vtable_procs, mk.queue, mk.create_dev_res = true, Q, .SUCCESS
		testing.expect_value(t, create_device(&h, true, false), vk.Result.SUCCESS)
		testing.expect(t, mk.dev_ext_count == 2 && h.vtable.DestroyDevice == fake_destroy_device)
		mk.queue = nil
		testing.expect_value(t, create_device(&h, false, false), vk.Result.ERROR_INITIALIZATION_FAILED)
		base := Host{
			instance = inst, surface = surf,
			destroy_surface = fake_destroy_surface, destroy_instance = fake_destroy_instance,
		}
		for c in ([?]struct{devs: []Mock_Phys, create, want: vk.Result, n: int, order: [4]int}{
			{nil, .SUCCESS, .ERROR_INCOMPATIBLE_DRIVER, 2, {3, 4, 0, 0}},
			{devs[2:3], .SUCCESS, .ERROR_INITIALIZATION_FAILED, 4, {1, 2, 3, 4}},
		}) {
			mk.devices, mk.create_dev_res, mk.queue = c.devs, c.create, nil
			mk.return_vtable_procs, mk.close_log, mk.close_log_n = true, {}, 0
			rolled := base
			testing.expect_value(t, open_device(&rolled), c.want)
			expect_closes(t, c.n, c.order)
			testing.expect(t, rolled == Host{})
		}
		dev := vk.PhysicalDevice(rawptr(uintptr(30)))
		mk.feat_id, mk.feat_wait = true, true
		testing.expect(t, supports_present_id_wait(dev))
		mk.feat_wait = false
		testing.expect(t, !supports_present_id_wait(dev))
		exts_pair := []vk.ExtensionProperties{
			make_ext("VK_KHR_swapchain"), make_ext(string(vk.KHR_PRESENT_ID_EXTENSION_NAME)),
			make_ext(string(vk.KHR_PRESENT_WAIT_EXTENSION_NAME)),
		}
		mk.devices = []Mock_Phys{mp(30, .DISCRETE_GPU, exts_pair, fams, pres)}
		mk.feat_wait = true
		_, _, _, pw, res3 := pick_physical_device(inst, surf, true)
		testing.expect(t, res3 == .SUCCESS && pw)
		_, _, _, pw2, _ := pick_physical_device(inst, surf, false)
		testing.expect(t, !pw2)
		mk.devices, mk.return_vtable_procs, mk.queue = nil, true, Q
		hh := Host{physical = dev}
		testing.expect_value(t, create_device(&hh, false, true), vk.Result.SUCCESS)
		testing.expect(t, hh.present_wait && mk.dev_chained)
		mk.reject_chained, mk.create_dev_res = true, .ERROR_FEATURE_NOT_PRESENT
		hh = Host{physical = dev}
		testing.expect_value(t, create_device(&hh, false, true), vk.Result.SUCCESS)
		testing.expect(t, !hh.present_wait && !mk.dev_chained)
		hh = Host{device = vk.Device(rawptr(uintptr(0x100))), present_wait = true}
		testing.expect(t, !present_handles(&hh).present_wait)
		hh.vtable.WaitForPresentKHR = fake_wait_for_present
		testing.expect(t, present_handles(&hh).present_wait)
	})
}

when BIFROST_WSI {
	@(test)
	glfw_acquire_release_refcount :: proc(t: ^testing.T) {
		sync.mutex_guard(&vk_test_mu)
		release_glfw()
		release_glfw()
		for c in ([?]struct{title: cstring, nest: bool}{
			{"bifrost-glfw-zero", false}, {"bifrost-glfw-nested", true},
		}) {
			testing.expect(t, acquire_glfw())
			if c.nest {
				testing.expect(t, acquire_glfw())
				release_glfw()
			}
			h: Host
			res := open(&h, c.title, 64, 64, visible = false)
			testing.expect_value(t, res, vk.Result.SUCCESS)
			if res == .SUCCESS do close(&h)
			release_glfw()
		}
		testing.expect(t, acquire_glfw())
		h: Host
		res := open(&h, "bifrost-glfw-order-a", 64, 64, visible = false)
		if testing.expect(t, res == .SUCCESS) {
			testing.expect(t, h.glfw_owned)
			close(&h)
		}
		release_glfw()
		res = open(&h, "bifrost-glfw-order-b", 64, 64, visible = false)
		if testing.expect(t, res == .SUCCESS) {
			testing.expect(t, acquire_glfw())
			release_glfw()
			close(&h)
		}
		testing.expect(t, acquire_glfw())
		release_glfw()
	}
	@(test)
	wsi_hidden_window_smoke :: proc(t: ^testing.T) {
		sync.mutex_guard(&vk_test_mu)
		tracker: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracker, context.allocator)
		defer mem.tracking_allocator_destroy(&tracker)
		context.allocator = mem.tracking_allocator(&tracker)
		h: Host
		res := open(&h, "bifrost-smoke", 64, 64, visible = false)
		testing.expect_value(t, res, vk.Result.SUCCESS)
		if res != .SUCCESS do return
		defer close(&h)
		ok := h.window != nil && h.instance != nil && h.device != nil && h.glfw_owned
		ok &&= h.vtable.CreateSwapchainKHR != nil
		testing.expect(t, ok)
		want := vk.ProcCreateSwapchainKHR(vk.GetInstanceProcAddr(h.instance, "vkCreateSwapchainKHR"))
		testing.expect_value(t, vk.CreateSwapchainKHR, want)
		expect_no_leaks(t, &tracker)
		h2: Host
		if open(&h2, nil, 32, 32, visible = false) == .SUCCESS do close(&h2)
		close(&h)
		testing.expect(t, h.window == nil && h.instance == nil)
		close(&h)
		expect_no_leaks(t, &tracker)
	}
}
