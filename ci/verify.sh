#!/usr/bin/env bash
# Bifrost CI gate for the Debian trixie container (lavapipe only, no network).
# Runs from any cwd. Skipped here: full mode/coverage, native macOS/Windows
# runtime, hardware Vulkan, DXVK.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

if [ -n "${CI:-}" ]; then ODIN="${ODIN:-/opt/odin/odin}"; else ODIN="${ODIN:-odin}"; fi
export ODIN

mkdir -p build
WORK="$(mktemp -d "$ROOT/build/ci-verify.XXXXXX")"
cleanup() { rm -rf -- "$WORK"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$WORK/tmp" "$WORK/run"
chmod 0700 "$WORK/run"
export TMPDIR="$WORK/tmp" TEMP="$WORK/tmp" TMP="$WORK/tmp"
export XDG_RUNTIME_DIR="$WORK/run"

git_head="$(git rev-parse HEAD)"
echo "==> git $git_head"
expected="$(head -n 1 odin-version.txt)"
actual="$("$ODIN" version 2>/dev/null | awk '{print $NF}')"
[ "$actual" = "$expected" ] || { echo "odin $actual != pinned $expected" >&2; exit 1; }
echo "==> odin $actual"

icds=(/usr/share/vulkan/icd.d/lvp_icd*.json)
[ -e "${icds[0]}" ] || { echo "no lavapipe ICD in /usr/share/vulkan/icd.d" >&2; exit 1; }
export VK_DRIVER_FILES="$(IFS=:; echo "${icds[*]}")"
echo "==> VK_DRIVER_FILES=$VK_DRIVER_FILES"

echo "==> tools/verify.sh live (DXVK off)"
BIFROST_DXVK=0 BIFROST_CI_OPENBOX=1 bash tools/verify.sh live

echo "==> tools/check-platforms.sh (native Linux vs cross objects)"
bash tools/check-platforms.sh

echo "==> spirv-val (checked-in SPIR-V)"
for shader in gpu/shaders/*.spv examples/viewport/model/*.spv; do
    spirv-val --target-env vulkan1.0 "$shader"
done

echo "==> tools/playground.sh build"
bash tools/playground.sh build

: "${WEBGPU_MODULE:=/opt/dawn/node_modules/webgpu/index.js}"
[ -f "$WEBGPU_MODULE" ] || { echo "missing WEBGPU_MODULE: $WEBGPU_MODULE" >&2; exit 1; }
export WEBGPU_MODULE
echo "==> node tests/webgpu/images.mjs"
node tests/webgpu/images.mjs
echo "==> node tests/webgpu/playground.mjs"
node tests/webgpu/playground.mjs

echo "PASS bifrost ci/verify.sh"
echo "skipped: full mode/coverage, native macOS/Windows runtime, hardware Vulkan, DXVK"
