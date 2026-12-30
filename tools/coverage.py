"""Measure Linux Odin line coverage. Requires GDB with Python support."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
IGNORE = {".git", ".support", "build", "tools", "docs", "examples", ".github", "graphs", "graphify-out", "metal", "webgpu"}


def check_dxvk_override():
    # Same rule and message as tools/verify.sh: when set, BIFROST_DXVK is exactly 0 or 1.
    value = os.environ.get("BIFROST_DXVK")
    if value is not None and value not in ("0", "1"):
        print(f"BIFROST_DXVK accepts only 0 or 1, got '{value}'", file=sys.stderr)
        raise SystemExit(2)


def dxvk_available():
    # Mirrors tools/verify.sh: Linux only; build/libdxvk_d3d9.so.0 unless BIFROST_DXVK is set to 1 or 0.
    if os.uname().sysname != "Linux":
        return False
    override = os.environ.get("BIFROST_DXVK")
    if override is not None:
        return override == "1"
    return (BUILD / "libdxvk_d3d9.so.0").is_file()


def measure(unit, hints=False):
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as folder:
        tree = Path(folder) / "src"
        # Symlinks are skipped: a dangling link at the root would otherwise abort the copy.
        shutil.copytree(ROOT, tree, ignore=lambda folder, names: [
            name for name in names
            if name in IGNORE or os.path.islink(os.path.join(folder, name))])
        files = []
        for path in sorted(tree.rglob("*.odin")):
            if path.name.endswith("_test.odin") or path.relative_to(tree).parts[0] == "tests":
                continue
            # Retain unreferenced procedures. Bodyless procs (overload groups, type aliases) reject @(require).
            source, count = re.subn(r"^(\w+\s*::\s*proc\b)(?=\s*(?:\"[^\"]*\"\s*)?\((?:(?!\n\s*\n|\n\w+\s*::)[\s\S])*?\)(?:(?!\n\s*\n|\n\w+\s*::)[\s\S])*?\{)", r"@(require) \1",
                                    path.read_text(), flags=re.MULTILINE)
            if count:
                files.append(str(path.relative_to(tree)))
                path.write_text(source)
        (tree / "sources").write_text("\n".join(files))
        binary = Path(folder) / "suite"
        live = not unit
        if live and dxvk_available():
            build_lib = str(BUILD)
            old_ld = os.environ.get("LD_LIBRARY_PATH", "")
            os.environ["LD_LIBRARY_PATH"] = build_lib + (":" + old_ld if old_ld else "")
            os.environ.setdefault("DXVK_WSI_DRIVER", "GLFW")
            os.environ.setdefault("DXVK_LOG_PATH", "none")
            os.environ.setdefault("DXVK_SHADER_CACHE_PATH", build_lib)
        defs = [
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_INLINE=true",
            f"-define:BIFROST_WSI={str(live).lower()}",
            f"-define:BIFROST_GPU={str(live).lower()}",
            f"-define:BIFROST_D3D9_LIVE={str(live and dxvk_available()).lower()}",
            # The VISIBLE-restored probe maps a window. Only verify.sh turns it on, on a display it owns.
            f"-define:BIFROST_D3D9_VISIBLE_HINTS={str(live and hints).lower()}",
        ]
        if live and os.uname().sysname == "Linux":
            defs.append("-define:BIFROST_X11=true")
        subprocess.run([os.environ.get("ODIN", "odin"), "build", "tests",
                        "-build-mode:test", "-all-packages", "-debug", "-o:none",
                        "-thread-count:2", *defs,
                        "-out:" + str(binary)], cwd=tree, check=True)
        # GDB rejects LLVM's concatenated optional name indexes. It reads the
        # original .debug_line tables directly when that accelerator is absent.
        if objcopy := shutil.which("objcopy"):
            subprocess.run([objcopy, "--remove-section=.debug_names", str(binary)], check=True)
        subprocess.run(["gdb", "-q", "-nx", "-batch", "-iex", "set auto-load off",
                        "-iex", "set debuginfod enabled off", "-x", str(ROOT / "tools/lines.py"),
                        str(binary)], cwd=tree, check=True, env=dict(os.environ, BIFROST_ROOT=str(ROOT),
                                               BIFROST_REPORT="unit.info" if unit else "coverage.info"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--unit", action="store_true", help="Exclude live GPU and window tests")
    parser.add_argument("--visible-hints", action="store_true",
                        help="Run the VISIBLE-restored probe; only on a display the caller owns")
    args = parser.parse_args()
    check_dxvk_override()
    measure(args.unit, args.visible_hints)
