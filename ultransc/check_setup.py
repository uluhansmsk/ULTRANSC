from __future__ import annotations

import argparse
import os
import platform
import shutil
from pathlib import Path

from . import __version__
from .core import App, _read_conf
from .home import resolve_root, source_checkout


def _ok(message: str) -> None:
    print(f"[OK] {message}")


def _warn(message: str) -> None:
    print(f"[WARN] {message}")


def _err(message: str) -> None:
    print(f"[ERR] {message}")


def _has_any(root: Path, candidates) -> str:
    for candidate in candidates:
        path = root / candidate if "/" in candidate else None
        if path and path.exists() and os.access(path, os.X_OK):
            return candidate
        found = shutil.which(candidate)
        if found:
            return found
    return ""


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Check that ULTRANSC is ready to run.")
    parser.add_argument("--root", type=Path, default=None, help="Folder to check (default: see ultransc --help).")
    args = parser.parse_args(argv)
    root = (args.root or resolve_root()).expanduser().resolve()
    if not root.is_dir():
        _err(f"{root} does not exist yet. Run ultransc-setup to create it.")
        return 1
    if os.environ.get("ULTRANSC_SKIP_PREFLIGHT", "0") != "1":
        from .preflight import main as preflight_main

        if preflight_main() != 0:
            return 1

    print("================================================")
    print(f"  ULTRANSC v{__version__} Installation Validator")
    print("================================================")
    print()

    errors = 0
    warnings = 0

    print("=== Checking System Requirements ===")
    for cmd, required in (("python3", True), ("ffmpeg", True), ("ffprobe", True), ("bash", False), ("curl", False), ("bc", False), ("jq", False)):
        found = shutil.which(cmd)
        if found:
            _ok(f"{cmd}: {found}")
        elif required:
            _err(f"{cmd}: NOT FOUND (REQUIRED)")
            errors += 1
        else:
            _warn(f"{cmd}: NOT FOUND (optional)")
            warnings += 1
    whisper = _has_any(root, ["bin/whisper-cli", "bin/whisper-cpp", "whisper-cli", "whisper-cpp", "whisper"])
    if whisper:
        _ok(f"whisper command: {whisper}")
    else:
        _err("whisper command: NOT FOUND")
        errors += 1

    print()
    print("=== Checking ULTRANSC Structure ===")
    print(f"Root: {root}")
    in_checkout = root == source_checkout()
    structure = [("config/default.conf", True)]
    if in_checkout:
        structure += [("pyproject.toml", True), ("ultransc.sh", False), ("ice.sh", False)]
    for rel, required in structure:
        path = root / rel
        if path.exists():
            _ok(f"{rel}: EXISTS")
        elif required:
            _err(f"{rel}: MISSING (REQUIRED)")
            errors += 1
        else:
            _warn(f"{rel}: MISSING (optional)")
            warnings += 1

    print()
    print("=== Checking Directories ===")
    for rel in ("queue/incoming", "queue/processing", "queue/done", "queue/failed", "models", "workspace", "logs", "bin"):
        path = root / rel
        if path.is_dir():
            _ok(f"{rel}/: EXISTS")
        else:
            _warn(f"{rel}/: MISSING (will be created)")
            warnings += 1

    print()
    print("=== Checking Whisper Models ===")
    app = App(root)
    models = [app.paths.models / name for name in app.usable_models()]
    if models:
        _ok(f"Found {len(models)} model(s):")
        for model in models:
            print(f"   - {model.name} ({model.stat().st_size // 1024}K)")
    else:
        _err(f"No usable model for LANGUAGE={app.language} in {app.paths.models}")
        print(f"   Run ultransc-setup, or download {app.model_base_url}/{app.default_model}")
        errors += 1

    print()
    print("=== Checking Configuration ===")
    conf = _read_conf(root / "config" / "default.conf")
    if conf:
        _ok("Configuration file exists")
        for key in ("MODEL", "WHISPER_CMD", "ENABLE_CRASH_RECOVERY", "RUN_PREFLIGHT"):
            if key in conf:
                print(f"   {key}: {conf[key]}")

    print()
    print("=== Checking System Resources ===")
    os_name = platform.system()
    print(f"Operating System: {os_name}")
    print(f"CPU Cores: {os.cpu_count() or 1}")
    usage = shutil.disk_usage(root)
    free_gb = int(usage.free / 1024 / 1024 / 1024)
    print(f"Free Disk Space: {free_gb}GB")
    if free_gb < 5:
        _warn("Low disk space (<5GB) - may have issues with large files")
        warnings += 1

    print()
    print("=== Checking Permissions ===")
    if in_checkout and os.access(root / "ultransc.sh", os.X_OK):
        _ok("ultransc.sh is executable")
    elif in_checkout:
        _warn("ultransc.sh not executable")
        warnings += 1
    test_file = root / ".write_test"
    try:
        test_file.touch()
        _ok("Directory is writable")
    except OSError:
        _err("Directory not writable")
        errors += 1
    finally:
        if test_file.exists():
            test_file.unlink()

    print()
    print("=== Validation Summary ===")
    if errors == 0 and warnings == 0:
        print("Perfect! ULTRANSC is ready to use.")
        return 0
    if errors == 0:
        print(f"Setup complete with {warnings} warning(s)")
        return 0
    print(f"Setup incomplete: {errors} error(s), {warnings} warning(s)")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
