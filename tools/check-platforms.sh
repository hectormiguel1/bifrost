#!/usr/bin/env bash
# Compile real objects without invoking a cross-linker or running foreign binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
# Compiler intermediates stay under this checkout's build/, not /tmp.
mkdir -p build/tmp
export TMPDIR="$PWD/build/tmp" TEMP="$PWD/build/tmp" TMP="$PWD/build/tmp"
odin=${ODIN:-odin}
flags=(-vet -strict-style -warnings-as-errors -ignore-unused-defineables -build-mode:obj)
# desktop imports shared:hocon. These packages reach desktop.
shared=(-collection:shared=vendor)
tests=(-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true)
targets=(darwin_arm64 darwin_amd64 windows_amd64 windows_i386)
if (( $# )); then targets=("$@"); fi
for target in "${targets[@]}"; do
    out="build/objects/$target"
    mkdir -p "$out"
    echo "Compiling $target"
    args=("${flags[@]}" "-target:$target")
    ext=o
    if [[ "$target" == darwin_* ]]; then
        # Metal is experimental; check only, no object emit.
        for pkg in examples/metal tests/metal; do
            "$odin" check "$pkg" "-target:$target" -vet -strict-style -thread-count:2
        done
    fi
    glfw=()
    if [[ "$target" == windows_* ]]; then
        ext=obj
        glfw=(-define:GLFW_SHARED=true)
        "$odin" test examples/dxvk_probe "${args[@]}" "${tests[@]}" -out:"$out/d3d11.$ext"
        "$odin" test examples/d3d9 "${args[@]}" "${tests[@]}" -all-packages "${shared[@]}" -out:"$out/d3d9.$ext"
    fi
    for name in counter studio viewport decorations; do
        "$odin" build "examples/$name" "${args[@]}" "${shared[@]}" -out:"$out/$name.$ext"
    done
    "$odin" test tests "${args[@]}" "${tests[@]}" -all-packages "${shared[@]}" -define:BIFROST_GPU=true \
        -define:BIFROST_WSI=true "${glfw[@]}" -out:"$out/tests.$ext"
done
