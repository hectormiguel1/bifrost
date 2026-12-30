package host

import "core:mem"
import "core:sync"
import "core:testing"
import "vendor:glfw"
import vk "vendor:vulkan"

BIFROST_WSI :: #config(BIFROST_WSI, false)

// Serializes tests that touch global vk.* procedure pointers or WSI state.
@(private = "file")
vk_test_mu: sync.Mutex

@(private = "file")
make_ext :: proc(name: string) -> (ext: vk.ExtensionProperties) {
	n := min(len(name), len(ext.extensionName) - 1)
	copy(ext.extensionName[:n], name[:n])
	return
}

@(private = "file")
expect_no_leaks :: proc(t: ^testing.T, tracker: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expect_value(t, len(tracker.allocation_map), 0, loc = loc)
	testing.expect_value(t, len(tracker.bad_free_array), 0, loc = loc)
}

@(private = "file")
use_bare_null_glfw :: proc() {
	glfw.InitHint(glfw.PLATFORM, glfw.PLATFORM_NULL)
	glfw.InitVulkanLoader(mock_bare_loader)
}

@(private = "file")
restore_glfw_platform :: proc() {
	glfw.InitVulkanLoader(nil)
	glfw.InitHint(glfw.PLATFORM, glfw.ANY_PLATFORM)
}

@(private = "file")
reset_close_log :: proc() {
	close_log = {}
	close_log_n = 0
}

@(private = "file")
expect_closes :: proc(t: ^testing.T, n: int, want: [4]int, loc := #caller_location) {
	testing.expect_value(t, close_log_n, n, loc = loc)
	testing.expect_value(t, close_log, want, loc = loc)
}

@(test)
open_rejects_invalid_args :: proc(t: ^testing.T) {
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)

	h: Host
	testing.expect_value(t, open(nil, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open(&h, "x", 0, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open(&h, "x", 64, -1, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	// A refused open must not touch h; a rolled back one would zero it.
	h.family = 7
	when size_of(int) == 8 {
		testing.expect_value(t, open(&h, "x", 0x80000000, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, h.family, u32(7))
		testing.expect_value(t, open(&h, "x", 64, 0x80000000, false), vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, h.family, u32(7))
	}
	// Reopening a live host is refused.
	h.glfw_owned = true
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect(t, h.glfw_owned)
	testing.expect_value(t, h.family, u32(7))
	h = {} // no real GLFW ref to release
	close(nil)
	close(&h)
	expect_no_leaks(t, &tracker)
}

@(private = "file")
guard_probe_calls: int

@(private = "file")
guard_probe_surface :: proc(window: rawptr, instance: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	guard_probe_calls += 1
	return false
}

// A live Vulkan instance or GLFW window refuses both openers before any reset or surface step.
@(test)
live_host_refused_and_intact :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	reset_close_log()
	guard_probe_calls = 0
	inst := vk.Instance(rawptr(uintptr(1)))
	h := Host{instance = inst, destroy_instance = fake_destroy_instance}

	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, open_vulkan(&h, "x", rawptr(uintptr(1)), nil, rawptr(uintptr(2)), guard_probe_surface), vk.Result.ERROR_INITIALIZATION_FAILED)
	testing.expect_value(t, h.instance, inst)
	testing.expect_value(t, guard_probe_calls, 0)
	testing.expect_value(t, close_log_n, 0)

	// The window check runs before GLFW is touched. Clear the fake handle before cleanup.
	h.window = glfw.WindowHandle(rawptr(uintptr(3)))
	testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_INITIALIZATION_FAILED)
	h.window = nil
	testing.expect_value(t, h.instance, inst)

	// The host kept its instance, so close runs one teardown.
	close(&h)
	expect_closes(t, 1, {4, 0, 0, 0})
	testing.expect(t, h == Host{})
}

@(private = "file")
mock_inst_exts: []vk.ExtensionProperties
@(private = "file")
mock_last_inst_flags: vk.InstanceCreateFlags
@(private = "file")
mock_last_inst_ext_count: u32
@(private = "file")
mock_incomplete_inst, mock_incomplete_phys, mock_incomplete_dev: int

@(private = "file")
mock_enum_inst_exts :: proc "system" (_: cstring, count: ^u32, out: [^]vk.ExtensionProperties) -> vk.Result {
	if out == nil {
		count^ = u32(len(mock_inst_exts))
		return .SUCCESS
	}
	if mock_incomplete_inst > 0 {
		mock_incomplete_inst -= 1
		count^ = min(count^, u32(len(mock_inst_exts)))
		return .INCOMPLETE
	}
	n := min(int(count^), len(mock_inst_exts))
	for i in 0 ..< n do out[i] = mock_inst_exts[i]
	count^ = u32(n)
	return .SUCCESS
}

@(private = "file")
mock_create_inst_ok :: proc "system" (info: ^vk.InstanceCreateInfo, _: ^vk.AllocationCallbacks, out: ^vk.Instance) -> vk.Result {
	mock_last_inst_flags = info.flags
	mock_last_inst_ext_count = info.enabledExtensionCount
	out^ = vk.Instance(rawptr(uintptr(0x50)))
	return .SUCCESS
}

@(private = "file")
mock_full_loader :: proc "system" (_: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
	switch name {
	case "vkEnumerateInstanceExtensionProperties": return vk.ProcVoidFunction(mock_enum_inst_exts)
	case "vkCreateInstance":                       return vk.ProcVoidFunction(mock_create_inst_ok)
	case "vkDestroyInstance":                      return vk.ProcVoidFunction(fake_destroy_instance)
	case "vkDestroySurfaceKHR":                    return vk.ProcVoidFunction(fake_destroy_surface)
	case "vkEnumeratePhysicalDevices":             return vk.ProcVoidFunction(mock_enum_phys)
	case "vkGetPhysicalDeviceProperties":          return vk.ProcVoidFunction(mock_get_phys_props)
	case "vkEnumerateDeviceExtensionProperties":   return vk.ProcVoidFunction(mock_enum_dev_exts)
	case "vkGetPhysicalDeviceQueueFamilyProperties": return vk.ProcVoidFunction(mock_get_qf_props)
	case "vkGetPhysicalDeviceSurfaceSupportKHR":   return vk.ProcVoidFunction(mock_surface_support)
	case "vkGetPhysicalDeviceFeatures2KHR":        return vk.ProcVoidFunction(mock_features2)
	case "vkCreateDevice":                         return vk.ProcVoidFunction(mock_create_device)
	case "vkGetDeviceProcAddr":                    return vk.ProcVoidFunction(mock_get_device_proc_addr)
	}
	return nil
}

@(private = "file")
mock_surface_ok :: proc(_: rawptr, _: vk.Instance, out: ^vk.SurfaceKHR) -> bool {
	out^ = vk.SurfaceKHR(9)
	return true
}

@(test)
open_vulkan_extensions_ranking_and_incomplete_retry :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)

	saved_gipa := vk.GetInstanceProcAddr
	saved_enum_inst := vk.EnumerateInstanceExtensionProperties
	saved_create_inst := vk.CreateInstance
	saved_destroy_inst := vk.DestroyInstance
	saved_destroy_surf := vk.DestroySurfaceKHR
	saved_enum_phys := vk.EnumeratePhysicalDevices
	saved_props := vk.GetPhysicalDeviceProperties
	saved_dev_exts := vk.EnumerateDeviceExtensionProperties
	saved_qf := vk.GetPhysicalDeviceQueueFamilyProperties
	saved_surf := vk.GetPhysicalDeviceSurfaceSupportKHR
	saved_feat2 := vk.GetPhysicalDeviceFeatures2KHR
	saved_create_dev := vk.CreateDevice
	saved_destroy_dev := vk.DestroyDevice
	saved_gdpa := vk.GetDeviceProcAddr
	defer {
		vk.GetInstanceProcAddr = saved_gipa
		vk.EnumerateInstanceExtensionProperties = saved_enum_inst
		vk.CreateInstance = saved_create_inst
		vk.DestroyInstance = saved_destroy_inst
		vk.DestroySurfaceKHR = saved_destroy_surf
		vk.EnumeratePhysicalDevices = saved_enum_phys
		vk.GetPhysicalDeviceProperties = saved_props
		vk.EnumerateDeviceExtensionProperties = saved_dev_exts
		vk.GetPhysicalDeviceQueueFamilyProperties = saved_qf
		vk.GetPhysicalDeviceSurfaceSupportKHR = saved_surf
		vk.GetPhysicalDeviceFeatures2KHR = saved_feat2
		vk.CreateDevice = saved_create_dev
		vk.DestroyDevice = saved_destroy_dev
		vk.GetDeviceProcAddr = saved_gdpa
		mock_inst_exts = nil
		mock_devices = nil
		mock_incomplete_inst, mock_incomplete_phys, mock_incomplete_dev = 0, 0, 0
		mock_return_vtable_procs = false
	}

	fams := []vk.QueueFamilyProperties{{queueFlags = {.GRAPHICS}, queueCount = 1}}
	pres := []b32{true}
	exts_swap := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain")}
	mock_devices = []Mock_Phys{
		{handle = vk.PhysicalDevice(rawptr(uintptr(1))), kind = .OTHER, exts = exts_swap, families = fams, present = pres},
		{handle = vk.PhysicalDevice(rawptr(uintptr(2))), kind = .CPU, exts = exts_swap, families = fams, present = pres},
		{handle = vk.PhysicalDevice(rawptr(uintptr(3))), kind = .VIRTUAL_GPU, exts = exts_swap, families = fams, present = pres},
		{handle = vk.PhysicalDevice(rawptr(uintptr(4))), kind = .INTEGRATED_GPU, exts = exts_swap, families = fams, present = pres},
		{handle = vk.PhysicalDevice(rawptr(uintptr(5))), kind = .DISCRETE_GPU, exts = exts_swap, families = fams, present = pres},
	}
	mock_return_vtable_procs = true
	mock_queue_handle = vk.Queue(rawptr(uintptr(0x200)))
	win := rawptr(uintptr(0x99))

	// Empty or missing required extension fails cleanly.
	mock_inst_exts = []vk.ExtensionProperties{make_ext("VK_KHR_surface")}
	h: Host
	testing.expect_value(t, open_vulkan(&h, "x", rawptr(mock_full_loader), nil, win, mock_surface_ok), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
	testing.expect_value(t, open_vulkan(&h, "x", rawptr(mock_full_loader), []cstring{"VK_KHR_surface", "VK_EXT_metal_surface"}, win, mock_surface_ok), vk.Result.ERROR_EXTENSION_NOT_PRESENT)

	// Deduplicates required extensions and omits portability flag when absent.
	mock_inst_exts = []vk.ExtensionProperties{make_ext("VK_KHR_surface"), make_ext("VK_KHR_win32_surface")}
	req_dup := []cstring{"VK_KHR_surface", "VK_KHR_win32_surface", "VK_KHR_surface"}
	testing.expect_value(t, open_vulkan(&h, "x", rawptr(mock_full_loader), req_dup, win, mock_surface_ok), vk.Result.SUCCESS)
	testing.expect_value(t, mock_last_inst_ext_count, u32(2))
	testing.expect_value(t, mock_last_inst_flags, vk.InstanceCreateFlags{})
	testing.expect_value(t, h.physical, mock_devices[4].handle)
	close_vulkan(&h)

	// Enables portability + properties2, and retries VK_INCOMPLETE across all three enumerate calls without leaks.
	mock_inst_exts = []vk.ExtensionProperties{
		make_ext("VK_KHR_surface"),
		make_ext(string(vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)),
		make_ext(string(vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME)),
	}
	mock_incomplete_inst, mock_incomplete_phys, mock_incomplete_dev = 1, 1, 1
	testing.expect_value(t, open_vulkan(&h, "x", rawptr(mock_full_loader), []cstring{"VK_KHR_surface"}, win, mock_surface_ok), vk.Result.SUCCESS)
	testing.expect_value(t, mock_incomplete_inst, 0)
	testing.expect_value(t, mock_incomplete_phys, 0)
	testing.expect_value(t, mock_incomplete_dev, 0)
	testing.expect(t, .ENUMERATE_PORTABILITY_KHR in mock_last_inst_flags)
	testing.expect(t, h.props2_enabled)
	testing.expect_value(t, mock_last_inst_ext_count, u32(3))
	close_vulkan(&h)

	// Ranking order across all five device kinds.
	for len(mock_devices) > 0 {
		phys, _, _, _, res := pick_physical_device(vk.Instance(rawptr(uintptr(1))), vk.SurfaceKHR(2), false)
		testing.expect_value(t, res, vk.Result.SUCCESS)
		testing.expect_value(t, phys, mock_devices[len(mock_devices) - 1].handle)
		mock_devices = mock_devices[:len(mock_devices) - 1]
	}
	expect_no_leaks(t, &tracker)
}

// Mock Vulkan state for deterministic physical device selection, device creation, and teardown tests.
@(private = "file")
Mock_Phys :: struct {
	handle:      vk.PhysicalDevice,
	kind:        vk.PhysicalDeviceType,
	exts:        []vk.ExtensionProperties,
	families:    []vk.QueueFamilyProperties,
	present:     []b32,
	exts_err:    vk.Result,
	support_err: vk.Result,
}

@(private = "file")
mock_devices: []Mock_Phys
@(private = "file")
mock_enum_err: vk.Result
@(private = "file")
mock_create_dev_res: vk.Result
@(private = "file")
mock_last_dev_exts: [4]cstring
@(private = "file")
mock_last_dev_ext_count: u32
@(private = "file")
mock_last_dev_chained: bool
// When set, CreateDevice fails only for a chained pNext, so the retry without the present pair can succeed.
@(private = "file")
mock_reject_chained: bool
@(private = "file")
mock_feat_id: bool
@(private = "file")
mock_feat_wait: bool
@(private = "file")
mock_queue_handle: vk.Queue
@(private = "file")
mock_return_vtable_procs: bool
@(private = "file")
close_log: [4]int
@(private = "file")
close_log_n: int

@(private = "file")
find_mock_phys :: proc "contextless" (dev: vk.PhysicalDevice) -> ^Mock_Phys {
	for &m in mock_devices {
		if m.handle == dev {
			return &m
		}
	}
	return nil
}

@(private = "file")
mock_enum_phys :: proc "system" (
	instance: vk.Instance,
	count: ^u32,
	out: [^]vk.PhysicalDevice,
) -> vk.Result {
	if mock_enum_err != .SUCCESS {
		return mock_enum_err
	}
	if out == nil {
		count^ = u32(len(mock_devices))
		return .SUCCESS
	}
	if mock_incomplete_phys > 0 {
		mock_incomplete_phys -= 1
		count^ = min(count^, u32(len(mock_devices)))
		return .INCOMPLETE
	}
	n := min(int(count^), len(mock_devices))
	for i in 0 ..< n {
		out[i] = mock_devices[i].handle
	}
	count^ = u32(n)
	return .SUCCESS
}

@(private = "file")
mock_get_phys_props :: proc "system" (dev: vk.PhysicalDevice, props: [^]vk.PhysicalDeviceProperties) {
	props[0] = {}
	if m := find_mock_phys(dev); m != nil {
		props[0].deviceType = m.kind
	}
}

@(private = "file")
mock_enum_dev_exts :: proc "system" (
	dev: vk.PhysicalDevice,
	layer: cstring,
	count: ^u32,
	out: [^]vk.ExtensionProperties,
) -> vk.Result {
	m := find_mock_phys(dev)
	if m == nil {
		count^ = 0
		return .SUCCESS
	}
	if m.exts_err != .SUCCESS {
		return m.exts_err
	}
	if out == nil {
		count^ = u32(len(m.exts))
		return .SUCCESS
	}
	if mock_incomplete_dev > 0 {
		mock_incomplete_dev -= 1
		count^ = min(count^, u32(len(m.exts)))
		return .INCOMPLETE
	}
	n := min(int(count^), len(m.exts))
	for i in 0 ..< n {
		out[i] = m.exts[i]
	}
	count^ = u32(n)
	return .SUCCESS
}

@(private = "file")
mock_get_qf_props :: proc "system" (
	dev: vk.PhysicalDevice,
	count: ^u32,
	out: [^]vk.QueueFamilyProperties,
) {
	m := find_mock_phys(dev)
	if m == nil {
		count^ = 0
		return
	}
	if out == nil {
		count^ = u32(len(m.families))
		return
	}
	n := min(int(count^), len(m.families))
	for i in 0 ..< n {
		out[i] = m.families[i]
	}
	count^ = u32(n)
}

@(private = "file")
mock_surface_support :: proc "system" (
	dev: vk.PhysicalDevice,
	family: u32,
	surface: vk.SurfaceKHR,
	supported: ^b32,
) -> vk.Result {
	m := find_mock_phys(dev)
	if m != nil && m.support_err != .SUCCESS {
		return m.support_err
	}
	if m != nil && int(family) < len(m.present) {
		supported^ = m.present[family]
	} else {
		supported^ = false
	}
	return .SUCCESS
}

@(private = "file")
mock_create_device :: proc "system" (
	phys: vk.PhysicalDevice,
	info: ^vk.DeviceCreateInfo,
	allocator: ^vk.AllocationCallbacks,
	out: ^vk.Device,
) -> vk.Result {
	mock_last_dev_exts = {}
	mock_last_dev_ext_count = info.enabledExtensionCount
	mock_last_dev_chained = info.pNext != nil
	for i in 0 ..< min(info.enabledExtensionCount, u32(len(mock_last_dev_exts))) {
		mock_last_dev_exts[i] = info.ppEnabledExtensionNames[i]
	}
	if mock_create_dev_res != .SUCCESS && (!mock_reject_chained || mock_last_dev_chained) {
		return mock_create_dev_res
	}
	out^ = vk.Device(rawptr(uintptr(0x100)))
	return .SUCCESS
}

@(private = "file")
mock_get_device_queue :: proc "system" (device: vk.Device, family, index: u32, out: ^vk.Queue) {
	out^ = mock_queue_handle
}

// Writes the present feature bits the test sets, walking the chain the host builds: features2 -> wait -> id.
@(private = "file")
mock_features2 :: proc "system" (dev: vk.PhysicalDevice, features: [^]vk.PhysicalDeviceFeatures2) {
	wait := (^vk.PhysicalDevicePresentWaitFeaturesKHR)(features[0].pNext)
	wait.presentWait = b32(mock_feat_wait)
	id := (^vk.PhysicalDevicePresentIdFeaturesKHR)(wait.pNext)
	id.presentId = b32(mock_feat_id)
}

@(private = "file")
fake_wait_for_present :: proc "system" (device: vk.Device, swapchain: vk.SwapchainKHR, present_id: u64, timeout: u64) -> vk.Result {
	return .SUCCESS
}

@(private = "file")
fake_wait_idle :: proc "system" (device: vk.Device) -> vk.Result {
	if close_log_n < len(close_log) {
		close_log[close_log_n] = 1
		close_log_n += 1
	}
	return .SUCCESS
}

@(private = "file")
fake_destroy_device :: proc "system" (device: vk.Device, allocator: ^vk.AllocationCallbacks) {
	if close_log_n < len(close_log) {
		close_log[close_log_n] = 2
		close_log_n += 1
	}
}

@(private = "file")
fake_destroy_surface :: proc "system" (
	instance: vk.Instance,
	surface: vk.SurfaceKHR,
	allocator: ^vk.AllocationCallbacks,
) {
	if close_log_n < len(close_log) {
		close_log[close_log_n] = 3
		close_log_n += 1
	}
}

@(private = "file")
fake_destroy_instance :: proc "system" (instance: vk.Instance, allocator: ^vk.AllocationCallbacks) {
	if close_log_n < len(close_log) {
		close_log[close_log_n] = 4
		close_log_n += 1
	}
}

@(private = "file")
mock_get_device_proc_addr :: proc "system" (device: vk.Device, name: cstring) -> vk.ProcVoidFunction {
	if !mock_return_vtable_procs {
		return nil
	}
	switch name {
	case "vkGetDeviceQueue": return vk.ProcVoidFunction(mock_get_device_queue)
	case "vkDestroyDevice":  return vk.ProcVoidFunction(fake_destroy_device)
	case "vkDeviceWaitIdle": return vk.ProcVoidFunction(fake_wait_idle)
	}
	return nil
}

@(private = "file")
mock_no_instance_exts :: proc "system" (layer: cstring, count: ^u32, out: [^]vk.ExtensionProperties) -> vk.Result {
	count^ = 0
	return .SUCCESS
}

@(private = "file")
mock_create_instance :: proc "system" (info: ^vk.InstanceCreateInfo, allocator: ^vk.AllocationCallbacks, out: ^vk.Instance) -> vk.Result {
	return .ERROR_INCOMPATIBLE_DRIVER
}

// Loader without any instance extension: open creates its window, then fails.
@(private = "file")
mock_bare_loader :: proc "system" (instance: vk.Instance, name: cstring) -> vk.ProcVoidFunction {
	switch name {
	case "vkEnumerateInstanceExtensionProperties": return vk.ProcVoidFunction(mock_no_instance_exts)
	case "vkCreateInstance":                       return vk.ProcVoidFunction(mock_create_instance)
	}
	return nil
}

@(private)
with_mock_device :: proc(t: ^testing.T, check: proc(^testing.T)) {
	sync.mutex_guard(&vk_test_mu)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	context.allocator = mem.tracking_allocator(&tracker)

	saved_enum_phys := vk.EnumeratePhysicalDevices
	saved_props := vk.GetPhysicalDeviceProperties
	saved_dev_exts := vk.EnumerateDeviceExtensionProperties
	saved_qf := vk.GetPhysicalDeviceQueueFamilyProperties
	saved_surf := vk.GetPhysicalDeviceSurfaceSupportKHR
	saved_features2 := vk.GetPhysicalDeviceFeatures2KHR
	saved_create_dev := vk.CreateDevice
	saved_destroy_dev := vk.DestroyDevice
	saved_gdpa := vk.GetDeviceProcAddr
	saved_global_destroy_dev := vk.DestroyDevice
	defer {
		vk.EnumeratePhysicalDevices = saved_enum_phys
		vk.GetPhysicalDeviceProperties = saved_props
		vk.EnumerateDeviceExtensionProperties = saved_dev_exts
		vk.GetPhysicalDeviceQueueFamilyProperties = saved_qf
		vk.GetPhysicalDeviceSurfaceSupportKHR = saved_surf
		vk.GetPhysicalDeviceFeatures2KHR = saved_features2
		vk.CreateDevice = saved_create_dev
		vk.DestroyDevice = saved_destroy_dev
		vk.GetDeviceProcAddr = saved_gdpa
		vk.DestroyDevice = saved_global_destroy_dev
		mock_devices = nil
		mock_enum_err = .SUCCESS
		mock_create_dev_res = .SUCCESS
		mock_reject_chained = false
		mock_return_vtable_procs = false
	}
	vk.EnumeratePhysicalDevices = mock_enum_phys
	vk.GetPhysicalDeviceProperties = mock_get_phys_props
	vk.EnumerateDeviceExtensionProperties = mock_enum_dev_exts
	vk.GetPhysicalDeviceQueueFamilyProperties = mock_get_qf_props
	vk.GetPhysicalDeviceSurfaceSupportKHR = mock_surface_support
	vk.GetPhysicalDeviceFeatures2KHR = mock_features2
	vk.CreateDevice = mock_create_device
	vk.GetDeviceProcAddr = mock_get_device_proc_addr
	vk.DestroyDevice = fake_destroy_device

	check(t)
	expect_no_leaks(t, &tracker)
}

@(test)
physical_device_and_device_creation_mocked :: proc(t: ^testing.T) {
	with_mock_device(t, check_device_creation)
}

@(private)
check_device_creation :: proc(t: ^testing.T) {
	sentinel_destroy := vk.ProcDestroyDevice(rawptr(uintptr(0xCAFE)))
	vk.DestroyDevice = sentinel_destroy

	inst := vk.Instance(rawptr(uintptr(1)))
	surf := vk.SurfaceKHR(2)

	// Zero devices -> ERROR_INCOMPATIBLE_DRIVER.
	mock_devices = nil
	mock_enum_err = .SUCCESS
	_, _, _, _, res := pick_physical_device(inst, surf, false)
	testing.expect_value(t, res, vk.Result.ERROR_INCOMPATIBLE_DRIVER)

	// Enumerate error propagates.
	mock_enum_err = .ERROR_OUT_OF_HOST_MEMORY
	_, _, _, _, res = pick_physical_device(inst, surf, false)
	testing.expect_value(t, res, vk.Result.ERROR_OUT_OF_HOST_MEMORY)
	mock_enum_err = .SUCCESS

	// Multi-GPU selection: skips no-swapchain and non-present devices; prefers discrete MoltenVK portability device.
	exts_no_swap := []vk.ExtensionProperties{make_ext("VK_KHR_maintenance1")}
	exts_swap := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain")}
	exts_mvk := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain"), make_ext("VK_KHR_portability_subset")}
	fams_mixed := []vk.QueueFamilyProperties {
		{queueFlags = {.TRANSFER}, queueCount = 1},
		{queueFlags = {.GRAPHICS}, queueCount = 0},
		{queueFlags = {.GRAPHICS}, queueCount = 1},
		{queueFlags = {.GRAPHICS, .COMPUTE}, queueCount = 1},
	}
	present_idx3 := []b32{true, true, false, true}
	present_none := []b32{false, false, false, false}

	devs := []Mock_Phys {
		{handle = vk.PhysicalDevice(rawptr(uintptr(10))), kind = .DISCRETE_GPU, exts = exts_no_swap},
		{handle = vk.PhysicalDevice(rawptr(uintptr(11))), kind = .DISCRETE_GPU, exts = exts_swap, families = fams_mixed, present = present_none},
		{handle = vk.PhysicalDevice(rawptr(uintptr(12))), kind = .INTEGRATED_GPU, exts = exts_swap, families = fams_mixed, present = present_idx3},
		{handle = vk.PhysicalDevice(rawptr(uintptr(13))), kind = .DISCRETE_GPU, exts = exts_mvk, families = fams_mixed, present = present_idx3},
	}
	mock_devices = devs
	phys, fam, needs_port, _, pick_res := pick_physical_device(inst, surf, false)
	testing.expect_value(t, pick_res, vk.Result.SUCCESS)
	testing.expect_value(t, phys, devs[3].handle)
	testing.expect_value(t, fam, u32(3))
	testing.expect(t, needs_port)

	// Ineligible-only devices -> ERROR_INCOMPATIBLE_DRIVER.
	mock_devices = devs[:2]
	_, _, _, _, res = pick_physical_device(inst, surf, false)
	testing.expect_value(t, res, vk.Result.ERROR_INCOMPATIBLE_DRIVER)

	// A failing adapter is skipped wherever it is listed; without a usable one its error is returned.
	{
		good := devs[2]
		bad_exts := Mock_Phys{handle = vk.PhysicalDevice(rawptr(uintptr(20))), kind = .DISCRETE_GPU, exts = exts_swap, families = fams_mixed, present = present_idx3, exts_err = .ERROR_INITIALIZATION_FAILED}
		bad_support := Mock_Phys{handle = vk.PhysicalDevice(rawptr(uintptr(21))), kind = .DISCRETE_GPU, exts = exts_swap, families = fams_mixed, present = present_idx3, support_err = .ERROR_OUT_OF_DEVICE_MEMORY}
		for list in ([][]Mock_Phys{{good, bad_exts}, {bad_exts, good}, {good, bad_support}, {bad_support, good}}) {
			mock_devices = list
			got, got_fam, _, _, got_res := pick_physical_device(inst, surf, false)
			testing.expect_value(t, got_res, vk.Result.SUCCESS)
			testing.expect_value(t, got, good.handle)
			testing.expect_value(t, got_fam, u32(3))
		}

		// Bad-only lists return the first error.
		mock_devices = []Mock_Phys{bad_exts, bad_support}
		got, _, _, _, got_res := pick_physical_device(inst, surf, false)
		testing.expect_value(t, got_res, vk.Result.ERROR_INITIALIZATION_FAILED)
		testing.expect_value(t, got, vk.PhysicalDevice(nil))

		// First error wins; an ineligible device does not hide it.
		mock_devices = []Mock_Phys{devs[0], bad_support, bad_exts}
		got, _, _, _, got_res = pick_physical_device(inst, surf, false)
		testing.expect_value(t, got_res, vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
		testing.expect_value(t, got, vk.PhysicalDevice(nil))
	}

	// Best rank wins even when listed first; equal ranks keep the first.
	{
		discrete := devs[3] // portability subset
		other := Mock_Phys{handle = vk.PhysicalDevice(rawptr(uintptr(14))), kind = .DISCRETE_GPU, exts = exts_swap, families = fams_mixed, present = present_idx3}
		for list in ([][]Mock_Phys{{discrete, devs[2]}, {discrete, other}}) {
			mock_devices = list
			got, _, got_port, _, got_res := pick_physical_device(inst, surf, false)
			testing.expect_value(t, got_res, vk.Result.SUCCESS)
			testing.expect_value(t, got, discrete.handle)
			testing.expect(t, got_port)
		}
	}

	// create_device enables VK_KHR_swapchain + VK_KHR_portability_subset, loads vtable, leaves global vk.DestroyDevice untouched.
	h := Host{physical = phys, family = fam}
	mock_create_dev_res = .SUCCESS
	mock_return_vtable_procs = true
	mock_queue_handle = vk.Queue(rawptr(uintptr(0x200)))
	dev_res := create_device(&h, true, false)
	testing.expect_value(t, dev_res, vk.Result.SUCCESS)
	testing.expect_value(t, mock_last_dev_ext_count, u32(2))
	testing.expect_value(t, mock_last_dev_exts[0], vk.KHR_SWAPCHAIN_EXTENSION_NAME)
	testing.expect_value(t, mock_last_dev_exts[1], vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME)
	testing.expect_value(t, h.queue, mock_queue_handle)
	testing.expect_value(t, h.vtable.DestroyDevice, fake_destroy_device)
	testing.expect_value(t, vk.DestroyDevice, sentinel_destroy)

	// create_device failure paths: CreateDevice error, missing vtable procs, nil queue.
	mock_create_dev_res = .ERROR_FEATURE_NOT_PRESENT
	testing.expect_value(t, create_device(&h, false, false), vk.Result.ERROR_FEATURE_NOT_PRESENT)
	testing.expect_value(t, mock_last_dev_ext_count, u32(1))

	mock_create_dev_res = .SUCCESS
	mock_return_vtable_procs = false
	testing.expect_value(t, create_device(&h, false, false), vk.Result.ERROR_INITIALIZATION_FAILED)

	mock_return_vtable_procs = true
	mock_queue_handle = nil
	testing.expect_value(t, create_device(&h, false, false), vk.Result.ERROR_INITIALIZATION_FAILED)

	// open_device rollback: each failing step closes what it created, in close order, and leaves h zeroed.
	// The last case has no queue, so open_device fails after create_device succeeds.
	base := Host{instance = inst, surface = surf, destroy_surface = fake_destroy_surface, destroy_instance = fake_destroy_instance}
	mock_queue_handle = nil
	rollback := [?]struct {
		devs:   []Mock_Phys,
		create: vk.Result,
		want:   vk.Result,
		closes: int,
		order:  [4]int,
	}{
		{devs = nil, create = .SUCCESS, want = .ERROR_INCOMPATIBLE_DRIVER, closes = 2, order = {3, 4, 0, 0}},
		{devs = devs[2:3], create = .ERROR_FEATURE_NOT_PRESENT, want = .ERROR_FEATURE_NOT_PRESENT, closes = 2, order = {3, 4, 0, 0}},
		{devs = devs[2:3], create = .SUCCESS, want = .ERROR_INITIALIZATION_FAILED, closes = 4, order = {1, 2, 3, 4}},
	}
	for c in rollback {
		mock_devices = c.devs
		mock_create_dev_res = c.create
		reset_close_log()
		rolled := base
		testing.expect_value(t, open_device(&rolled), c.want)
		expect_closes(t, c.closes, c.order)
		testing.expect(t, rolled == Host{})
	}
	mock_devices = nil
}

@(test)
present_id_wait_negotiation :: proc(t: ^testing.T) {
	with_mock_device(t, check_present_wait)
}

@(private)
check_present_wait :: proc(t: ^testing.T) {
	// The feature query needs both bits true and a loaded entry point.
	dev := vk.PhysicalDevice(rawptr(uintptr(30)))
	mock_feat_id, mock_feat_wait = true, true
	testing.expect(t, supports_present_id_wait(dev))
	mock_feat_wait = false
	testing.expect(t, !supports_present_id_wait(dev))
	mock_feat_wait, mock_feat_id = true, false
	testing.expect(t, !supports_present_id_wait(dev))
	vk.GetPhysicalDeviceFeatures2KHR = nil
	mock_feat_id = true
	testing.expect(t, !supports_present_id_wait(dev))
	vk.GetPhysicalDeviceFeatures2KHR = mock_features2

	// Selection: the pair must be advertised, the instance must have properties2, and the features must be true.
	inst := vk.Instance(rawptr(uintptr(1)))
	surf := vk.SurfaceKHR(2)
	exts_pair := []vk.ExtensionProperties {
		make_ext("VK_KHR_swapchain"),
		make_ext(string(vk.KHR_PRESENT_ID_EXTENSION_NAME)),
		make_ext(string(vk.KHR_PRESENT_WAIT_EXTENSION_NAME)),
	}
	exts_half := []vk.ExtensionProperties{make_ext("VK_KHR_swapchain"), make_ext(string(vk.KHR_PRESENT_WAIT_EXTENSION_NAME))}
	fams := []vk.QueueFamilyProperties{{queueFlags = {.GRAPHICS}, queueCount = 1}}
	present := []b32{true}
	mock_devices = []Mock_Phys{{handle = dev, kind = .DISCRETE_GPU, exts = exts_pair, families = fams, present = present}}
	mock_feat_id, mock_feat_wait = true, true
	phys, _, _, pw, pick_res := pick_physical_device(inst, surf, true)
	testing.expect_value(t, pick_res, vk.Result.SUCCESS)
	testing.expect_value(t, phys, dev)
	testing.expect(t, pw)

	_, _, _, pw, _ = pick_physical_device(inst, surf, false)
	testing.expect(t, !pw) // instance without properties2
	mock_feat_wait = false
	_, _, _, pw, _ = pick_physical_device(inst, surf, true)
	testing.expect(t, !pw) // feature bit off
	mock_feat_wait = true

	mock_devices = []Mock_Phys{{handle = dev, kind = .DISCRETE_GPU, exts = exts_half, families = fams, present = present}}
	_, _, _, pw, _ = pick_physical_device(inst, surf, true)
	testing.expect(t, !pw) // missing VK_KHR_present_id
	mock_devices = nil

	// create_device chains the pair only when requested; the rejection retry drops it and clears the flag.
	mock_create_dev_res = .SUCCESS
	mock_reject_chained = false
	mock_return_vtable_procs = true
	mock_queue_handle = vk.Queue(rawptr(uintptr(0x200)))
	h := Host{physical = dev}
	testing.expect_value(t, create_device(&h, false, true), vk.Result.SUCCESS)
	testing.expect(t, h.present_wait)
	testing.expect(t, mock_last_dev_chained)
	testing.expect_value(t, mock_last_dev_ext_count, u32(3))
	testing.expect_value(t, mock_last_dev_exts[1], vk.KHR_PRESENT_ID_EXTENSION_NAME)

	mock_reject_chained = true
	mock_create_dev_res = .ERROR_FEATURE_NOT_PRESENT
	h = Host{physical = dev}
	testing.expect_value(t, create_device(&h, false, true), vk.Result.SUCCESS)
	testing.expect(t, !h.present_wait)
	testing.expect(t, !mock_last_dev_chained)
	testing.expect_value(t, mock_last_dev_ext_count, u32(1))

	// Other errors propagate without a retry.
	mock_create_dev_res = .ERROR_OUT_OF_DEVICE_MEMORY
	h = Host{physical = dev}
	testing.expect_value(t, create_device(&h, false, true), vk.Result.ERROR_OUT_OF_DEVICE_MEMORY)
	testing.expect(t, mock_last_dev_chained)
	testing.expect(t, !h.present_wait)

	// Without the pair requested, no chain is built.
	mock_create_dev_res = .SUCCESS
	mock_reject_chained = false
	h = Host{physical = dev}
	testing.expect_value(t, create_device(&h, false, false), vk.Result.SUCCESS)
	testing.expect(t, !mock_last_dev_chained)
	testing.expect(t, !h.present_wait)

	// present_handles forwards the flag only when the wait entry point also loaded.
	h.device = vk.Device(rawptr(uintptr(0x100)))
	h.present_wait = true
	h.vtable.WaitForPresentKHR = nil
	testing.expect(t, !present_handles(&h).present_wait)
	h.vtable.WaitForPresentKHR = fake_wait_for_present
	testing.expect(t, present_handles(&h).present_wait)
	h.present_wait = false
	testing.expect(t, !present_handles(&h).present_wait)
}

@(test)
surface_failure_closes_host :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	use_bare_null_glfw()
	defer restore_glfw_platform()
	testing.expect(t, acquire_glfw())
	glfw.DefaultWindowHints()
	glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
	glfw.WindowHint(glfw.VISIBLE, b32(false))
	h := Host {
		window           = glfw.CreateWindow(64, 64, "x", nil, nil),
		instance         = vk.Instance(rawptr(uintptr(1))),
		destroy_surface  = fake_destroy_surface,
		destroy_instance = fake_destroy_instance,
		glfw_owned       = true,
	}

	// The bare loader lists no surface extensions: the surface step fails and closes h.
	reset_close_log()
	testing.expect_value(t, open_surface_device(&h), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
	expect_closes(t, 1, {4, 0, 0, 0})
	testing.expect(t, h == Host{})
	testing.expect_value(t, glfw_refs, 0)
}

@(test)
close_teardown_order_and_idempotency :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	saved_destroy_device := vk.DestroyDevice
	defer {
		vk.DestroyDevice = saved_destroy_device
	}
	vk.DestroyDevice = fake_destroy_device

	// Normal close via device vtable: DeviceWaitIdle -> DestroyDevice -> DestroySurfaceKHR -> DestroyInstance.
	reset_close_log()
	h := Host {
		instance = vk.Instance(rawptr(uintptr(1))),
		surface  = vk.SurfaceKHR(2),
		destroy_surface = fake_destroy_surface,
		destroy_instance = fake_destroy_instance,
		device   = vk.Device(rawptr(uintptr(3))),
		vtable   = vk.Device_VTable{DeviceWaitIdle = fake_wait_idle, DestroyDevice = fake_destroy_device},
	}
	close(&h)
	testing.expect_value(t, present_handles(&h).device, vk.Device(nil))
	expect_closes(t, 4, {1, 2, 3, 4})
	testing.expect_value(t, h.device, nil)
	testing.expect_value(t, h.surface, vk.SurfaceKHR(0))
	testing.expect_value(t, h.instance, nil)

	// Second close is a no-op.
	close(&h)
	testing.expect_value(t, close_log_n, 4)

	// Fallback when device was created before vtable.DestroyDevice populated.
	reset_close_log()
	h = Host{device = vk.Device(rawptr(uintptr(5)))}
	close(&h)
	expect_closes(t, 1, {2, 0, 0, 0})
}

@(test)
glfw_release_at_zero_is_noop :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	// No refs held: must not decrement below zero or terminate.
	release_glfw()
	testing.expect_value(t, glfw_refs, 0)
	release_glfw()
	testing.expect_value(t, glfw_refs, 0)
}

@(test)
glfw_borrowed_from_application_survives_release :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	glfw.InitHint(glfw.PLATFORM, glfw.PLATFORM_NULL)
	defer glfw.InitHint(glfw.PLATFORM, glfw.ANY_PLATFORM)

	// Application initialized GLFW first: the last release leaves it running.
	if !testing.expect(t, bool(glfw.Init())) do return
	testing.expect(t, acquire_glfw())
	testing.expect(t, acquire_glfw())
	release_glfw()
	release_glfw()
	testing.expect_value(t, glfw_refs, 0)
	testing.expect_value(t, glfw.GetPlatform(), glfw.PLATFORM_NULL)
	glfw.Terminate()

	// Host initialized GLFW: the last release terminates it.
	testing.expect(t, acquire_glfw())
	testing.expect_value(t, glfw.GetPlatform(), glfw.PLATFORM_NULL)
	release_glfw()
	testing.expect_value(t, glfw.GetPlatform(), 0)
}

@(test)
open_failure_rolls_back_window_and_glfw_ref :: proc(t: ^testing.T) {
	sync.mutex_guard(&vk_test_mu)
	saved_gipa := vk.GetInstanceProcAddr
	saved_create := vk.CreateInstance
	saved_exts := vk.EnumerateInstanceExtensionProperties
	defer {
		vk.GetInstanceProcAddr = saved_gipa
		vk.CreateInstance = saved_create
		vk.EnumerateInstanceExtensionProperties = saved_exts
	}
	use_bare_null_glfw()
	defer restore_glfw_platform()

	h: Host
	// Second round: a failed open leaves h reusable.
	for _ in 0 ..< 2 {
		testing.expect_value(t, open(&h, "x", 64, 64, false), vk.Result.ERROR_EXTENSION_NOT_PRESENT)
		testing.expect(t, h.window == nil)
		testing.expect(t, !h.glfw_owned)
		testing.expect_value(t, glfw_refs, 0)
		testing.expect_value(t, glfw.GetPlatform(), 0)
	}
}

when BIFROST_WSI {
	// Opens a hidden window, expects success, and closes it when it opened.
	@(private = "file")
	expect_hidden_open_close :: proc(t: ^testing.T, title: cstring) {
		h: Host
		res := open(&h, title, 64, 64, visible = false)
		testing.expect_value(t, res, vk.Result.SUCCESS)
		if res == .SUCCESS {
			close(&h)
		}
	}

	@(test)
	glfw_acquire_release_refcount :: proc(t: ^testing.T) {
		sync.mutex_guard(&vk_test_mu)

		// Release at zero is a no-op (must not go negative).
		release_glfw()
		release_glfw()
		// If release went negative, this acquire skips Init and open below fails.
		testing.expect(t, acquire_glfw())
		expect_hidden_open_close(t, "bifrost-glfw-zero")
		release_glfw()

		// Nested shared refs: GLFW stays initialized until the last release.
		testing.expect(t, acquire_glfw()) // 1
		testing.expect(t, acquire_glfw()) // 2
		release_glfw()                    // 1, must NOT terminate
		// Prove GLFW still initialized.
		expect_hidden_open_close(t, "bifrost-glfw-nested")
		release_glfw() // 0

		// Acquire combined with host.open/close, both orders.
		// Order A: manual acquire around open/close.
		testing.expect(t, acquire_glfw())
		{
			h: Host
			res := open(&h, "bifrost-glfw-order-a", 64, 64, visible = false)
			testing.expect_value(t, res, vk.Result.SUCCESS)
			if res == .SUCCESS {
				testing.expect(t, h.glfw_owned)
				close(&h)
			}
		}
		release_glfw()

		// Order B: open/close around manual acquire.
		{
			h: Host
			res := open(&h, "bifrost-glfw-order-b", 64, 64, visible = false)
			testing.expect_value(t, res, vk.Result.SUCCESS)
			if res == .SUCCESS {
				testing.expect(t, acquire_glfw())
				release_glfw()
				close(&h)
			}
		}

		// No refs left behind: fresh acquire/release works.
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
		if res != .SUCCESS {
			return
		}
		defer close(&h)

		testing.expect(t, h.window != nil)
		testing.expect(t, h.instance != nil)
		testing.expect(t, h.surface != 0)
		testing.expect(t, h.physical != nil)
		testing.expect(t, h.device != nil)
		testing.expect(t, h.queue != nil)
		testing.expect(t, h.glfw_owned)

		// Verify device vtable has core + swapchain procedures loaded.
		testing.expect(t, h.vtable.DeviceWaitIdle != nil)
		testing.expect(t, h.vtable.DestroyDevice != nil)
		testing.expect(t, h.vtable.GetDeviceQueue != nil)
		testing.expect(t, h.vtable.CreateSwapchainKHR != nil)
		testing.expect(t, h.vtable.DestroySwapchainKHR != nil)
		testing.expect(t, h.vtable.AcquireNextImageKHR != nil)
		testing.expect(t, h.vtable.QueuePresentKHR != nil)

		// Verify global vk device functions were not overwritten by load_proc_addresses_device.
		inst_create_swapchain := vk.ProcCreateSwapchainKHR(
			vk.GetInstanceProcAddr(h.instance, "vkCreateSwapchainKHR"),
		)
		testing.expect_value(t, vk.CreateSwapchainKHR, inst_create_swapchain)

		// All temporary allocations from open must already be freed.
		expect_no_leaks(t, &tracker)

		// Second concurrent host verifies GLFW refcount keeps GLFW alive until all hosts close.
		h2: Host
		res2 := open(&h2, nil, 32, 32, visible = false)
		testing.expect_value(t, res2, vk.Result.SUCCESS)
		if res2 == .SUCCESS {
			close(&h2)
			testing.expect_value(t, h2.window, nil)
			testing.expect_value(t, h2.device, nil)
		}

		// First host must still be cleanly closeable (idempotent double close).
		close(&h)
		testing.expect_value(t, h.window, nil)
		testing.expect_value(t, h.device, nil)
		testing.expect_value(t, h.instance, nil)
		testing.expect_value(t, h.surface, vk.SurfaceKHR(0))
		close(&h)

		expect_no_leaks(t, &tracker)
	}
}
