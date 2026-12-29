# Contributing to Bifröst

## Report a bug

A small reproducer is enough to [open an issue](https://github.com/hectormiguel1/bifrost/issues/new). Tell us what you expected, what happened, which revision you used, your OS and the output of `odin version`. Remove private data from examples and logs.

For a drawing bug, include a screenshot, GPU and driver, window system and display scale. Identify both the window host and renderer. For a browser issue include the browser version and whether the playground selected WebGPU or WebGL 2. For Metal include the macOS version, target pixel format and any shader or pipeline error.

## Send a patch

Branch from `next` and open your pull request against `next`. We merge release changes into `main` by pull request. Discuss public API changes in an issue first. For a bug fix, add a test that fails on the old code. For documentation, check the links and run any examples you change.

We welcome AI-generated code, documentation and bug reports. If you submit a patch, you're responsible for it. Review the entire diff, run the tests yourself and be ready to explain your choices, including what happens on failure and who owns any new resources. We may review unverified patches more closely or decline them pending validation.

Include the commands you ran, the results and anything you couldn't check in the pull request.

## Package boundaries

Add features and tests to the [package that owns the behavior](README.md#packages). Helpers that operate on elements can import `view` directly. Keep the root [bifrost.odin](bifrost.odin) as the public entry point for those helpers. A type alias there lets both import paths use the same model.

## Testing

Use the [matching Odin SDK](README.md#quick-start). Set `ODIN` to choose a compiler for the scripts. For the desktop suite, follow the [Vulkan setup](README.md#platform-support) and install SDL3 development files for the second host. Start with the affected package and the display-independent suite.

```sh
odin test layout -vet -strict-style
tools/verify.sh unit
```

For [WebGPU changes](tests/webgpu/README.md), check the draw list, offscreen pixels and browser example. For playground changes, run `tools/playground.sh build` and `node tests/webgpu/playground.mjs`. Commit the matching browser assets under `docs/` with the sources. GitHub Pages serves this directory from `next`.

For [experimental Metal](tests/metal/README.md), run the pixel test and window example on a Mac. The Darwin checks in `tools/check-platforms.sh` type-check both programs without compiling the shader or exercising a Metal device.

For Vulkan rendering or presentation changes, run `tools/verify.sh full` on Linux. It checks shaders, synchronization, memory use and coverage. Install Xvfb, xauth, mcookie, SPIR-V Tools, the Khronos validation layer, Python 3 and GDB with Python support. Use `tools/verify.sh live` for just the graphics checks and `tools/check-platforms.sh` to cross-compile Windows and macOS objects.

For [DXVK](docs/dxvk.md#linux-with-dxvk-native), build the local library and set `BIFROST_DXVK=1`. To run the full suite on an Intel GPU in a private KWin session, set `BIFROST_GPU_ICD` to the absolute path of the Intel ICD JSON file. This requires KWin, Xwayland, D-Bus, Vulkan tools and `build/libdxvk_d3d9.so.0`. Look in `build/verify-hw-*/` for session logs.

For [performance changes](docs/performance.md), compare the same workload and build flags on the same machine. Check the output as well as the timings.
