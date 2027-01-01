from __future__ import annotations

import hashlib
import json
import os
import platform
import random
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple
from urllib.request import urlretrieve

from .home import DEFAULT_CONFIG
from .transcripts import clock, find_loops, has_words, read_lines, repeated_ms
from .vocabulary import GENERAL, TEMPLATE, load_vocabulary

# Compressed Whisper large-v3-turbo: 574 MB, and it understands about 100 languages.
MULTILINGUAL_MODEL = "ggml-large-v3-turbo-q5_0.bin"
VAD_MODEL = "ggml-silero-v6.2.0.bin"
VAD_MODEL_URL = f"https://huggingface.co/ggml-org/whisper-vad/resolve/main/{VAD_MODEL}"
VAD_MODEL_SHA256 = "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"
# Retry a transcript when more than this much of it is the same text repeated.
REPEATED_SHARE_LIMIT = 0.02
REPEATED_MS_LIMIT = 20_000


def _read_conf(path: Path) -> Dict[str, str]:
    values: Dict[str, str] = {}
    if not path.exists():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        try:
            parts = shlex.split(line, comments=True, posix=True)
        except ValueError:
            parts = [line.split("#", 1)[0].strip()]
        if not parts:
            continue
        assignment = parts[1] if parts[0] == "export" and len(parts) > 1 else parts[0]
        if "=" not in assignment:
            continue
        key, value = assignment.split("=", 1)
        values[key.strip()] = value
    return values


def _free_mb(path: Path) -> int:
    usage = shutil.disk_usage(path)
    return int(usage.free / 1024 / 1024)


def _move_replace(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists() or dst.is_symlink():
        if dst.is_dir() and not dst.is_symlink():
            shutil.rmtree(dst)
        else:
            dst.unlink()
    shutil.move(str(src), str(dst))


def _available_path(path: Path) -> Path:
    """Return path, or the first free "name (2).ext" style variant of it."""
    candidate = path
    number = 2
    while candidate.exists() or candidate.is_symlink():
        candidate = path.with_name(f"{path.stem} ({number}){path.suffix}")
        number += 1
    return candidate


def _move_keep(src: Path, dst: Path) -> Path:
    """Move src to dst without ever replacing a file that is already there."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    target = _available_path(dst)
    shutil.move(str(src), str(target))
    return target


def download_file(url: str, target: Path) -> None:
    """Download to a temporary name so an interrupted download never looks complete."""
    partial = target.with_name(target.name + ".part")
    try:
        urlretrieve(url, partial)
        if partial.stat().st_size == 0:
            raise OSError(f"Downloaded file is empty: {url}")
        partial.replace(target)
    finally:
        if partial.exists():
            partial.unlink()


def _is_english(language: str) -> bool:
    return language.strip().lower().split("-")[0].split("_")[0] in ("en", "english")


def _is_english_only_model(name: str) -> bool:
    return ".en." in name or ".en-" in name


def _take_prompt(args: List[str]) -> Tuple[List[str], str]:
    """Split a --prompt out of WHISPER_ARGS so it can share the context settings."""
    rest: List[str] = []
    prompt = ""
    index = 0
    while index < len(args):
        if args[index] == "--prompt" and index + 1 < len(args):
            prompt = args[index + 1]
            index += 2
            continue
        rest.append(args[index])
        index += 1
    return rest, prompt


def _is_queue_artifact(path: Path) -> bool:
    return path.name.startswith(".") or path.name.endswith((".part", ".ytdl", ".temp", ".tmp"))


def _cleanup_download_attempt(directory: Path, stem: str) -> None:
    for path in directory.glob(f"{stem}*"):
        if path.is_file() or path.is_symlink():
            path.unlink()


def _run(args: List[str], timeout: Optional[int] = None, capture: bool = False) -> subprocess.CompletedProcess:
    kwargs = {
        "text": True,
        "timeout": timeout,
    }
    if capture:
        kwargs.update({"stdout": subprocess.PIPE, "stderr": subprocess.PIPE})
    return subprocess.run(args, **kwargs)


@dataclass
class Paths:
    root: Path

    @property
    def queue(self) -> Path:
        return self.root / "queue"

    @property
    def incoming(self) -> Path:
        return self.queue / "incoming"

    @property
    def links(self) -> Path:
        return self.queue / "links.txt"

    @property
    def processing(self) -> Path:
        return self.queue / "processing"

    @property
    def done(self) -> Path:
        return self.queue / "done"

    @property
    def failed(self) -> Path:
        return self.queue / "failed"

    @property
    def models(self) -> Path:
        return self.root / "models"

    @property
    def bin(self) -> Path:
        return self.root / "bin"

    @property
    def workspace(self) -> Path:
        return self.root / "workspace"

    @property
    def logs(self) -> Path:
        return self.root / "logs"

    @property
    def config_dir(self) -> Path:
        return self.root / "config"

    @property
    def vocabulary_dir(self) -> Path:
        return self.config_dir / "vocabulary"

    @property
    def model_json(self) -> Path:
        return self.models / "list.json"

    @property
    def system_log(self) -> Path:
        return self.logs / "system.log"

    @property
    def error_log(self) -> Path:
        return self.logs / "errors.log"

    @property
    def lock_dir(self) -> Path:
        return self.root / ".ultransc.lock"

    @property
    def config_file(self) -> Path:
        return self.config_dir / "default.conf"


class App:
    def __init__(self, root: Optional[Path] = None) -> None:
        self.paths = Paths((root or Path.cwd()).resolve())
        # local.conf holds personal settings that should not end up in Git.
        self.config = {**_read_conf(self.paths.config_file), **_read_conf(self.paths.config_dir / "local.conf")}
        self.os_name = platform.system()
        self.arch = platform.machine()
        self.cpu_cores = 1
        self.ram_gb = 1
        self.threads_value = "1"
        self.ffmpeg_threads_value = "1"
        self.fast_mode_value = "false"
        self.whisper_bin = ""
        self.metal_supported = False
        self.media_duration = 0
        self.skip_reason = ""
        self.failed_jobs = 0
        self.whisper_flags: Set[str] = set()
        self.careful = False
        self.only_files: Optional[Set[str]] = None
        self.batch_position = ""
        self.current_name = ""
        self.course: Optional[str] = None
        self.vocabulary_prompt = ""
        self._init_defaults()

    def _cfg(self, key: str, default: str) -> str:
        return self.config.get(key, default)

    def _init_defaults(self) -> None:
        model = self.config.get("MODEL", "auto") or "auto"
        self.model = model
        self.max_duration = int(self._cfg("MAX_DURATION", "10800"))
        self.min_free_disk_mb = int(self._cfg("MIN_FREE_DISK_MB", "500"))
        self.target_loudness = self._cfg("TARGET_LOUDNESS", "-18")
        self.language = self._cfg("LANGUAGE", "en")
        self.max_retries = int(self._cfg("MAX_RETRIES", "3"))
        self.retry_backoff_base = int(self._cfg("RETRY_BACKOFF_BASE", "5"))
        self.retry_backoff_multiplier = int(self._cfg("RETRY_BACKOFF_MULTIPLIER", "2"))
        self.enable_crash_recovery = self._cfg("ENABLE_CRASH_RECOVERY", "true")
        self.auto_cleanup_temp = self._cfg("AUTO_CLEANUP_TEMP", "true")
        self.auto_download_model = self._cfg("AUTO_DOWNLOAD_MODEL", "true")
        self.model_base_url = self._cfg(
            "MODEL_BASE_URL",
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/main",
        )
        self.whisper_cmd = self._cfg("WHISPER_CMD", "auto")
        self.threads = self._cfg("THREADS", "auto")
        self.skip_silence = self._cfg("SKIP_SILENCE", "auto")
        self.carry_context = self._cfg("CARRY_CONTEXT", "false")
        self.fast_mode = self._cfg("FAST_MODE", "auto")
        self.whisper_speed_preset = self._cfg("WHISPER_SPEED_PRESET", "fast")
        self.whisper_args = self._cfg("WHISPER_ARGS", "")
        self.ffmpeg_threads = self._cfg("FFMPEG_THREADS", "auto")
        self.stage2_max_duration = int(self._cfg("STAGE2_MAX_DURATION", "0"))
        self.prefer_metal = self._cfg("PREFER_METAL", "true")
        self.run_preflight = self._cfg("RUN_PREFLIGHT", "false")
        self.ytdlp_format = self._cfg("YTDLP_FORMAT", "bestaudio")
        self.ytdlp_extra_args = self._cfg("YTDLP_EXTRA_ARGS", "--extractor-args youtube:skip=dash")
        self.ytdlp_max_filesize = self._cfg("YTDLP_MAX_FILESIZE", "")
        self.config_language = self.language
        self.model_is_fixed = model != "auto"
        self.default_model = model if self.model_is_fixed else self._automatic_model()

    def _automatic_model(self) -> str:
        return "ggml-medium.en.bin" if _is_english(self.language) else MULTILINGUAL_MODEL

    def use_language(self, language: str) -> bool:
        """Switch to a course's language, and to a model that understands it."""
        if language == self.language:
            return True
        before = (self.language, self.model_is_fixed, self.default_model, self.model)
        self.language = language
        configured = self.config.get("MODEL", "auto") or "auto"
        # A fixed English-only model cannot do other languages, so pick one that can.
        self.model_is_fixed = configured != "auto" and (_is_english(language) or not _is_english_only_model(configured))
        self.default_model = configured if self.model_is_fixed else self._automatic_model()
        try:
            self.ensure_model_available()
            self.model = self.choose_model()
        except SystemExit:
            self.language, self.model_is_fixed, self.default_model, self.model = before
            return False
        return True

    def init_folders(self) -> None:
        for path in (
            self.paths.incoming,
            self.paths.processing,
            self.paths.done,
            self.paths.failed,
            self.paths.models,
            self.paths.bin,
            self.paths.workspace,
            self.paths.logs,
            self.paths.config_dir,
        ):
            path.mkdir(parents=True, exist_ok=True)
        if not self.paths.config_file.exists():
            shutil.copyfile(DEFAULT_CONFIG, self.paths.config_file)
        general_words = self.paths.vocabulary_dir / f"{GENERAL}.txt"
        if not self.paths.vocabulary_dir.exists():
            self.paths.vocabulary_dir.mkdir()
            general_words.write_text(TEMPLATE, encoding="utf-8")
        self.paths.links.touch(exist_ok=True)
        self.paths.system_log.touch(exist_ok=True)
        self.paths.error_log.touch(exist_ok=True)

    def log(self, message: str) -> None:
        text = f"[{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] {message}"
        print(text)
        with self.paths.system_log.open("a", encoding="utf-8") as handle:
            handle.write(text + "\n")

    def detail(self, message: str) -> None:
        """Write to the log file only, to keep the terminal readable."""
        text = f"[{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] {message}"
        with self.paths.system_log.open("a", encoding="utf-8") as handle:
            handle.write(text + "\n")

    def log_error(self, message: str) -> None:
        text = f"[{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] ERROR: {message}"
        print(text)
        with self.paths.error_log.open("a", encoding="utf-8") as handle:
            handle.write(text + "\n")

    def acquire_lock(self) -> None:
        if self.paths.lock_dir.exists():
            pid_file = self.paths.lock_dir / "pid"
            lock_pid = pid_file.read_text(encoding="utf-8").strip() if pid_file.exists() else ""
            if lock_pid.isdigit():
                try:
                    os.kill(int(lock_pid), 0)
                    self.log_error(f"Another ULTRANSC run is active (pid: {lock_pid}).")
                    raise SystemExit(1)
                except ProcessLookupError:
                    pass
                except PermissionError:
                    self.log_error(f"Another ULTRANSC run is active (pid: {lock_pid}).")
                    raise SystemExit(1)
            self.log(f"Stale lock detected. Removing {self.paths.lock_dir}")
            if pid_file.exists():
                pid_file.unlink()
            try:
                self.paths.lock_dir.rmdir()
            except OSError:
                pass
        try:
            self.paths.lock_dir.mkdir()
        except FileExistsError:
            self.log_error(f"Another ULTRANSC run is active (lock: {self.paths.lock_dir}).")
            raise SystemExit(1)
        (self.paths.lock_dir / "pid").write_text(str(os.getpid()), encoding="utf-8")

    def release_lock(self) -> None:
        pid_file = self.paths.lock_dir / "pid"
        if pid_file.exists():
            pid_file.unlink()
        if self.paths.lock_dir.exists():
            try:
                self.paths.lock_dir.rmdir()
            except OSError:
                pass

    def run_with_retries(self, func, *args) -> bool:
        attempt = 1
        delay = self.retry_backoff_base
        while True:
            if func(*args):
                return True
            if attempt >= self.max_retries:
                return False
            self.log_error(f"Attempt {attempt} failed. Retrying in {delay}s...")
            time.sleep(delay)
            delay *= self.retry_backoff_multiplier
            attempt += 1

    def check_resources(self) -> None:
        free_gb = int(_free_mb(self.paths.root) / 1024)
        if free_gb < 2:
            self.log_error("Less than 2GB free disk space - aborting.")
            raise SystemExit(1)
        test_file = self.paths.root / ".ultransc_write_test"
        try:
            test_file.touch()
        except OSError:
            self.log_error(f"Cannot write to ULTRANSC directory ({self.paths.root})")
            raise SystemExit(1)
        finally:
            if test_file.exists():
                test_file.unlink()

    def bootstrap_ytdlp(self) -> None:
        target = self.paths.bin / "yt-dlp"
        if target.exists() or not self.pending_urls():
            return
        self.log("yt-dlp missing - downloading local copy...")
        download_file("https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp", target)
        target.chmod(0o755)

    def check_tools(self) -> None:
        if not shutil.which("ffmpeg"):
            self.log_error("FFmpeg not found. Install it.")
            raise SystemExit(1)
        self.detail("FFmpeg OK")
        if not shutil.which("ffprobe"):
            self.log_error("ffprobe not found. Install FFmpeg package with ffprobe.")
            raise SystemExit(1)
        self.detail("ffprobe OK")

    def check_environment(self) -> None:
        self.detail("Running full environment check...")
        if self.os_name not in ("Darwin", "Linux"):
            self.log_error(f"Unsupported OS: {self.os_name}")
            raise SystemExit(1)
        self.detail(f"Detected architecture: {self.arch}")
        self.cpu_cores = os.cpu_count() or 1
        if self.os_name == "Darwin":
            try:
                mem_bytes = int(subprocess.check_output(
                    ["sysctl", "-n", "hw.memsize"],
                    text=True,
                    stderr=subprocess.DEVNULL,
                ).strip())
                self.ram_gb = int(mem_bytes / 1024 / 1024 / 1024)
            except Exception:
                self.ram_gb = 1
        else:
            try:
                mem_kb = 0
                for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
                    if line.startswith("MemTotal:"):
                        mem_kb = int(line.split()[1])
                        break
                self.ram_gb = int(mem_kb / 1024 / 1024) or 1
            except Exception:
                self.ram_gb = 1
        self.detail(f"System RAM: {self.ram_gb}GB")
        self.detail(f"CPU cores: {self.cpu_cores}")
        self.threads_value = str(self.cpu_cores) if self.threads == "auto" else self.threads
        self.ffmpeg_threads_value = str(self.cpu_cores) if self.ffmpeg_threads == "auto" else self.ffmpeg_threads
        self.detail(f"Whisper threads: {self.threads_value}")
        self.detail(f"FFmpeg threads: {self.ffmpeg_threads_value}")
        if self.fast_mode == "auto":
            self.fast_mode_value = "false" if self.os_name == "Darwin" else "true"
        else:
            self.fast_mode_value = self.fast_mode
        self.detail(f"Speed preset: {self.whisper_speed_preset} (fast mode: {self.fast_mode_value})")
        self.check_resources()
        self.bootstrap_ytdlp()
        self.check_tools()

    def detect_whisper_cmd(self) -> Optional[str]:
        if self.whisper_cmd != "auto":
            configured = Path(self.whisper_cmd)
            if "/" in self.whisper_cmd and configured.exists() and os.access(configured, os.X_OK):
                return self.whisper_cmd
            found = shutil.which(self.whisper_cmd)
            return found or None
        for candidate in (
            str(self.paths.bin / "whisper-cli"),
            str(self.paths.bin / "whisper-cpp"),
            "whisper-cli",
            "whisper-cpp",
            "whisper",
        ):
            if "/" in candidate:
                path = Path(candidate)
                if path.exists() and os.access(path, os.X_OK):
                    return candidate
            else:
                found = shutil.which(candidate)
                if found:
                    return candidate
        return None

    def pending_urls(self) -> List[str]:
        if not self.paths.links.exists():
            return []
        lines = (line.strip() for line in self.paths.links.read_text(encoding="utf-8").splitlines())
        return [line for line in lines if line and not line.startswith("#")]

    def init_whisper(self) -> None:
        self.whisper_bin = self.detect_whisper_cmd() or ""
        if not self.whisper_bin:
            if self.os_name == "Linux":
                self.log_error("Whisper binary not found. Set WHISPER_CMD or install whisper.cpp (whisper-cli).")
            else:
                self.log_error("Whisper binary not found. Install whisper-cpp (whisper-cli).")
            raise SystemExit(1)
        self.detail(f"Whisper command OK: {self.whisper_bin}")
        result = _run([self.whisper_bin, "--help"], capture=True)
        help_text = (result.stdout or "") + (result.stderr or "")
        self.whisper_flags = set(re.findall(r"--[a-z][a-z-]+", help_text))
        self.metal_supported = (
            self.os_name == "Darwin" and self.prefer_metal == "true" and "--metal" in self.whisper_flags
        )

    def update_model_list(self) -> None:
        installed = {path.name: True for path in sorted(self.paths.models.glob("*.bin"))}
        payload = {"installed": installed, "default": self.default_model}
        self.paths.model_json.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")

    def usable_models(self) -> List[str]:
        """Installed speech models that can transcribe the configured language."""
        names = [path.name for path in sorted(self.paths.models.glob("*.bin")) if "silero" not in path.name]
        if self.model_is_fixed:
            return [name for name in names if name == self.default_model]
        if not _is_english(self.language):
            names = [name for name in names if not _is_english_only_model(name)]
        return names

    def ensure_model_available(self, force_download: bool = False) -> None:
        wanted = self.default_model
        if _is_english_only_model(wanted) and not _is_english(self.language):
            self.log_error(
                f"{wanted} only understands English but LANGUAGE={self.language}. "
                "Set MODEL=auto or choose a model without '.en' in its name."
            )
            raise SystemExit(1)
        if self.usable_models():
            return
        if self.auto_download_model != "true" and not force_download:
            self.log_error(
                f"No usable model for LANGUAGE={self.language} in {self.paths.models} "
                f"(need {wanted}) and AUTO_DOWNLOAD_MODEL=false"
            )
            raise SystemExit(1)
        model_url = f"{self.model_base_url}/{wanted}"
        self.log(f"Downloading model for LANGUAGE={self.language}: {wanted}")
        try:
            download_file(model_url, self.paths.models / wanted)
        except Exception as exc:
            self.log_error(f"Model download failed: {model_url} ({exc})")
            raise SystemExit(1)
        self.log(f"Model downloaded successfully: {wanted}")

    def ensure_vad_model(self) -> None:
        """Fetch the small voice detection model. Transcription still works without it."""
        target = self.paths.models / VAD_MODEL
        if self.skip_silence == "false" or target.exists():
            return
        if self.auto_download_model != "true":
            self.log("SKIP_SILENCE needs a voice detection model, and AUTO_DOWNLOAD_MODEL is off. Continuing without.")
            return
        unchecked = target.with_name(target.name + ".unchecked")
        try:
            download_file(VAD_MODEL_URL, unchecked)
            if hashlib.sha256(unchecked.read_bytes()).hexdigest() != VAD_MODEL_SHA256:
                raise OSError("checksum does not match")
            unchecked.replace(target)
            self.log("Voice detection model downloaded (0.9 MB)")
        except Exception as exc:
            self.log_error(f"Could not get the voice detection model, continuing without it ({exc})")
        finally:
            if unchecked.exists():
                unchecked.unlink()

    def choose_model(self) -> str:
        models = self.usable_models()
        if not models:
            self.log_error(f"No usable Whisper model for LANGUAGE={self.language} in {self.paths.models}")
            raise SystemExit(1)
        preferred = ["ggml-small.en.bin", "ggml-small.bin"]
        if self.ram_gb >= 6:
            turbo = [MULTILINGUAL_MODEL, "ggml-large-v3-turbo-q8_0.bin", "ggml-large-v3-turbo.bin"]
            preferred = ["ggml-medium.en.bin", *turbo, "ggml-medium.bin", *preferred]
        return next((name for name in preferred if name in models), models[0])

    def init_model(self) -> None:
        if not self.paths.model_json.exists():
            self.paths.model_json.write_text('{"installed":{}}\n', encoding="utf-8")
        self.update_model_list()
        self.detail("Model list updated")
        self.ensure_model_available()
        if "--vad" in self.whisper_flags and self.skip_silence == "true":
            self.ensure_vad_model()
        self.update_model_list()
        self.detail("Model list refreshed")
        self.model = self.choose_model()
        self.log(f"Using transcription model: {self.model}")

    def get_mean_volume(self, media: Path) -> str:
        result = _run(["ffmpeg", "-i", str(media), "-af", "volumedetect", "-f", "null", os.devnull], capture=True)
        text = (result.stdout or "") + (result.stderr or "")
        match = re.search(r"mean_volume:\s*([^ ]+)\s*dB", text)
        return match.group(1) if match else ""

    def convert_with_filter(self, input_file: Path, output: Path, audio_filter: str, tag: str) -> bool:
        thread_args: List[str] = []
        if self.ffmpeg_threads_value:
            thread_args = ["-threads", self.ffmpeg_threads_value]
        self.detail(f"Running FFmpeg ({tag})...")
        args = [
            "ffmpeg",
            "-nostdin",
            "-i",
            str(input_file),
            "-af",
            audio_filter,
            "-ar",
            "16000",
            "-ac",
            "1",
            "-c:a",
            "pcm_s16le",
            *thread_args,
            str(output),
            "-y",
        ]
        try:
            result = _run(args, timeout=max(300, self.media_duration), capture=True)
            if result.returncode != 0:
                self.detail(f"FFmpeg failed: {(result.stderr or '')[-2000:]}")
            return result.returncode == 0
        except subprocess.TimeoutExpired:
            return False

    def run_whisper(self, wav: Path, out: Path) -> bool:
        thread_args = ["--threads", self.threads_value] if self.threads_value else []
        if self.careful:
            preset_args = ["--best-of", "5", "--beam-size", "5"]
        elif self.whisper_speed_preset in ("max", "fast"):
            preset_args = ["--best-of", "1", "--beam-size", "1"]
        elif self.whisper_speed_preset == "balanced":
            preset_args = ["--best-of", "2", "--beam-size", "2"]
        else:
            preset_args = []
        vad_model = self.paths.models / VAD_MODEL
        skip_silence = self.skip_silence == "true" or (self.skip_silence == "auto" and self.careful)
        if "--vad" in self.whisper_flags and skip_silence and vad_model.exists():
            preset_args += ["--vad", "--vad-model", str(vad_model)]
        extra_args, own_prompt = _take_prompt(shlex.split(self.whisper_args) if self.whisper_args else [])
        preset_args += self._context_args(", ".join(text for text in (self.vocabulary_prompt, own_prompt) if text))
        if "--print-progress" in self.whisper_flags:
            preset_args.append("--print-progress")
        metal_args = ["--metal"] if self.metal_supported else []
        args = [
            self.whisper_bin,
            str(wav),
            "--language",
            self.language,
            "--model",
            str(self.paths.models / self.model),
            *thread_args,
            *preset_args,
            *extra_args,
            *metal_args,
            "--output-txt",
            "--output-json",
            "--output-srt",
            "--output-file",
            str(out),
        ]
        return self._run_with_progress(args, timeout=max(7200, self.media_duration * 4)) == 0

    def _context_args(self, prompt: str) -> List[str]:
        """Decide how much earlier text Whisper sees.

        Earlier output makes it repeat itself, so it gets none by default. A prompt
        lives in the same space, so leave just enough room for that and ask Whisper
        to keep it for the whole lecture instead of only the first 30 seconds.
        """
        limited = "--max-context" in self.whisper_flags
        if not prompt or self.careful:
            return ["--max-context", "0"] if limited and (self.careful or self.carry_context != "true") else []
        args = ["--prompt", prompt]
        if "--carry-initial-prompt" in self.whisper_flags:
            args.append("--carry-initial-prompt")
        if limited and self.carry_context != "true":
            args += ["--max-context", str(min(224, max(24, len(prompt) // 3 + 8)))]
        return args

    def _run_with_progress(self, args: List[str], timeout: int) -> int:
        """Run Whisper, keep its output in logs/whisper.log and show how far it is."""
        started = time.monotonic()
        interactive = sys.stdout.isatty()
        shown = -1
        with (self.paths.logs / "whisper.log").open("w", encoding="utf-8") as log:
            process = subprocess.Popen(
                args, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.PIPE, text=True, errors="replace"
            )
            timer = threading.Timer(timeout, process.kill)
            timer.daemon = True
            timer.start()
            try:
                for line in process.stderr:
                    log.write(line)
                    match = re.search(r"progress\s*=\s*(\d+)%", line)
                    percent = min(int(match.group(1)), 100) if match else shown
                    if percent <= shown or not (interactive or percent - shown >= 25):
                        continue
                    shown = percent
                    text = self._progress_text(percent, time.monotonic() - started)
                    print(f"\r\033[K{text}" if interactive else text, end="" if interactive else "\n", flush=True)
                return process.wait()
            finally:
                timer.cancel()
                if process.poll() is None:
                    process.kill()
                    process.wait()
                process.stderr.close()
                if interactive and shown >= 0:
                    print("\r\033[K", end="", flush=True)

    def _progress_text(self, percent: int, elapsed: float) -> str:
        parts = [part for part in (self.batch_position, self.current_name, f"{percent}%") if part]
        if 5 <= percent < 100:
            minutes = round(elapsed * (100 - percent) / percent / 60)
            parts.append(f"about {minutes} min left" if minutes else "less than a minute left")
        return "  " + " · ".join(parts)

    def _repeated(self, transcript_json: Path) -> int:
        """Milliseconds of repeated text, or 0 when it is too little to matter."""
        try:
            lines = read_lines(transcript_json)
        except (OSError, ValueError):
            return 0
        repeated = repeated_ms(lines, find_loops(lines))
        if repeated < REPEATED_MS_LIMIT or repeated / max(lines[-1].end_ms, 1) < REPEATED_SHARE_LIMIT:
            return 0
        return repeated

    def _retry_if_repetitive(self, wav: Path, job_dir: Path) -> None:
        """Whisper sometimes gets stuck on one line. Try once more, and keep the better result."""
        before = self._repeated(job_dir / "transcript.json")
        if not before:
            return
        self.log(f"Whisper repeated itself for {clock(before)}. Trying again with careful settings...")
        if "--vad" in self.whisper_flags:
            self.ensure_vad_model()
        retry = job_dir / "transcript_retry"
        outputs = [retry.with_suffix(suffix) for suffix in (".txt", ".json", ".srt")]
        self.careful = True
        try:
            worked = self.run_whisper(wav, retry) and all(path.exists() and path.stat().st_size for path in outputs)
        finally:
            self.careful = False
        after = self._repeated(outputs[1]) if worked else before
        if worked and after < before and has_words(outputs[0].read_text(encoding="utf-8", errors="replace")):
            for path in outputs:
                _move_replace(path, job_dir / f"transcript{path.suffix}")
        else:
            after = before
        for path in outputs:
            if path.exists():
                path.unlink()
        if after:
            self.log(f"{clock(after)} is still repeated text. Run 'ultransc doctor' for details.")
        else:
            self.log("The second try fixed it.")

    def clean_incomplete_jobs(self) -> None:
        for job in self.paths.workspace.iterdir() if self.paths.workspace.exists() else []:
            if job.is_dir() and not (job / "transcript.txt").exists():
                self.log(f"Cleaning incomplete job: {job}")
                shutil.rmtree(job)

    def _duration(self, media: Path) -> Optional[int]:
        result = _run(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_entries",
                "format=duration",
                "-of",
                "default=noprint_wrappers=1:nokey=1",
                str(media),
            ],
            capture=True,
        )
        text = (result.stdout or "").strip().splitlines()
        if not text:
            return None
        try:
            return int(float(text[0].strip()))
        except ValueError:
            return None

    def process_file(self, file_path: Path) -> bool:
        self.skip_reason = ""
        self.media_duration = 0
        self.current_name = file_path.name
        fname = file_path.name
        clean_name = Path(fname).stem.replace(" ", "_")
        job_id = f"{datetime.now().strftime('%Y%m%d_%H%M%S')}_{random.randrange(0, 32768)}"
        job_dir = self.paths.workspace / f"{clean_name}_{job_id}"
        job_dir.mkdir(parents=True, exist_ok=True)
        self.log(" · ".join(part for part in (self.batch_position, f"Transcribing {file_path.name}") if part))
        self.detail(f"Starting job {job_id} for {file_path}")
        base = file_path.name
        proc_file = _available_path(self.paths.processing / base)

        def fail_job(reason: str) -> bool:
            self.log_error(reason)
            self.failed_jobs += 1
            if proc_file.exists():
                _move_keep(proc_file, self.paths.failed / base)
            return False

        try:
            _move_replace(file_path, proc_file)
        except Exception:
            return fail_job(f"Could not move file to processing queue: {file_path}")
        if not proc_file.exists():
            return fail_job(f"Could not move file to processing queue: {file_path}")

        # A hard link keeps the audio next to its transcript without using more space.
        job_audio = job_dir / f"source{proc_file.suffix.lower()}"
        try:
            os.link(proc_file, job_audio)
        except OSError:
            shutil.copy2(proc_file, job_audio)
        duration = self._duration(proc_file)
        if duration is None:
            return fail_job(f"Cannot read media duration (possibly corrupt file): {base}")
        if duration > self.max_duration:
            self.skip_reason = f"{duration}s long, over MAX_DURATION={self.max_duration}"
            return fail_job(f"File exceeds MAX_DURATION ({self.max_duration}s) - skipping.")
        self.media_duration = duration
        if _free_mb(self.paths.root) < self.min_free_disk_mb:
            self.log_error(f"Low disk (<{self.min_free_disk_mb}MB). Aborting batch.")
            raise SystemExit(1)

        words = load_vocabulary(self.paths.vocabulary_dir, Path(base).stem, self.course)
        wanted = words.language or self.config_language
        if not self.use_language(wanted):
            return fail_job(f"No model for language '{wanted}', so {base} was skipped.")
        if words.language:
            self.log(f"Language for {words.course}: {wanted} ({self.model})")
        self.vocabulary_prompt = words.prompt
        if words.terms:
            self.log(f"Using {len(words.terms)} vocabulary word(s){f' for {words.course}' if words.course else ''}")
        if words.dropped:
            self.log(f"{words.dropped} vocabulary word(s) did not fit. Put the most important ones first.")
        self.detail("Analyzing loudness...")
        mean_vol = self.get_mean_volume(proc_file) or self.target_loudness
        self.detail(f"Mean volume: {mean_vol} dB")
        gain_stage1 = max(float(self.target_loudness) - float(mean_vol), 0.0)
        gain_stage2 = gain_stage1 + 6.0
        self.detail(f"Computed gain: Stage1 = {gain_stage1:.1f} dB, Stage2 = {gain_stage2:.1f} dB")
        filter_stage1 = f"highpass=f=120, lowpass=f=3800, dynaudnorm=p=0.8:m=10, volume={gain_stage1:.1f}dB"
        filter_stage2 = f"highpass=f=120, lowpass=f=4200, dynaudnorm=p=0.9:m=12, volume={gain_stage2:.1f}dB"

        if not self.run_with_retries(
            self.convert_with_filter, proc_file, job_dir / "audio_stage1.wav", filter_stage1, "Stage 1"
        ):
            return fail_job(f"FFmpeg Stage 1 failed for {base}")
        if not self.run_with_retries(self.run_whisper, job_dir / "audio_stage1.wav", job_dir / "transcript_stage1"):
            return fail_job(f"Whisper Stage 1 failed for {base}")
        stage1_txt = job_dir / "transcript_stage1.txt"
        if not stage1_txt.exists():
            return fail_job(f"Missing Stage 1 transcript output for {base}")
        for suffix in ("json", "srt"):
            output = job_dir / f"transcript_stage1.{suffix}"
            if not output.exists() or output.stat().st_size == 0:
                return fail_job(f"Missing Stage 1 {suffix.upper()} output for {base}")

        lines = stage1_txt.read_text(encoding="utf-8", errors="replace").splitlines()
        blank_count = sum(1 for line in lines if "[BLANK_AUDIO]" in line)
        heard_words = has_words("\n".join(lines))
        blank_ratio = blank_count / len(lines) if heard_words else 1
        self.detail(f"Blank ratio after Stage 1: {blank_ratio:g}")

        should_run_stage2 = False
        if self.fast_mode_value == "true":
            self.detail("Fast mode enabled - skipping Stage 2")
        elif self.stage2_max_duration > 0 and duration > self.stage2_max_duration:
            self.log(f"Stage 2 skipped due to STAGE2_MAX_DURATION ({self.stage2_max_duration}s)")
        elif blank_ratio > 0.15:
            should_run_stage2 = True

        if should_run_stage2:
            self.log("High blank ratio - running Stage 2...")
            if not self.run_with_retries(
                self.convert_with_filter, proc_file, job_dir / "audio_stage2.wav", filter_stage2, "Stage 2"
            ):
                return fail_job(f"FFmpeg Stage 2 failed for {base}")
            if not self.run_with_retries(self.run_whisper, job_dir / "audio_stage2.wav", job_dir / "transcript"):
                return fail_job(f"Whisper Stage 2 failed for {base}")
            transcript_txt = job_dir / "transcript.txt"
            if not transcript_txt.exists():
                return fail_job(f"Missing Stage 2 transcript output for {base}")
            for suffix in ("json", "srt"):
                output = job_dir / f"transcript.{suffix}"
                if not output.exists() or output.stat().st_size == 0:
                    return fail_job(f"Missing Stage 2 {suffix.upper()} output for {base}")
        else:
            _move_replace(job_dir / "transcript_stage1.txt", job_dir / "transcript.txt")
            _move_replace(job_dir / "transcript_stage1.json", job_dir / "transcript.json")
            _move_replace(job_dir / "transcript_stage1.srt", job_dir / "transcript.srt")

        used_wav = job_dir / ("audio_stage2.wav" if should_run_stage2 else "audio_stage1.wav")
        self._retry_if_repetitive(used_wav, job_dir)
        if not has_words((job_dir / "transcript.txt").read_text(encoding="utf-8", errors="replace")):
            shutil.rmtree(job_dir)
            return fail_job(f"No speech found in {base}. Check the recording and LANGUAGE={self.language}.")
        info = {
            "title": Path(base).stem,
            "source_name": base,
            "language": self.language,
            "model": self.model,
            "course": words.course,
            "duration_ms": duration * 1000,
        }
        (job_dir / "info.json").write_text(json.dumps(info, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

        if (job_dir / "transcript.json").exists():
            segments = job_dir / "segments.json"
            if segments.exists() or segments.is_symlink():
                segments.unlink()
            try:
                segments.symlink_to("transcript.json")
            except OSError:
                pass
        if self.auto_cleanup_temp == "true":
            for temp in (job_dir / "audio_stage1.wav", job_dir / "audio_stage2.wav"):
                if temp.exists():
                    temp.unlink()
        _move_keep(proc_file, self.paths.done / base)
        self.log(f"Job {job_id} completed.")
        return True

    def recover_processing_queue(self) -> None:
        if self.enable_crash_recovery == "true":
            for item in self.paths.processing.iterdir() if self.paths.processing.exists() else []:
                if _is_queue_artifact(item):
                    self.log(f"Ignoring queue metadata file: {item.name}")
                    if item.is_file() or item.is_symlink():
                        item.unlink()
                    continue
                self.log(f"Recovering interrupted file: {item.name}")
                _move_keep(item, self.paths.incoming / item.name)

    def process_incoming_queue(self) -> None:
        items = sorted(self.paths.incoming.iterdir()) if self.paths.incoming.exists() else []
        if self.only_files is not None:
            items = [item for item in items if item.name in self.only_files]
        total = sum(item.is_file() and not _is_queue_artifact(item) for item in items)
        position = 0
        for item in items:
            if _is_queue_artifact(item):
                self.log(f"Ignoring queue metadata file: {item.name}")
                if item.is_file() or item.is_symlink():
                    item.unlink()
                continue
            if not item.is_file():
                self.log(f"Ignoring non-file queue entry: {item.name}")
                continue
            position += 1
            self.batch_position = f"Lecture {position} of {total}" if total > 1 else ""
            if not self.process_file(item):
                self.log_error("Job failed, continuing.")
        self.batch_position = ""

    def process_url_queue(self) -> None:
        tmp_links = self.paths.links.with_suffix(self.paths.links.suffix + ".tmp")
        kept: List[str] = []
        if not self.paths.links.exists():
            self.paths.links.touch()
        urls = [line.rstrip("\n") for line in self.paths.links.read_text(encoding="utf-8").splitlines()]

        def save_kept(extra: Optional[List[str]] = None) -> None:
            lines = kept + (extra or [])
            tmp_links.write_text("".join(f"{line}\n" for line in lines if line), encoding="utf-8")
            _move_replace(tmp_links, self.paths.links)

        for index, raw in enumerate(urls):
            url = raw.rstrip("\n")
            if not url:
                continue
            if url.lstrip().startswith("#"):
                kept.append(url)
                continue
            self.log(f"Downloading URL: {url}")
            stem = f"download_{int(time.time())}_{random.randrange(0, 32768)}"
            out_template = self.paths.incoming / f"{stem}.%(ext)s"
            ytdlp_args = [
                str(self.paths.bin / "yt-dlp"),
                "--no-update",
                "-f",
                self.ytdlp_format,
                "-o",
                str(out_template),
            ]
            if self.ytdlp_max_filesize:
                ytdlp_args.extend(["--max-filesize", self.ytdlp_max_filesize])
            ytdlp_args.extend(shlex.split(self.ytdlp_extra_args))
            ytdlp_args.append(url)
            try:
                result = _run(ytdlp_args)
            except KeyboardInterrupt:
                _cleanup_download_attempt(self.paths.incoming, stem)
                remaining = [url] + [line for line in urls[index + 1 :] if line]
                save_kept(remaining)
                self.log_error(f"Interrupted while downloading {url}; URL queue preserved.")
                raise SystemExit(130)
            if result.returncode != 0:
                _cleanup_download_attempt(self.paths.incoming, stem)
                self.log_error(f"Failed to download {url}")
                self.failed_jobs += 1
                kept.append(url)
                continue
            downloads = sorted(self.paths.incoming.glob(f"{stem}.*"))
            downloaded = next((path for path in downloads if path.is_file() and not _is_queue_artifact(path)), None)
            if downloaded is None:
                _cleanup_download_attempt(self.paths.incoming, stem)
                self.log_error(f"Could not find downloaded file for {url}")
                self.failed_jobs += 1
                kept.append(url)
                continue
            if not self.process_file(downloaded):
                _cleanup_download_attempt(self.paths.incoming, stem)
                if self.skip_reason:
                    self.log_error(f"Commented out in links.txt ({self.skip_reason}): {url}")
                    kept.append(f"# skipped, {self.skip_reason}: {url}")
                else:
                    self.log_error(f"URL job failed, keeping URL for retry: {url}")
                    kept.append(url)
        save_kept()

    def run_queue(self) -> None:
        self.detail("Processing queue...")
        self.recover_processing_queue()
        self.process_incoming_queue()
        self.process_url_queue()


def run_preflight(root: Path) -> None:
    from .preflight import main as preflight_main

    if preflight_main() != 0:
        raise SystemExit(1)


def _truthy(value: Optional[str]) -> bool:
    return str(value or "").strip().lower() in ("1", "true", "yes", "on")


def run_pipeline(
    root: Optional[Path] = None,
    preflight: Optional[bool] = None,
    only_files: Optional[Set[str]] = None,
    course: Optional[str] = None,
) -> int:
    app = App(root)
    app.only_files = only_files
    app.course = course
    app.init_folders()
    should_preflight = preflight
    if should_preflight is None:
        env_preflight = os.environ.get("ULTRANSC_RUN_PREFLIGHT")
        should_preflight = _truthy(env_preflight) if env_preflight is not None else _truthy(app.run_preflight)
    if should_preflight:
        run_preflight(app.paths.root)
    app.acquire_lock()
    try:
        app.check_environment()
        app.init_whisper()
        app.init_model()
        app.clean_incomplete_jobs()
        app.run_queue()
        if app.failed_jobs:
            app.log_error(f"Finished with {app.failed_jobs} failed job(s). See {app.paths.failed} and {app.paths.links}.")
            return 1
        app.log("Queue empty. ULTRANSC completed all tasks.")
        return 0
    except Exception as exc:
        if not isinstance(exc, SystemExit):
            app.log_error("ULTRANSC crashed inside a job. Continuing...")
            raise
        raise
    finally:
        app.release_lock()
