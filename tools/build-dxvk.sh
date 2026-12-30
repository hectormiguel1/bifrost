#!/usr/bin/env bash
# Optional Linux dependency for examples/d3d9. Keep it local to the build tree.
set -euo pipefail
cd "$(dirname "$0")/.."
version=3.2.1
commit=83247ae03db742faee609d31619a86dcdbfe0a3e
base="$PWD/build/dxvk-native"
source_dir="$base/source"
out="$base/out"
if [[ $(uname -s) != Linux ]]; then
    echo 'This helper builds DXVK Native for Linux.' >&2
    exit 1
fi
for tool in git meson ninja pkg-config; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
pkg-config --print-errors --exists glfw3 sdl3
mkdir -p "$base"
mkdir -p "$base/tmp"
export TMPDIR="$base/tmp" TMP="$base/tmp" TEMP="$base/tmp"
if [[ ! -d $source_dir/.git ]]; then
    git clone --depth 1 --branch "v$version" https://github.com/doitsujin/dxvk.git "$source_dir"
fi
if [[ $(git -C "$source_dir" rev-parse HEAD) != "$commit" ]]; then
    echo "Expected DXVK v$version in $source_dir" >&2
    exit 1
fi
git -C "$source_dir" submodule update --init --recursive --depth 1
meson_args=(--buildtype release \
    -Denable_d3d11=false -Denable_d3d10=false -Denable_d3d8=false -Denable_dxgi=false \
    -Dnative_glfw=enabled -Dnative_sdl2=disabled -Dnative_sdl3=enabled \
    -Dnative_xcb=disabled -Dnative_wayland=disabled)
if [[ -f $out/build.ninja ]]; then
    meson setup --reconfigure "$out" "${meson_args[@]}"
else
    meson setup "$out" "$source_dir" "${meson_args[@]}"
fi
ninja -C "$out" -j "${JOBS:-4}"
cp -L "$out/src/d3d9/libdxvk_d3d9.so.0" build/libdxvk_d3d9.so.0.new
mv -f build/libdxvk_d3d9.so.0.new build/libdxvk_d3d9.so.0

# Self-contained static archive for single-binary builds (bundles static libdisplay-info + libstdc++/libgcc
# and localizes internal C++ symbols so only D3D9/DXVK entry points are exported).
di_out="$base/out-di"
if [[ ! -f $di_out/build.ninja ]]; then
    meson setup "$di_out" "$source_dir/subprojects/libdisplay-info" --buildtype release \
        -Ddefault_library=static -Dpnp-ids=disabled
fi
ninja -C "$di_out" -j "${JOBS:-4}" libdisplay-info.a
stdcxx=$(g++ -print-file-name=libstdc++.a)
gcc_a=$(g++ -print-file-name=libgcc.a)
gcc_eh=$(g++ -print-file-name=libgcc_eh.a)
tmp=$(mktemp -d "$base/tmp/archive.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
ld -r -o "$tmp/dxvk_raw.o" "$out"/src/d3d9/libdxvk_d3d9.so.*.p/*.o \
    --start-group \
    "$out/subprojects/dxbc-spirv/libdxbc_spv.a" \
    "$out/src/dxvk/libdxvk.a" \
    "$out/src/util/libutil.a" \
    "$out/src/spirv/libspirv.a" \
    "$out/src/wsi/libwsi.a" \
    "$out/src/vulkan/libvkcommon.a" \
    "$di_out/libdisplay-info.a" \
    "$stdcxx" "$gcc_a" "$gcc_eh" \
    --end-group
printf 'Direct3DCreate9\nDirect3DCreate9Ex\nDirect3DCreate9On12\nDirect3DCreate9On12Ex\nDXVK_RegisterAnnotation\nDXVK_UnRegisterAnnotation\n' > "$tmp/keep.syms"
objcopy --keep-global-symbols="$tmp/keep.syms" "$tmp/dxvk_raw.o" "$tmp/dxvk_d3d9.o"
ar rcs "$tmp/libdxvk_d3d9_sdl3.a" "$tmp/dxvk_d3d9.o"
mv -f "$tmp/libdxvk_d3d9_sdl3.a" build/libdxvk_d3d9_sdl3.a

cp "$source_dir/LICENSE" build/DXVK-LICENSE.txt
echo 'DXVK Native ready (static build/libdxvk_d3d9_sdl3.a with GLFW + SDL3, shared build/libdxvk_d3d9.so.0).'
