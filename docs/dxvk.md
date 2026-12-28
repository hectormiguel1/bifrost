# D3D9 models in a Vulkan window

The application makes normal D3D9 calls. DXVK translates the shaders and draws into a render-target texture. Bifröst samples the texture's backing `VkImage` directly, draws the UI in the same window pass and calls `vkQueuePresentKHR`. The [working client](../examples/d3d9/main.odin) has a depth buffer, a persistent vertex buffer, compiled Shader Model 3 shaders and drag-to-rotate controls.

## Linux with DXVK Native

[DXVK Native](https://github.com/doitsujin/dxvk/tree/v3.2.1#dxvk-native) exposes D3D9 in a Linux shared library. The sample uses `build/libdxvk_d3d9.a` when present at compile time. Otherwise it loads `libdxvk_d3d9.so.0` at runtime. Both paths pass a hidden GLFW window as the native handle. The library needs its GLFW backend enabled and the same shared GLFW as the app. This route runs directly on Linux without Wine.

The optional helper clones the pinned DXVK 3.2.1 sources and submodules into `build/dxvk-native/`. It builds D3D9 and its dependencies, placing the shared library, static archive and DXVK license in `build/`. It needs Git, a C++ toolchain, Meson, Ninja, glslang, pkg-config and GLFW development files. No system installation is performed.

```sh
tools/build-dxvk.sh
odin run examples/d3d9 -o:speed -out:build/d3d9
odin test examples/d3d9 -all-packages -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:build/d3d9-tests
```

The sample selects `DXVK_WSI_DRIVER=GLFW` when unset and rejects a conflicting selection. For an existing install, make the shared library visible to the loader instead of running the helper. With a local build, `tools/verify.sh full` also checks this client with AddressSanitizer.

### Intel hardware lane (opt-in)

`BIFROST_GPU_ICD=/abs/path/intel_icd.x86_64.json tools/verify.sh full` runs the full gate on that Intel ICD. The script reruns itself inside a private nested KWin (`--virtual --xwayland`) with `env -i`, a private D-Bus and private XDG directories. Its own Xwayland serves the suites, and the normal headless checks and LeakSanitizer exit checks run unchanged. On the portable Xvfb lane, the caller selects the Vulkan driver. Earlier Mesa lavapipe runs passed the rendering tests but reported leaks. The full leak check passed on Intel hardware.

- Linux and `full` only. Other values exit 2 before any session starts. The ICD must be an absolute path to an existing file, and `build/libdxvk_d3d9.so.0` must exist so the DXVK stages run. The required tools are `kwin_wayland`, `dbus-run-session`, `Xwayland`, `setsid`, `vulkaninfo`, `timeout`, `ps`, `awk`, `xauth`, `mcookie`, `ss`, `python3`.
- The session refuses (exit 1) when its display equals the caller's `DISPLAY`, or when `vulkaninfo` lists any device that is not Intel. A `vulkaninfo` query over 60 s, or a session still running after 2 h (six stage limits), fails with a message and the session's processes are stopped.
- The exit status is the inner `verify.sh full` status. KWin's exit code is not used. A session that never starts or never runs the inner command fails.
- Logs stay in `build/verify-hw-XXXXXX/` as `kwin-session.log`, `xwayland.log`, `vulkan-summary.txt` and `inner.status`. The suites write `build/*.log` as usual.
- Only Intel Vulkan on Linux is covered. macOS, Windows and other GPUs are not.

## Windows and Wine

Use a Windows developer prompt with the Odin SDK and Vulkan driver installed. Extract the matching architecture's files from the [DXVK release](https://github.com/doitsujin/dxvk/releases/tag/v3.2.1). For D3D9, put just that release's `d3d9.dll` beside the executable. Keep system DLLs untouched.

```powershell
New-Item -ItemType Directory -Force build/d3d9
Copy-Item ./dxvk-3.2.1/x64/d3d9.dll build/d3d9/
odin build examples/d3d9 -vet -strict-style -o:speed -out:build/d3d9/viewer.exe
./build/d3d9/viewer.exe
odin test examples/d3d9 -all-packages -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:build/d3d9/check.exe
```

With a 32-bit client use x86 SDK libraries and the `x32` DLL. Under Wine use the Windows build and select that local DLL with `WINEDLLOVERRIDES='d3d9=n' wine build/d3d9/viewer.exe`. Check the DXVK log for the actual version. A native Microsoft D3D9 device cannot provide the DXVK interop interfaces.

On both platforms the test renders two angles with a Bifröst overlay and checks its color, model pixels, background and changed pixels. It then reuses the device and image for five Vulkan presentations, including an image rebind and a window resize. Readback is confined to the tests.

## Reusable `d3d9` package

Initialize GLFW on the main thread with `host.acquire_glfw`. Call `d3d9.open` on that thread and pair it with `d3d9.close` before `host.release_glfw`. The device owns the hidden window and backbuffer. Opening the device resets GLFW window hints to defaults. On Linux the shared library stays loaded for the process lifetime to avoid repeated loader allocations. Windows unloads the DLL on close.

Create targets with `target_init` and bracket each scene with `begin` and `end`. Targets borrow their device. Destroy every target with `target_destroy` before closing the device. With live targets, `close` returns false and releases nothing. Check `Device.error` or `Target.error` when a call fails. The depth format is D24S8 with D16 as a fallback when the adapter rejects D24S8.

**Keep sampled images stable.** Before `Direct3DCreate9`, `open` prepends `dxvk.enableMemoryDefrag = False` to the process's `DXVK_CONFIG` unless you already specified the option. The setting survives close. Windows builds reject a newly assembled value of 260 UTF-8 bytes or more. For borrowed devices, set the option before creating the device. Avoid sampling a D3D render target while it is still bound, since DXVK could replace its image under an existing Vulkan view.

The [model example](../examples/d3d9/model/model.odin) uses the typed [D3D9 bindings](../d3d9/api.odin). Check each HRESULT before using a returned pointer. A successful COM acquisition needs a matching release.

## Ownership

| Object | Owner and lifetime |
| --- | --- |
| D3D9 device and texture | Client keeps both live. The adapter retains COM references acquired by `QueryInterface`. |
| Vulkan instance, physical device, logical device and queue | DXVK owns these. `dxvk.open_d3d9` borrows them from the live D3D9 device. |
| Render-target `VkImage` | DXVK texture owns the backing storage. `dxvk.Sample` owns only its texture reference, Vulkan image view and sampler. |
| Window `VkSurfaceKHR` | Created by the host on the borrowed instance. Destroy after closing the presenter, before dropping the device. |
| Window swapchain | Exactly one presenter. In the example Bifröst owns it. When the application already presents, record into its pass with [gpu](embedding.md) instead. |

A D3D9 surface or texture is an image resource. A Vulkan window surface is a presentation endpoint. The bridge uses the image for composition and the surface for one swapchain. The client never calls D3D9 `Present` in this example. The hidden 1×1 D3D9 window satisfies device creation. The visible window belongs to the Vulkan presenter.

DXVK exports its own device through [ID3D9VkInteropDevice](https://github.com/doitsujin/dxvk/blob/v3.2.1/src/d3d9/d3d9_interfaces.h). This interface cannot inject an independently created `VkDevice` into D3D9. Two logical devices on the same GPU do not share handles. If the engine already owns the Vulkan swapchain, integrate both clients on the exported device or supply a separate, explicit external-memory synchronization scheme.

## Connect an existing client

1. Call `dxvk.open_d3d9(&device, d3d9_device)` with a live in-process `IDirect3DDevice9` or `IDirect3DDevice9Ex`. Check the returned HRESULT. Use `dxvk.open` for a D3D11 device. Keep the structs at stable addresses.
2. Resolve Vulkan procedures through the same Vulkan loader as the client. Load a `vk.Device_VTable` for `device.device`. To let Bifröst present, create the window surface on `device.instance`. The graphics queue family must support that surface and the device must have the swapchain extension enabled.
3. Choose a single-sample, sampled 2D texture with RGBA8 or BGRA8 UNORM format. The example uses `D3DUSAGE_RENDERTARGET`, `D3DFMT_A8R8G8B8` and `D3DPOOL_DEFAULT`. Call `dxvk.open_sample(&sample, &device, &api, texture)`. The first mip and layer are exposed directly.
4. Pass `dxvk.present_handles(&device, &api, surface, resolve)` and `images := [?]vk.DescriptorImageInfo{sample.image}` to `desktop.attach`. Keep the slice alive and use `ui.image(root, 1, style)` where the client output should appear. For an engine-owned renderer use `dxvk.gpu_handles(&device, &api, memory)` with `gpu.init`.
5. Each frame, finish the client's D3D draws. Call `dxvk.begin_sample` before Vulkan uses the image. After the UI submission and queue unlock call `dxvk.end_sample`, including when the frame requests a swapchain rebuild. D3D can then use the image again.

```odin
// Called after EndScene. Handle resize and retry results in the outer loop.
draw_ui :: proc(app: ^desktop.App, sample: ^dxvk.Sample, view: desktop.View, model: rawptr) -> vk.Result {
    dxvk.begin_sample(sample) or_return
    result := desktop.frame(app, view, model)
    dxvk.end_sample(sample) or_return
    return result
}
```

`begin_sample` transitions the image from DXVK's layout to a distinct working layout and flushes DXVK's command stream. The distinct layout makes DXVK prepare outstanding work. After Bifröst submits and releases the queue lock, `end_sample` transitions back to DXVK's original layout and flushes again. DXVK orders both transitions on the same queue. The queue lock serializes queue access, but does not synchronize image memory or stop another thread from making D3D calls. Run D3D draws, `begin_sample` and `end_sample` on one thread per device, or protect them with the application's device lock. [DXVK implementation](https://github.com/doitsujin/dxvk/blob/v3.2.1/src/d3d9/d3d9_interop.cpp)

The presenter takes DXVK's submission lock around submit, present and queue drain. For manual submissions, use `dxvk.lock` and `dxvk.unlock` around direct queue operations only. Never call D3D methods, flush, begin or end a sample, or nest presenter calls while holding that lock. This can deadlock. Keep D3D draws and sample handoff calls on one thread per device, or serialize them with the application's device lock.

To replace the target, open another sample, call `desktop.set_image(&app, 1, next.image)` between frames, then retire the previous sample. The desktop call waits on the previous UI submission. Other users retire their own work. Tear down the app before `dxvk.close_sample`, destroy the surface, then `dxvk.close` and release the client's objects. Before a D3D9 `Reset`, rebind the UI slot or close the app, wait for its submission to retire, and close every `Sample` and `Texture`. Reopen them after a successful reset. Recreate bindings after other resource changes.

For other formats or render passes, `open_texture`, `image_info`, `transition_image` and `flush` expose the lower-level operations. Check format, usage, sample count and subresource range before creating views. The returned layout is the resource's default after flushing. The host must restore it before D3D reuse.

## Compatibility checks

- On Linux x86-64, DXVK Native 3.2.1 with GLFW passed on Intel Vulkan and Mesa lavapipe. The Intel tests also passed on native Wayland with X11 disabled. Validation and sanitizer runs included a real model, sampled image and presentation.
- Windows x64 builds under Wine ran the D3D9 tests with [3.0](https://github.com/doitsujin/dxvk/releases/tag/v3.0), [3.1](https://github.com/doitsujin/dxvk/releases/tag/v3.1) and [3.2.1](https://github.com/doitsujin/dxvk/releases/tag/v3.2.1). The latest of those was exercised on both Intel Vulkan and x86-64 lavapipe.
- The Windows x86 client passed on Intel with DXVK 3.2.1. The local 32-bit lavapipe stack crashed in LLVM 23.1 during shader compilation. Running that same executable under Wine 11 WoW64 with 64-bit lavapipe passed with `DXVK_CONFIG='dxvk.enableDescriptorHeap = False; dxvk.enableDescriptorBuffer = False'`. This selects the legacy binding model and avoids a host-pointer import validation error seen during DXVK heap creation. This workaround was specific to the software-driver test. [DXVK options](https://github.com/doitsujin/dxvk/blob/v3.2.1/dxvk.conf)
- On macOS, use the native Vulkan viewer through MoltenVK. [DXVK's published driver requirements](https://github.com/doitsujin/dxvk/wiki/Driver-support) include transform feedback. The [MoltenVK extension list](https://github.com/KhronosGroup/MoltenVK/blob/main/Docs/MoltenVK_Runtime_UserGuide.md) does not advertise that extension. No claim of DXVK 3.x compatibility on macOS is made.

## D3D11 probe

The [D3D11 test](../examples/dxvk_probe/probe_test.odin) exercises the opposite direction. D3D11 clears the texture, Vulkan writes a UI quad directly into it, then D3D11 checks both colors by reading a staging resource. It uses [IDXGIVkInteropDevice and IDXGIVkInteropSurface](https://github.com/doitsujin/dxvk/blob/v3.2.1/src/dxgi/dxgi_interfaces.h). Place the matching `d3d11.dll` and `dxgi.dll` beside the test executable and run

```powershell
odin test examples/dxvk_probe -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:build/d3d9/probe.exe
```

Under Wine, use `WINEDLLOVERRIDES='d3d11,dxgi=n'` for this probe.
