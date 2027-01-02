#!/usr/bin/env bash
# Fail on any Odin compiler warning in a Bifrost package, on every target. Each package runs without defines and with
# the live defines: tests sit behind #config(BIFROST_WSI, ...) and similar switches, and some warnings appear in one mode only.
set -euo pipefail
cd "$(dirname "$0")/.."
# Compiler intermediates stay under this checkout's build/, not /tmp.
mkdir -p build/tmp
export TMPDIR="$PWD/build/tmp" TEMP="$PWD/build/tmp" TMP="$PWD/build/tmp"
odin=${ODIN:-odin}
targets=(linux_amd64 darwin_arm64 darwin_amd64 windows_amd64 windows_i386)
if (( $# )); then targets=("$@"); fi
flags=(-no-entry-point -vet -strict-style -warnings-as-errors -ignore-unused-defineables -thread-count:2)
live=(-define:BIFROST_GPU=true -define:BIFROST_WSI=true -define:BIFROST_X11=true -define:BIFROST_D3D9_LIVE=true -define:BIFROST_D3D9_GLFW_LIVE=true)
# Packages that reach desktop, which imports shared:hocon.
shared_pkgs=" desktop desktop/glfw examples/collection examples/counter examples/d3d9 examples/decorations examples/frame_bench examples/studio examples/updates examples/viewer examples/viewport tests "
# Tracked and untracked sources on disk; a tracked file deleted from disk is skipped. bash 3.2 has no mapfile.
pkgs=()
while IFS= read -r pkg; do pkgs+=("$pkg"); done < <(
    git ls-files --cached --others --exclude-standard '*.odin' | while IFS= read -r f; do
        if [[ -f $f ]]; then dirname "$f"; fi
    done | sort -u)
(( ${#pkgs[@]} > 0 )) || { echo 'check-warnings: no Odin packages found' >&2; exit 1; }
checks=0
failed=0
# Every check runs; compiler output prints only for a failing one.
run() {
    local label=$1 out
    shift
    checks=$((checks + 1))
    if out=$("$odin" check "$@" 2>&1); then return 0; fi
    printf 'FAIL %s\n%s\n' "$label" "$out"
    failed=$((failed + 1))
}
for target in "${targets[@]}"; do
    for pkg in "${pkgs[@]}"; do
        # desktop imports shared:hocon; only the packages that reach desktop get its collection.
        coll=""
        if [[ $shared_pkgs == *" $pkg "* ]]; then coll=-collection:shared=vendor; fi
        run "$pkg target=$target mode=default" "$pkg" "-target:$target" "${flags[@]}" ${coll:+"$coll"}
        run "$pkg target=$target mode=live" "$pkg" "-target:$target" "${flags[@]}" "${live[@]}" ${coll:+"$coll"}
    done
done
if (( $# == 0 )); then
    run 'examples/web target=js_wasm32 mode=default' examples/web -target:js_wasm32 "${flags[@]}"
    run 'examples/playground target=js_wasm32 mode=default' examples/playground -target:js_wasm32 "${flags[@]}"
fi
if (( failed > 0 )); then
    echo "check-warnings: $failed of $checks checks failed"
    exit 1
fi
echo "check-warnings: $checks checks, no warnings"
