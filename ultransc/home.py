"""Locate the directory that holds ULTRANSC's config, queue, models and output."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Optional

DEFAULT_CONFIG = Path(__file__).resolve().parent / "default.conf"


def source_checkout() -> Optional[Path]:
    """Return the repository root when running from a checkout, otherwise None."""
    candidate = Path(__file__).resolve().parents[1]
    if (candidate / "pyproject.toml").is_file() and (candidate / "config" / "default.conf").is_file():
        return candidate
    return None


def resolve_root() -> Path:
    """Pick the runtime root: ULTRANSC_HOME, then a source checkout, then ~/ULTRANSC."""
    configured = os.environ.get("ULTRANSC_HOME", "").strip()
    if configured:
        return Path(configured).expanduser().resolve()
    return source_checkout() or Path.home() / "ULTRANSC"
