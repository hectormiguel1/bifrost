#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
tmp=$(mktemp -d "$PWD/build/tmp.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" TMP="$tmp" TEMP="$tmp"
odin=${ODIN:-odin}
sdk=$("$odin" root)
out=build/web
mkdir -p "$out/examples/web" "$out/webgpu"
"$odin" build examples/web -target:js_wasm32 -o:speed -vet -strict-style -thread-count:2 -out:"$out/examples/web/app.wasm"
cp "$sdk/core/sys/wasm/js/odin.js" "$sdk/vendor/wgpu/wgpu.js" examples/web/{index.html,app.mjs,main.mjs} "$out/examples/web/"
cp webgpu/renderer.mjs "$out/webgpu/"
cp LICENSE text/LiberationSans-LICENSE.txt "$out/"
cp "$sdk/LICENSE" "$out/Odin-LICENSE.txt"
echo "Serve $out on localhost or HTTPS and open /examples/web/"
