package host

import "../present"
import "core:c"
import "core:mem"
import "vendor:glfw"
import vk "vendor:vulkan"

Host :: struct {
	window:     glfw.WindowHandle,
	instance:   vk.Instance,
	physical:   vk.PhysicalDevice,
	device:     vk.Device,
	queue:      vk.Queue,
	family:     u32,
	surface:    vk.SurfaceKHR,
	vtable:     vk.Device_VTable,
	resolve:    vk.ProcGetInstanceProcAddr,
	destroy_surface: vk.ProcDestroySurfaceKHR,
	destroy_instance: vk.ProcDestroyInstance,
	glfw_owned: bool,
}

@(private)
glfw_refs: int

// True when the application had initialized GLFW before the first host ref; the host then never terminates it.
@(private)
glfw_borrowed: bool

// Opens a GLFW window, Vulkan 1.0+ instance, surface, graphics+present device, and device vtable.
open :: proc(h: ^Host, title: cstring, width, height: int, visible := true) -> vk.Result {
	if h == nil || h.glfw_owned || width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff {
		return .ERROR_INITIALIZATION_FAILED
	}
	h^ = {}
	ok := false
	defer if !ok {
		close(h)
	}

	if !acquire_glfw() {
		return .ERROR_INITIALIZATION_FAILED
	}
	h.glfw_owned = true

	if !glfw.VulkanSupported() {
		return .ERROR_INCOMPATIBLE_DRIVER
	}

	// Prefer the loader's vkGetInstanceProcAddr directly so the calling convention matches "system".
	gipa := glfw.GetInstanceProcAddress(nil, "vkGetInstanceProcAddr")
	if gipa == nil {
		gipa = rawptr(glfw.GetInstanceProcAddress)
	}
	if gipa == nil {
		return .ERROR_INITIALIZATION_FAILED
	}
	vk.load_proc_addresses_global(gipa)
	if vk.GetInstanceProcAddr == nil {
		vk.GetInstanceProcAddr = auto_cast gipa
	}
	if vk.CreateInstance == nil || vk.EnumerateInstanceExtensionProperties == nil {
		return .ERROR_INITIALIZATION_FAILED
	}

	glfw.DefaultWindowHints()
	glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
	glfw.WindowHint(glfw.VISIBLE, b32(visible))
	win_title := title if title != nil else ""
	h.window = glfw.CreateWindow(c.int(width), c.int(height), win_title, nil, nil)
	if h.window == nil {
		return .ERROR_INITIALIZATION_FAILED
	}

	res := create_instance(h, win_title)
	if res != .SUCCESS {
		return res
	}
	vk.load_proc_addresses_instance(h.instance)
	h.resolve = vk.GetInstanceProcAddr
	h.destroy_instance = vk.DestroyInstance
	h.destroy_surface = vk.DestroySurfaceKHR
	if vk.EnumeratePhysicalDevices == nil || vk.CreateDevice == nil || vk.GetDeviceProcAddr == nil {
		return .ERROR_INITIALIZATION_FAILED
	}

	res = open_surface_device(h)
	ok = res == .SUCCESS
	return res
}

// Surface, adapter and device steps of open. A failure closes h, so the caller gets a zeroed Host back.
@(private = "package")
open_surface_device :: proc(h: ^Host) -> vk.Result {
	ok := false
	defer if !ok {
		close(h)
	}
	res := glfw.CreateWindowSurface(h.instance, h.window, nil, &h.surface)
	if res != .SUCCESS {
		return res
	}
	res = open_device(h)
	ok = res == .SUCCESS
	return res
}

// Adapter and device steps; needs h.instance and h.surface. A failure closes h.
@(private = "package")
open_device :: proc(h: ^Host) -> vk.Result {
	ok := false
	defer if !ok {
		close(h)
	}
	needs_portability_subset: bool
	res: vk.Result
	h.physical, h.family, needs_portability_subset, res = pick_physical_device(h.instance, h.surface)
	if res != .SUCCESS {
		return res
	}
	res = create_device(h, needs_portability_subset)
	ok = res == .SUCCESS
	return res
}

// The host retains the window, surface and all Vulkan handles.
present_handles :: proc(h: ^Host) -> present.Handles {
	if h == nil || h.device == nil do return {}
	return {
		instance = h.instance, physical = h.physical, device = h.device, resolve = h.resolve,
		queue = h.queue, family = h.family, surface = h.surface, api = &h.vtable,
	}
}

// Releases all owned Vulkan and GLFW resources in reverse dependency order and zeroes h.
close :: proc(h: ^Host) {
	if h == nil {
		return
	}
	if h.device != nil {
		if h.vtable.DeviceWaitIdle != nil {
			h.vtable.DeviceWaitIdle(h.device)
		}
		if h.vtable.DestroyDevice != nil {
			h.vtable.DestroyDevice(h.device, nil)
		} else if vk.DestroyDevice != nil {
			vk.DestroyDevice(h.device, nil)
		}
	}
	if h.surface != 0 && h.instance != nil && h.destroy_surface != nil {
		h.destroy_surface(h.instance, h.surface, nil)
	}
	if h.instance != nil && h.destroy_instance != nil {
		h.destroy_instance(h.instance, nil)
	}
	if h.window != nil {
		glfw.DestroyWindow(h.window)
	}
	if h.glfw_owned {
		release_glfw()
	}
	h^ = {}
}

// GLFW has no initialized query. Any call that needs it reports NOT_INITIALIZED.
// The caller's error callback stays silent during the probe. Clears the pending GLFW error.
@(private)
glfw_initialized :: proc() -> bool {
	callback := glfw.SetErrorCallback(nil)
	defer glfw.SetErrorCallback(callback)
	_, _ = glfw.GetError()
	_ = glfw.GetPrimaryMonitor()
	_, code := glfw.GetError()
	return code != glfw.NOT_INITIALIZED
}

// acquire_glfw increments the shared host GLFW refcount and initializes GLFW on the first ref.
// Main thread only. Each successful acquire needs one matching release_glfw.
// Shares the count with open/close; release_glfw with zero refs is a no-op.
// Prefer this over raw glfw.Init: if the application already initialized GLFW, the host leaves it running and the application terminates it.
acquire_glfw :: proc() -> bool {
	if glfw_refs == 0 {
		borrowed := glfw_initialized()
		if !borrowed && !glfw.Init() {
			return false
		}
		glfw_borrowed = borrowed
	}
	glfw_refs += 1
	return true
}

// release_glfw decrements the shared host GLFW refcount and terminates GLFW on the last ref, unless the application initialized it.
// Main thread only. Release with zero refs is a no-op.
release_glfw :: proc() {
	if glfw_refs <= 0 {
		return
	}
	glfw_refs -= 1
	if glfw_refs == 0 && !glfw_borrowed {
		glfw.Terminate()
	}
}

@(private = "file")
create_instance :: proc(h: ^Host, app_name: cstring) -> vk.Result {
	req_exts := glfw.GetRequiredInstanceExtensions()
	if len(req_exts) == 0 {
		return .ERROR_EXTENSION_NOT_PRESENT
	}

	avail_count: u32
	res := vk.EnumerateInstanceExtensionProperties(nil, &avail_count, nil)
	if res != .SUCCESS {
		return res
	}
	avail, alloc_err := make([]vk.ExtensionProperties, avail_count)
	if alloc_err != nil {
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	defer delete(avail)
	if avail_count > 0 {
		res = vk.EnumerateInstanceExtensionProperties(nil, &avail_count, raw_data(avail))
		if res != .SUCCESS {
			return res
		}
	}

	exts, flags, ext_res := collect_instance_extensions(req_exts, avail[:avail_count])
	if ext_res != .SUCCESS {
		return ext_res
	}
	defer delete(exts)

	app_info := vk.ApplicationInfo {
		sType              = .APPLICATION_INFO,
		pApplicationName   = app_name,
		applicationVersion = vk.MAKE_VERSION(0, 1, 0),
		pEngineName        = "Bifrost",
		engineVersion      = vk.MAKE_VERSION(0, 1, 0),
		apiVersion         = vk.API_VERSION_1_0,
	}
	inst_info := vk.InstanceCreateInfo {
		sType                   = .INSTANCE_CREATE_INFO,
		flags                   = flags,
		pApplicationInfo        = &app_info,
		enabledExtensionCount   = u32(len(exts)),
		ppEnabledExtensionNames = raw_data(exts),
	}
	return vk.CreateInstance(&inst_info, nil, &h.instance)
}

@(private = "package")
pick_physical_device :: proc(
	instance: vk.Instance,
	surface: vk.SurfaceKHR,
) -> (
	physical: vk.PhysicalDevice,
	family: u32,
	needs_portability_subset: bool,
	res: vk.Result,
) {
	count: u32
	res = vk.EnumeratePhysicalDevices(instance, &count, nil)
	if res != .SUCCESS {
		return nil, 0, false, res
	}
	if count == 0 {
		return nil, 0, false, .ERROR_INCOMPATIBLE_DRIVER
	}

	devices, dev_err := make([]vk.PhysicalDevice, count)
	if dev_err != nil {
		return nil, 0, false, .ERROR_OUT_OF_HOST_MEMORY
	}
	defer delete(devices)

	res = vk.EnumeratePhysicalDevices(instance, &count, raw_data(devices))
	if res != .SUCCESS {
		return nil, 0, false, res
	}

	// A failing adapter is skipped; its error matters only when no adapter is usable.
	first_err := vk.Result.SUCCESS
	best_rank := 0
	for dev in devices[:count] {
		cand, eval_res := evaluate_physical_device(dev, surface)
		if eval_res != .SUCCESS {
			if first_err == .SUCCESS {
				first_err = eval_res
			}
			continue
		}
		if rank := candidate_rank(cand); rank > best_rank {
			best_rank = rank
			physical = dev
			family = cand.family
			needs_portability_subset = cand.has_portability_subset
		}
	}
	if best_rank == 0 {
		return nil, 0, false, first_err if first_err != .SUCCESS else .ERROR_INCOMPATIBLE_DRIVER
	}
	return physical, family, needs_portability_subset, .SUCCESS
}

@(private = "file")
evaluate_physical_device :: proc(
	dev: vk.PhysicalDevice,
	surface: vk.SurfaceKHR,
) -> (
	cand: Device_Candidate,
	res: vk.Result,
) {
	props: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(dev, &props)
	cand.kind = props.deviceType

	ext_count: u32
	res = vk.EnumerateDeviceExtensionProperties(dev, nil, &ext_count, nil)
	if res != .SUCCESS {
		return {}, res
	}
	if ext_count > 0 {
		exts, alloc_err := make([]vk.ExtensionProperties, ext_count)
		if alloc_err != nil {
			return {}, .ERROR_OUT_OF_HOST_MEMORY
		}
		defer delete(exts)
		res = vk.EnumerateDeviceExtensionProperties(dev, nil, &ext_count, raw_data(exts))
		if res != .SUCCESS {
			return {}, res
		}
		cand.has_swapchain = has_extension(exts[:ext_count], vk.KHR_SWAPCHAIN_EXTENSION_NAME)
		cand.has_portability_subset = has_extension(exts[:ext_count], vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME)
	}
	if !cand.has_swapchain {
		return cand, .SUCCESS
	}

	qf_count: u32
	vk.GetPhysicalDeviceQueueFamilyProperties(dev, &qf_count, nil)
	if qf_count == 0 {
		return cand, .SUCCESS
	}
	families, qf_err := make([]vk.QueueFamilyProperties, qf_count)
	if qf_err != nil {
		return {}, .ERROR_OUT_OF_HOST_MEMORY
	}
	defer delete(families)
	vk.GetPhysicalDeviceQueueFamilyProperties(dev, &qf_count, raw_data(families))

	for qf, i in families[:qf_count] {
		if qf.queueCount == 0 || !(.GRAPHICS in qf.queueFlags) {
			continue
		}
		supported: b32
		res = vk.GetPhysicalDeviceSurfaceSupportKHR(dev, u32(i), surface, &supported)
		if res != .SUCCESS {
			return {}, res
		}
		if bool(supported) {
			cand.family = u32(i)
			cand.has_graphics_and_present = true
			break
		}
	}
	return cand, .SUCCESS
}

@(private = "package")
create_device :: proc(h: ^Host, needs_portability_subset: bool) -> vk.Result {
	priority: f32 = 1.0
	queue_info := vk.DeviceQueueCreateInfo {
		sType            = .DEVICE_QUEUE_CREATE_INFO,
		queueFamilyIndex = h.family,
		queueCount       = 1,
		pQueuePriorities = &priority,
	}
	dev_exts, dev_ext_count := build_device_extensions(needs_portability_subset)
	dev_info := vk.DeviceCreateInfo {
		sType                   = .DEVICE_CREATE_INFO,
		queueCreateInfoCount    = 1,
		pQueueCreateInfos       = &queue_info,
		enabledExtensionCount   = dev_ext_count,
		ppEnabledExtensionNames = &dev_exts[0],
	}
	res := vk.CreateDevice(h.physical, &dev_info, nil, &h.device)
	if res != .SUCCESS {
		return res
	}
	// Load per-device vtable without overwriting global vk.* device procedure pointers.
	vk.load_proc_addresses_device_vtable(h.device, &h.vtable)
	if h.vtable.GetDeviceQueue == nil || h.vtable.DestroyDevice == nil {
		return .ERROR_INITIALIZATION_FAILED
	}
	h.vtable.GetDeviceQueue(h.device, h.family, 0, &h.queue)
	if h.queue == nil {
		return .ERROR_INITIALIZATION_FAILED
	}
	return .SUCCESS
}

@(private = "package")
Device_Candidate :: struct {
	kind:                     vk.PhysicalDeviceType,
	family:                   u32,
	has_swapchain:            bool,
	has_portability_subset:   bool,
	has_graphics_and_present: bool,
}

@(private = "package")
ext_name_equals :: proc(buf: []byte, want: cstring) -> bool {
	if want == nil {
		return false
	}
	want_s := string(want)
	if len(want_s) >= len(buf) {
		return false
	}
	for i in 0 ..< len(want_s) {
		if buf[i] != want_s[i] {
			return false
		}
	}
	return buf[len(want_s)] == 0
}

@(private = "package")
has_extension :: proc(avail: []vk.ExtensionProperties, want: cstring) -> bool {
	for &ext in avail {
		if ext_name_equals(ext.extensionName[:], want) {
			return true
		}
	}
	return false
}

@(private = "package")
contains_cstring :: proc(list: []cstring, want: cstring) -> bool {
	for item in list {
		if item == want || (item != nil && want != nil && string(item) == string(want)) {
			return true
		}
	}
	return false
}

@(private = "package")
collect_instance_extensions :: proc(
	required: []cstring,
	available: []vk.ExtensionProperties,
	allocator := context.allocator,
) -> (
	exts: [dynamic]cstring,
	flags: vk.InstanceCreateFlags,
	res: vk.Result,
) {
	if len(required) == 0 {
		return nil, {}, .ERROR_EXTENSION_NOT_PRESENT
	}
	alloc_err: mem.Allocator_Error
	exts, alloc_err = make([dynamic]cstring, 0, len(required) + 2, allocator)
	if alloc_err != nil {
		return nil, {}, .ERROR_OUT_OF_HOST_MEMORY
	}
	for ext in required {
		if !has_extension(available, ext) {
			delete(exts)
			return nil, {}, .ERROR_EXTENSION_NOT_PRESENT
		}
		if !contains_cstring(exts[:], ext) {
			append(&exts, ext)
		}
	}
	if has_extension(available, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
		if !contains_cstring(exts[:], vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
			append(&exts, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
		}
		flags += {.ENUMERATE_PORTABILITY_KHR}
	}
	if has_extension(available, vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME) {
		if !contains_cstring(exts[:], vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME) {
			append(&exts, vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME)
		}
	}
	return exts, flags, .SUCCESS
}

@(private = "package")
candidate_rank :: proc(cand: Device_Candidate) -> int {
	if !cand.has_swapchain || !cand.has_graphics_and_present {
		return 0
	}
	#partial switch cand.kind {
	case .DISCRETE_GPU:   return 5
	case .INTEGRATED_GPU: return 4
	case .VIRTUAL_GPU:    return 3
	case .CPU:            return 2
	case:                 return 1
	}
}

@(private = "package")
build_device_extensions :: proc(needs_portability_subset: bool) -> (exts: [2]cstring, count: u32) {
	exts[0] = vk.KHR_SWAPCHAIN_EXTENSION_NAME
	count = 1
	if needs_portability_subset {
		exts[1] = vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME
		count = 2
	}
	return
}
