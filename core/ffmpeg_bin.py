"""Locate the FFmpeg executable shipped inside the application.

The binary lives in ``runtime/ffmpeg.exe`` next to the program (both a source
checkout and an onedir PyInstaller build use this layout). It is the only
supported source: there is no user override and no system PATH fallback, so
behaviour is identical on every machine.

Every consumer should call :func:`resolve_ffmpeg` instead of reaching for
``shutil.which`` directly.
"""
from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path
from typing import Any

_EXE_NAME = "ffmpeg.exe" if os.name == "nt" else "ffmpeg"


def no_console_kwargs() -> dict[str, Any]:
    """Popen options that stop FFmpeg flashing a black console window.

    GUI builds are launched without a console, but a bundled ``ffmpeg.exe``
    still creates its own console on Windows unless it is started with
    ``CREATE_NO_WINDOW`` (and the startup-info hide flag for wrapper scripts).
    Non-Windows platforms need nothing.
    """
    if os.name != "nt":
        return {}
    kwargs: dict[str, Any] = {
        "creationflags": getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
    }
    startupinfo_type = getattr(subprocess, "STARTUPINFO", None)
    if startupinfo_type is not None:
        info = startupinfo_type()
        info.dwFlags |= getattr(subprocess, "STARTF_USESHOWWINDOW", 0)
        info.wShowWindow = getattr(subprocess, "SW_HIDE", 0)
        kwargs["startupinfo"] = info
    return kwargs


def bundled_candidates() -> list[Path]:
    """Directories where a shipped FFmpeg may live, in priority order."""
    candidates: list[Path] = []
    if getattr(sys, "frozen", False):
        exe_dir = Path(sys.executable).resolve().parent
        candidates.append(exe_dir / "runtime" / _EXE_NAME)
        candidates.append(exe_dir / _EXE_NAME)
        candidates.append(
            Path(getattr(sys, "_MEIPASS", ".") or ".") / "runtime" / _EXE_NAME
        )
    root = Path(__file__).resolve().parent.parent
    candidates.append(root / "runtime" / _EXE_NAME)
    candidates.append(Path.cwd() / "runtime" / _EXE_NAME)
    return candidates


def bundled_ffmpeg() -> Path | None:
    """Return the shipped FFmpeg path if it exists, else ``None``."""
    for candidate in bundled_candidates():
        try:
            if candidate.is_file():
                return candidate
        except OSError:
            continue
    return None


def resolve_ffmpeg() -> str:
    """Return the bundled FFmpeg path; raise if the package is incomplete.

    Only the copy shipped in ``runtime/`` is accepted — no settings override and
    no system PATH fallback. This keeps transcoding behaviour identical on
    every machine.
    """
    bundled = bundled_ffmpeg()
    if bundled is not None:
        return str(bundled)
    raise FileNotFoundError(
        "未找到内置的 runtime/ffmpeg，安装包不完整。请重新安装完整安装包。"
    )
