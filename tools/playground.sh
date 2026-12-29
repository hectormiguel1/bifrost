#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
ODIN=${ODIN:-odin}
mode=${1:-check}

case "$mode" in
	check|build) ;;
	*)
		echo "Usage: tools/playground.sh [check|build]" >&2
		exit 2
		;;
esac

# Keep compiler scratch on disk under this checkout's build/.
mkdir -p build
tmp=$(mktemp -d "$PWD/build/playground.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" TMP="$tmp" TEMP="$tmp"

flags=(
	-target:js_wasm32
	-thread-count:2
	-vet
	-strict-style
)

if [[ "$mode" == check ]]; then
	echo "==> check examples/playground (js_wasm32)"
	"$ODIN" check examples/playground "${flags[@]}"
	exit 0
fi

odin_root=$("$ODIN" root)
for f in "$odin_root/core/sys/wasm/js/odin.js" "$odin_root/LICENSE" "text/LiberationSans-LICENSE.txt" "LICENSE" "webgpu/renderer.mjs"; do
	if [[ ! -f "$f" ]]; then
		echo "Missing required asset: $f" >&2
		exit 1
	fi
done

mkdir -p docs
echo "==> build examples/playground (js_wasm32)"
"$ODIN" build examples/playground "${flags[@]}" \
	-o:speed \
	-extra-linker-flags:"-z stack-size=8388608" \
	-out:"$tmp/playground.wasm"

cp "$odin_root/core/sys/wasm/js/odin.js" docs/odin.js
cp "$odin_root/LICENSE" docs/ODIN-LICENSE
cp text/LiberationSans-LICENSE.txt docs/LiberationSans-LICENSE.txt
cp LICENSE docs/Bifrost-LICENSE.txt
cp webgpu/renderer.mjs docs/webgpu.mjs
install -m 644 "$tmp/playground.wasm" docs/playground.wasm
echo "==> wrote docs/playground.wasm, docs/odin.js, docs/ODIN-LICENSE, docs/LiberationSans-LICENSE.txt, docs/Bifrost-LICENSE.txt, docs/webgpu.mjs"
