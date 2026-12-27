#!/bin/sh
# Rebuild the portable Vulkan 1.0 shaders. MSL translation is optional.
set -eu
cd "$(dirname "$0")/.."

compile() {
    src=$1
    out=$2
    shift 2
    glslc --target-env=vulkan1.0 -O "$@" "$src" -o "$out"
    spirv-val --target-env vulkan1.0 "$out"
    if [ "${BIFROST_MSL:-0}" = 1 ]; then
        mkdir -p build/apple
        spirv-cross "$out" --msl --msl-version 20100 --output "build/apple/$(basename "$out" .spv).metal"
    fi
}

for src in gpu/shaders/quad.vert gpu/shaders/quad.frag examples/viewport/model/model.vert examples/viewport/model/model.frag; do
    compile "$src" "$src.spv"
done
compile gpu/shaders/quad.frag gpu/shaders/image.frag.spv -DSAMPLED_IMAGE
