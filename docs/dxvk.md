# D3D9 models in a Vulkan window

The [D3D9 viewer](../examples/d3d9/main.odin) draws a model into a texture through DXVK. Bifröst samples the same `VkImage`, draws the controls over it and presents the window once. The model stays on the GPU.

The D3D9 viewer and the `d3d9` package build only on Windows and Linux. On macOS, use the [Vulkan viewer](../examples/viewport/main.odin) with MoltenVK. DXVK has [additional driver requirements](https://github.com/doitsujin/dxvk/wiki/Driver-support).

## Linux with DXVK Native

Install Git, g++ with its static `libstdc++` and `libgcc` archives, GNU binutils (`ld`, `ar`, `objcopy`), Meson, Ninja, glslang, pkg-config, and the GLFW and SDL3 development files. The helper builds [DXVK Native 3.2.1](https://github.com/doitsujin/dxvk/tree/v3.2.1#dxvk-native) under `build/` with both native WSI backends enabled.

```sh
tools/build-dxvk.sh
odin run examples/d3d9 -collection:shared=vendor -o:speed -out:build/d3d9
```

The helper writes `build/libdxvk_d3d9_sdl3.a` with both GLFW and SDL3 backends, keeps the shared `build/libdxvk_d3d9.so.0`, and copies DXVK's license to `build/DXVK-LICENSE.txt`. On Linux, `d3d9.SDL3_WSI` is false only when the legacy `build/libdxvk_d3d9.a` archive is linked. The SDL3 archive and the shared library both take SDL3 WSI. With the legacy archive, the app still links statically, but `d3d9.open` refuses. Either static archive lets the app run without the DXVK shared library. Without an archive, `d3d9` loads `libdxvk_d3d9.so.0` by name, so put `build/` on `LD_LIBRARY_PATH`.

Pair each opener with its driver. `d3d9.open` uses `SDL3`, and `d3d9_glfw.open` in `d3d9/glfw` uses `GLFW`. `d3d9.open_with` takes the driver name for a custom WSI backend. If `DXVK_WSI_DRIVER` is unset or empty, each opener sets it for the process. A failed open restores the previous value. A successful open leaves the choice in place after close. An explicit, conflicting driver makes the open fail. Start SDL video before `open`, or it refuses. The device then owns a hidden 1×1 SDL window. After the last target is destroyed, `close` destroys that window and releases the video reference acquired by `open`. Do not change the variable while a device is live. A self-built DXVK needs both native backends for the SDL3 path, and the GLFW path needs the same shared GLFW library as the app.

## Windows and Wine

Use a Windows developer prompt with the Odin SDK and Vulkan driver installed. Extract the matching architecture's files from the [DXVK release](https://github.com/doitsujin/dxvk/releases/tag/v3.2.1). For D3D9, put just that release's `d3d9.dll` beside the executable. Keep system DLLs untouched. The viewer opens an SDL3 window, so make `SDL3.lib` available to the linker and copy `SDL3.dll` beside the executable too.

```powershell
New-Item -ItemType Directory -Force build/d3d9
Copy-Item ./dxvk-3.2.1/x64/d3d9.dll build/d3d9/
odin build examples/d3d9 -collection:shared=vendor -vet -strict-style -o:speed -out:build/d3d9/viewer.exe
./build/d3d9/viewer.exe
```

For a 32-bit client, use the x86 SDK libraries and the `x32` DLL. Under Wine, run `WINEDLLOVERRIDES='d3d9=n' wine build/d3d9/viewer.exe`. If `dxvk.open_d3d9` fails, check which `d3d9.dll` the process loaded. Microsoft's DLL does not expose `ID3D9VkInteropDevice`.

## Reusable `d3d9` package

For the GLFW path, import `d3d9/glfw` and initialize GLFW on the main thread with `host_glfw.acquire_glfw` from `host/glfw`. Call `d3d9_glfw.open` on that thread and pair it with `d3d9.close` before `host_glfw.release_glfw`. For the SDL3 path, follow the [Linux setup](#linux-with-dxvk-native) and call `d3d9.open` on the SDL main thread. In both cases, the device owns the hidden window and backbuffer. `d3d9_glfw.open` resets GLFW window hints to defaults after it creates its window. On Linux, a dynamically loaded `libdxvk_d3d9.so.0` stays loaded for the process lifetime, because unloading it leaves a libstdc++ emergency-pool allocation that LeakSanitizer reports. Windows unloads the DLL on close.

Create targets with `target_init` and bracket each scene with `begin` and `end`. Targets borrow their device. Destroy every target with `target_destroy` before closing the device. With live targets, `close` returns false and releases nothing. Check `Device.error` or `Target.error` when a call fails. The depth format is D24S8 with D16 as a fallback when the adapter rejects D24S8.

**Keep sampled images stable.** Before `Direct3DCreate9`, both openers prepend `dxvk.enableMemoryDefrag = False` to the process's `DXVK_CONFIG`. They skip the prepend only when a global entry before the first `[section]` header already sets the option. Entries after a section header apply to that executable alone, so they do not suppress the default. Your text follows the default verbatim, so an active section can still override it. The setting survives close. Windows builds reject a newly assembled value of 260 UTF-8 bytes or more. For a D3D9 device created outside this package, set `dxvk.enableMemoryDefrag = False` in `DXVK_CONFIG` or `dxvk.conf` before its `Direct3DCreate9` call. `dxvk.open_d3d9` does not set it. Avoid sampling a D3D render target while it is still bound, since DXVK could replace its image under an existing Vulkan view.

The [model example](../examples/d3d9/model/model.odin) uses the typed [D3D9 bindings](../d3d9/api.odin). Check each HRESULT before using a returned pointer. A successful COM acquisition needs a matching release.

## Ownership

| Object | Owner and lifetime |
| --- | --- |
| D3D9 device and texture | Client keeps both live. `dxvk.open_d3d9`, `open_texture` and `open_sample` each hold a COM reference from `QueryInterface`, released by `dxvk.close`, `close_texture` and `close_sample`. |
| Vulkan instance, physical device, logical device and queue | DXVK owns these. `dxvk.open_d3d9` borrows them from the live D3D9 device. |
| Render-target `VkImage` | DXVK texture owns the backing storage. `dxvk.Sample` owns only its texture reference, Vulkan image view and sampler. |
| Window `VkSurfaceKHR` | Created by the host on the borrowed instance. Destroy after closing the presenter and before `dxvk.close`. |
| Window swapchain | Exactly one presenter. In the example Bifröst owns it. When the application already presents, record into its pass with [gpu](embedding.md) instead. |

In the example, a hidden 1×1 window satisfies D3D9 device creation. Only the Vulkan presenter draws to the visible window. Skip D3D9 `Present`.

Use the device exported by [ID3D9VkInteropDevice](https://github.com/doitsujin/dxvk/blob/v3.2.1/src/d3d9/d3d9_interfaces.h). Two logical devices on the same GPU still have separate handles. An engine with its own device needs explicit memory sharing and synchronization to use the image across devices.

## Connect an existing client

1. Call `dxvk.open_d3d9(&device, d3d9_device)` with a live in-process `IDirect3DDevice9` or `IDirect3DDevice9Ex`. Check the returned HRESULT. Use `dxvk.open` for a D3D11 device. Keep the structs at stable addresses.
2. Resolve Vulkan procedures through the same Vulkan loader as the client. Load a `vk.Device_VTable` for `device.device`. To let Bifröst present, create the window surface on `device.instance`. The graphics queue family must support that surface and the device must have the swapchain extension enabled.
3. Choose a single-sample, sampled 2D texture with RGBA8 or BGRA8 UNORM format. The example uses `D3DUSAGE_RENDERTARGET`, `D3DFMT_A8R8G8B8` and `D3DPOOL_DEFAULT`. Call `dxvk.open_sample(&sample, &device, &api, texture)`. The first mip and layer are exposed directly.
4. Call `desktop.attach` with the SDL3 window, `dxvk.present_handles(&device, &api, surface, resolve)`, a root `bifrost.Style`, and `images := [?]vk.DescriptorImageInfo{sample.image}` passed as `images[:]`. Keep the slice alive and use `ui.image(root, 1, style)` where the client output should appear. For an engine-owned renderer use `dxvk.gpu_handles(&device, &api, memory)` with `gpu.init`.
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

### Synchronization and reset

`begin_sample` changes the image layout and flushes pending D3D work. After submission, `end_sample` restores DXVK's layout and flushes again. Keep drawing and both handoff calls on one thread per device, or guard them with your application's device lock. See [DXVK's interop code](https://github.com/doitsujin/dxvk/blob/v3.2.1/src/d3d9/d3d9_interop.cpp).

The presenter locks the queue for submission, presentation and draining. For manual submissions, bracket only the queue operations with `dxvk.lock` and `dxvk.unlock`. Calling the presenter while holding that same lock can deadlock.

To change targets between frames, open the new sample and call `desktop.set_image(&app, 1, next.image)`. It waits for the previous UI submission. Wait for any other users before closing the old sample.

Before D3D9 `Reset`, rebind the UI slot or close the app, wait for outstanding work and close every `Sample` and `Texture`. Reopen them after a successful reset. On shutdown, close the app and samples, destroy the surface, call `dxvk.close` and release the client's objects.

For other formats or render passes, `open_texture`, `image_info`, `transition_image` and `flush` expose the lower-level operations. Check format, usage, sample count and subresource range before creating views. The returned layout is the resource's default after flushing. The host must restore it before D3D reuse.

## Drawing into a D3D11 texture

The [D3D11 example](../examples/dxvk_probe/probe_test.odin) reverses the handoff. D3D11 clears the texture, Vulkan writes a UI quad directly into it, then D3D11 checks both colors by reading a staging resource. It uses [IDXGIVkInteropDevice and IDXGIVkInteropSurface](https://github.com/doitsujin/dxvk/blob/v3.2.1/src/dxgi/dxgi_interfaces.h). Place the matching `d3d11.dll` and `dxgi.dll` beside the test executable.

```powershell
odin test examples/dxvk_probe -vet -strict-style -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:build/d3d9/probe.exe
```

Under Wine, use `WINEDLLOVERRIDES='d3d11,dxgi=n'` for this probe.
