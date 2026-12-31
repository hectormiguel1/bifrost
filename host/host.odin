package host

import "../present"
import "core:c"
import "core:log"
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
	props2_enabled: bool,
	present_wait: bool,
}

@(private)
glfw_refs: int

// True when the application had initialized GLFW before the first host ref; the host then never terminates it.
@(private)
glfw_borrowed: bool

// True when h holds no GLFW or Vulkan handle. open and open_vulkan refuse any other Host before they touch it.
@(private)
host_is_empty :: proc(h: ^Host) -> bool {
	return h != nil && !h.glfw_owned && h.window == nil && h.instance == nil && h.device == nil && h.surface == 0
}

// Opens a GLFW window, Vulkan 1.0+ instance, surface, graphics+present device, and device vtable.
open :: proc(h: ^Host, title: cstring, width, height: int, visible := true) -> (res: vk.Result) {
	if !host_is_empty(h) || width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff {
		log.warnf("host open rejected: empty=%v size=%dx%d", host_is_empty(h), width, height)
		return .ERROR_INITIALIZATION_FAILED
	}
	h^ = {}
	defer if res != .SUCCESS {
		close(h)
	}

	if !acquire_glfw() {
		log.error("host open failed: GLFW acquisition failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	h.glfw_owned = true

	if !glfw.VulkanSupported() {
		log.error("host open failed: GLFW Vulkan unsupported")
		return .ERROR_INCOMPATIBLE_DRIVER
	}

	// Prefer the loader's vkGetInstanceProcAddr directly so the calling convention matches "system".
	gipa := glfw.GetInstanceProcAddress(nil, "vkGetInstanceProcAddr")
	if gipa == nil do gipa = rawptr(glfw.GetInstanceProcAddress)
	if gipa == nil {
		log.error("host open failed: vkGetInstanceProcAddr unavailable")
		return .ERROR_INITIALIZATION_FAILED
	}
	glfw.DefaultWindowHints()
	glfw.WindowHint(glfw.CLIENT_API, glfw.NO_API)
	glfw.WindowHint(glfw.VISIBLE, b32(visible))
	win_title := title if title != nil else ""
	h.window = glfw.CreateWindow(c.int(width), c.int(height), win_title, nil, nil)
	if h.window == nil {
		log.errorf("host open failed: GLFW window creation failed (%dx%d)", width, height)
		return .ERROR_INITIALIZATION_FAILED
	}
	log.debugf("host window opened: %dx%d visible=%v", width, height, visible)

	init_instance(h, win_title, gipa, glfw.GetRequiredInstanceExtensions()) or_return
	return open_surface_device(h)
}

// Open Vulkan on a window owned by another toolkit. Its loader and window
// must outlive close_vulkan. The host owns the returned Vulkan surface.
open_vulkan :: proc(
	h: ^Host, title: cstring, loader: rawptr, extensions: []cstring,
	window: rawptr, create_surface: proc(rawptr, vk.Instance, ^vk.SurfaceKHR) -> bool,
) -> (res: vk.Result) {
	if !host_is_empty(h) || loader == nil || window == nil || create_surface == nil {
		log.warn("host open_vulkan rejected: invalid arguments or host not empty")
		return .ERROR_INITIALIZATION_FAILED
	}
	defer if res != .SUCCESS do close_vulkan(h)
	init_instance(h, title, loader, extensions) or_return
	if !create_surface(window, h.instance, &h.surface) {
		log.error("host open_vulkan failed: surface creation failed")
		return .ERROR_INITIALIZATION_FAILED
	}
	return open_device(h)
}

@(private)
init_instance :: proc(h: ^Host, title: cstring, gipa: rawptr, extensions: []cstring) -> vk.Result {
	vk.load_proc_addresses_global(gipa)
	if vk.GetInstanceProcAddr == nil {
		vk.GetInstanceProcAddr = auto_cast gipa
	}
	if vk.CreateInstance == nil || vk.EnumerateInstanceExtensionProperties == nil {
		log.error("Vulkan global entry points unavailable")
		return .ERROR_INITIALIZATION_FAILED
	}

	create_instance(h, title, extensions) or_return
	vk.load_proc_addresses_instance(h.instance)
	h.resolve = vk.GetInstanceProcAddr
	h.destroy_instance = vk.DestroyInstance
	h.destroy_surface = vk.DestroySurfaceKHR
	if vk.EnumeratePhysicalDevices == nil || vk.CreateDevice == nil || vk.GetDeviceProcAddr == nil {
		log.error("Vulkan instance entry points unavailable")
		return .ERROR_INITIALIZATION_FAILED
	}
	log.debugf("Vulkan instance initialized: props2=%v", h.props2_enabled)

	return .SUCCESS
}

// Surface, adapter and device steps of open. A failure closes h, so the caller gets a zeroed Host back.
@(private = "package")
open_surface_device :: proc(h: ^Host) -> (res: vk.Result) {
	defer if res != .SUCCESS {
		close(h)
	}
	if r := glfw.CreateWindowSurface(h.instance, h.window, nil, &h.surface); r != .SUCCESS {
		log.errorf("GLFW surface creation failed: %v", r)
		return r
	}
	return open_device(h)
}

// Adapter and device steps; needs h.instance and h.surface. A failure closes Vulkan.
@(private = "package")
open_device :: proc(h: ^Host) -> (res: vk.Result) {
	defer if res != .SUCCESS {
		close_vulkan(h)
	}
	needs_portability_subset, present_wait: bool
	h.physical, h.family, needs_portability_subset, present_wait = pick_physical_device(h.instance, h.surface, h.props2_enabled) or_return
	return create_device(h, needs_portability_subset, present_wait)
}

// The host retains the window, surface and all Vulkan handles.
present_handles :: proc(h: ^Host) -> present.Handles {
	if h == nil || h.device == nil do return {}
	return {
		instance = h.instance, physical = h.physical, device = h.device, resolve = h.resolve,
		queue = h.queue, family = h.family, surface = h.surface, api = &h.vtable,
		present_wait = h.present_wait && h.vtable.WaitForPresentKHR != nil,
	}
}

// Releases all owned Vulkan and GLFW resources in reverse dependency order and zeroes h.
close :: proc(h: ^Host) {
	if h == nil do return
	close_vulkan(h)
	if h.window != nil {
		log.debug("destroying host window")
		glfw.DestroyWindow(h.window)
	}
	if h.glfw_owned {
		release_glfw()
	}
	h^ = {}
}

// Release the Vulkan objects and leave any toolkit window to its owner.
close_vulkan :: proc(h: ^Host) {
	if h == nil do return
	if h.device != nil || h.surface != 0 || h.instance != nil {
		log.debug("closing host Vulkan resources")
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
	h^ = Host{window = h.window, glfw_owned = h.glfw_owned}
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
			log.error("glfw.Init failed")
			return false
		}
		glfw_borrowed = borrowed
		log.debugf("GLFW acquired: borrowed=%v", borrowed)
	}
	glfw_refs += 1
	log.debugf("GLFW refcount=%d", glfw_refs)
	return true
}

// release_glfw decrements the shared host GLFW refcount and terminates GLFW on the last ref, unless the application initialized it.
// Main thread only. Release with zero refs is a no-op.
release_glfw :: proc() {
	if glfw_refs <= 0 do return
	glfw_refs -= 1
	log.debugf("GLFW refcount=%d", glfw_refs)
	if glfw_refs == 0 && !glfw_borrowed {
		glfw.Terminate()
		log.debug("GLFW terminated")
	}
}

// Queries a variable-length Vulkan array, retrying on INCOMPLETE. Caller frees items.
@(private = "file")
query_vk :: proc(
	$E: typeid,
	query: $F,
	a: $A,
	b: cstring = nil,
) -> (items: []E, count: u32, res: vk.Result) {
	call :: proc(query: F, a: A, b: cstring, n: ^u32, out: [^]E) -> vk.Result {
		when F == vk.ProcEnumerateDeviceExtensionProperties {
			return query(a, b, n, out)
		} else when F == vk.ProcGetPhysicalDeviceQueueFamilyProperties {
			query(a, n, out)
			return .SUCCESS
		} else {
			return query(a, n, out)
		}
	}
	for _ in 0 ..< 16 {
		n: u32
		if r := call(query, a, b, &n, nil); r != .SUCCESS {
			log.errorf("Vulkan query failed: %v", r)
			return nil, 0, r
		}
		if n == 0 do return nil, 0, .SUCCESS
		buf, err := make([]E, n)
		if err != nil {
			log.errorf("Vulkan query buffer allocation failed: count=%d", n)
			return nil, 0, .ERROR_OUT_OF_HOST_MEMORY
		}
		res = call(query, a, b, &n, raw_data(buf))
		if res == .SUCCESS {
			if n == 0 {
				delete(buf)
				return nil, 0, .SUCCESS
			}
			return buf, n, .SUCCESS
		}
		delete(buf)
		if res != .INCOMPLETE {
			log.errorf("Vulkan query failed: %v", res)
			return nil, 0, res
		}
	}
	log.warn("Vulkan query exhausted INCOMPLETE retries")
	return nil, 0, .INCOMPLETE
}

@(private = "file")
has_extension :: proc(avail: []vk.ExtensionProperties, want: cstring) -> bool {
	if want == nil do return false
	want_s := string(want)
	for &ext in avail {
		buf := ext.extensionName[:]
		if len(want_s) < len(buf) && string(buf[:len(want_s)]) == want_s && buf[len(want_s)] == 0 do return true
	}
	return false
}

@(private = "file")
append_unique_cstring :: proc(list: ^[dynamic]cstring, item: cstring) {
	for existing in list {
		if existing == item || (existing != nil && item != nil && string(existing) == string(item)) do return
	}
	append(list, item)
}

@(private = "file")
create_instance :: proc(h: ^Host, app_name: cstring, req_exts: []cstring) -> vk.Result {
	if len(req_exts) == 0 {
		log.error("no required Vulkan instance extensions")
		return .ERROR_EXTENSION_NOT_PRESENT
	}
	avail, avail_count := query_vk(vk.ExtensionProperties, vk.EnumerateInstanceExtensionProperties, cstring(nil)) or_return
	defer delete(avail)
	available := avail[:avail_count]
	exts, alloc_err := make([dynamic]cstring, 0, len(req_exts) + 2)
	if alloc_err != nil {
		log.error("instance extension list allocation failed")
		return .ERROR_OUT_OF_HOST_MEMORY
	}
	defer delete(exts)
	for ext in req_exts {
		if !has_extension(available, ext) {
			log.errorf("required Vulkan instance extension missing: %s", ext)
			return .ERROR_EXTENSION_NOT_PRESENT
		}
		append_unique_cstring(&exts, ext)
	}
	flags: vk.InstanceCreateFlags
	if has_extension(available, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
		append_unique_cstring(&exts, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
		flags += {.ENUMERATE_PORTABILITY_KHR}
	}
	if has_extension(available, vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME) {
		append_unique_cstring(&exts, vk.KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME)
		h.props2_enabled = true
	}
	log.debugf("creating Vulkan instance: extensions=%d portability=%v props2=%v", len(exts), .ENUMERATE_PORTABILITY_KHR in flags, h.props2_enabled)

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
	res := vk.CreateInstance(&inst_info, nil, &h.instance)
	if res != .SUCCESS do log.errorf("vkCreateInstance failed: %v", res)
	return res
}

@(private = "package")
pick_physical_device :: proc(
	instance: vk.Instance,
	surface: vk.SurfaceKHR,
	props2_enabled: bool,
) -> (
	physical: vk.PhysicalDevice,
	family: u32,
	needs_portability_subset: bool,
	present_wait: bool,
	res: vk.Result,
) {
	devices, count := query_vk(vk.PhysicalDevice, vk.EnumeratePhysicalDevices, instance) or_return
	defer delete(devices)
	if count == 0 {
		log.error("no Vulkan physical devices found")
		return nil, 0, false, false, .ERROR_INCOMPATIBLE_DRIVER
	}

	// A failing adapter is skipped; its error matters only when no adapter is usable.
	first_err := vk.Result.SUCCESS
	best_rank := 0
	for dev, i in devices[:count] {
		rank, dev_family, port, pw, eval_res := evaluate_physical_device(dev, surface)
		if eval_res != .SUCCESS {
			log.warnf("skipping physical device %d: %v", i, eval_res)
			if first_err == .SUCCESS do first_err = eval_res
			continue
		}
		if rank > best_rank {
			best_rank = rank
			physical = dev
			family = dev_family
			needs_portability_subset = port
			present_wait = pw
		}
	}
	if best_rank == 0 {
		final_err := first_err if first_err != .SUCCESS else .ERROR_INCOMPATIBLE_DRIVER
		log.errorf("no usable Vulkan physical device: %v", final_err)
		return nil, 0, false, false, final_err
	}
	present_wait = props2_enabled && present_wait && supports_present_id_wait(physical)
	log.infof("selected Vulkan device: rank=%d family=%d portability_subset=%v present_wait=%v", best_rank, family, needs_portability_subset, present_wait)
	return physical, family, needs_portability_subset, present_wait, .SUCCESS
}

// Both present features must report true. Needs vkGetPhysicalDeviceFeatures2KHR and an instance with properties2 enabled.
@(private = "package")
supports_present_id_wait :: proc(dev: vk.PhysicalDevice) -> bool {
	if vk.GetPhysicalDeviceFeatures2KHR == nil {
		log.debug("present_wait unavailable: vkGetPhysicalDeviceFeatures2KHR missing")
		return false
	}
	present_id := vk.PhysicalDevicePresentIdFeaturesKHR{sType = .PHYSICAL_DEVICE_PRESENT_ID_FEATURES_KHR}
	present_wait := vk.PhysicalDevicePresentWaitFeaturesKHR{sType = .PHYSICAL_DEVICE_PRESENT_WAIT_FEATURES_KHR, pNext = &present_id}
	features := vk.PhysicalDeviceFeatures2{sType = .PHYSICAL_DEVICE_FEATURES_2, pNext = &present_wait}
	vk.GetPhysicalDeviceFeatures2KHR(dev, &features)
	log.debugf("present_id/present_wait support: present_id=%v present_wait=%v", present_id.presentId, present_wait.presentWait)
	return bool(present_id.presentId) && bool(present_wait.presentWait)
}

@(private = "file")
evaluate_physical_device :: proc(
	dev: vk.PhysicalDevice,
	surface: vk.SurfaceKHR,
) -> (
	rank: int,
	family: u32,
	portability: bool,
	present_wait: bool,
	res: vk.Result,
) {
	props: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(dev, &props)

	exts, ext_count := query_vk(vk.ExtensionProperties, vk.EnumerateDeviceExtensionProperties, dev, nil) or_return
	defer delete(exts)
	if !has_extension(exts[:ext_count], vk.KHR_SWAPCHAIN_EXTENSION_NAME) do return 0, 0, false, false, .SUCCESS
	portability = has_extension(exts[:ext_count], vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME)
	present_wait = has_extension(exts[:ext_count], vk.KHR_PRESENT_ID_EXTENSION_NAME) &&
	               has_extension(exts[:ext_count], vk.KHR_PRESENT_WAIT_EXTENSION_NAME)

	families, qf_count := query_vk(vk.QueueFamilyProperties, vk.GetPhysicalDeviceQueueFamilyProperties, dev) or_return
	defer delete(families)
	for qf, i in families[:qf_count] {
		if qf.queueCount == 0 || !(.GRAPHICS in qf.queueFlags) do continue
		supported: b32
		vk.GetPhysicalDeviceSurfaceSupportKHR(dev, u32(i), surface, &supported) or_return
		if bool(supported) {
			#partial switch props.deviceType {
			case .DISCRETE_GPU:   rank = 5
			case .INTEGRATED_GPU: rank = 4
			case .VIRTUAL_GPU:    rank = 3
			case .CPU:            rank = 2
			case:                 rank = 1
			}
			return rank, u32(i), portability, present_wait, .SUCCESS
		}
	}
	return 0, 0, false, false, .SUCCESS
}

@(private = "package")
create_device :: proc(h: ^Host, needs_portability_subset, present_wait: bool) -> vk.Result {
	res := create_vk_device(h, needs_portability_subset, present_wait)
	// Drop the optional present pair only when the driver rejects it; other errors propagate.
	if present_wait && (res == .ERROR_EXTENSION_NOT_PRESENT || res == .ERROR_FEATURE_NOT_PRESENT) {
		log.warnf("retrying Vulkan device creation without present_id/present_wait: %v", res)
		res = create_vk_device(h, needs_portability_subset, false)
	}
	return res
}

@(private = "file")
create_vk_device :: proc(h: ^Host, needs_portability_subset, present_wait: bool) -> vk.Result {
	priority: f32 = 1.0
	queue_info := vk.DeviceQueueCreateInfo {
		sType            = .DEVICE_QUEUE_CREATE_INFO,
		queueFamilyIndex = h.family,
		queueCount       = 1,
		pQueuePriorities = &priority,
	}
	dev_exts := [4]cstring{0 = vk.KHR_SWAPCHAIN_EXTENSION_NAME}
	dev_ext_count := u32(1)
	if needs_portability_subset {
		dev_exts[dev_ext_count] = vk.KHR_PORTABILITY_SUBSET_EXTENSION_NAME
		dev_ext_count += 1
	}
	if present_wait {
		dev_exts[dev_ext_count] = vk.KHR_PRESENT_ID_EXTENSION_NAME
		dev_exts[dev_ext_count + 1] = vk.KHR_PRESENT_WAIT_EXTENSION_NAME
		dev_ext_count += 2
	}
	present_id := vk.PhysicalDevicePresentIdFeaturesKHR{sType = .PHYSICAL_DEVICE_PRESENT_ID_FEATURES_KHR, presentId = true}
	present_wait_features := vk.PhysicalDevicePresentWaitFeaturesKHR {
		sType       = .PHYSICAL_DEVICE_PRESENT_WAIT_FEATURES_KHR,
		pNext       = &present_id,
		presentWait = true,
	}
	features2 := vk.PhysicalDeviceFeatures2{sType = .PHYSICAL_DEVICE_FEATURES_2, pNext = &present_wait_features}
	dev_info := vk.DeviceCreateInfo {
		sType                   = .DEVICE_CREATE_INFO,
		queueCreateInfoCount    = 1,
		pQueueCreateInfos       = &queue_info,
		enabledExtensionCount   = dev_ext_count,
		ppEnabledExtensionNames = &dev_exts[0],
	}
	if present_wait do dev_info.pNext = &features2
	device: vk.Device
	if r := vk.CreateDevice(h.physical, &dev_info, nil, &device); r != .SUCCESS {
		if !(present_wait && (r == .ERROR_EXTENSION_NOT_PRESENT || r == .ERROR_FEATURE_NOT_PRESENT)) {
			log.errorf("vkCreateDevice failed: %v (present_wait=%v)", r, present_wait)
		}
		return r
	}
	h.device = device
	// Load per-device vtable without overwriting global vk.* device procedure pointers.
	vk.load_proc_addresses_device_vtable(h.device, &h.vtable)
	if h.vtable.GetDeviceQueue == nil || h.vtable.DestroyDevice == nil {
		log.error("Vulkan device vtable missing GetDeviceQueue or DestroyDevice")
		return .ERROR_INITIALIZATION_FAILED
	}
	h.vtable.GetDeviceQueue(h.device, h.family, 0, &h.queue)
	if h.queue == nil {
		log.error("vkGetDeviceQueue returned nil queue")
		return .ERROR_INITIALIZATION_FAILED
	}
	h.present_wait = present_wait
	log.debugf("Vulkan logical device created: family=%d ext_count=%d present_wait=%v", h.family, dev_ext_count, present_wait)
	return .SUCCESS
}
