from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ultransc import home
from ultransc.check_setup import main as check_main
from ultransc.core import App, download_file, run_pipeline

REPO = Path(__file__).resolve().parents[1]


class RootTests(unittest.TestCase):
    def test_environment_variable_wins(self) -> None:
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {"ULTRANSC_HOME": tmp}):
            self.assertEqual(home.resolve_root(), Path(tmp).resolve())

    def test_checkout_is_used_when_running_from_source(self) -> None:
        with patch.dict(os.environ, {"ULTRANSC_HOME": ""}):
            self.assertEqual(home.resolve_root(), REPO)

    def test_installed_copy_uses_home_folder(self) -> None:
        with patch.dict(os.environ, {"ULTRANSC_HOME": ""}), patch.object(home, "source_checkout", return_value=None):
            self.assertEqual(home.resolve_root(), Path.home() / "ULTRANSC")

    def test_packaged_config_matches_repository_config(self) -> None:
        self.assertEqual(home.DEFAULT_CONFIG.read_bytes(), (REPO / "config" / "default.conf").read_bytes())

    def test_check_reports_missing_root_without_creating_it(self) -> None:
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {"ULTRANSC_SKIP_PREFLIGHT": "1"}):
            missing = Path(tmp) / "nope"
            self.assertEqual(check_main(["--root", str(missing)]), 1)
            self.assertFalse(missing.exists())


class QueueTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def app(self, config: str = "") -> App:
        (self.root / "config").mkdir(exist_ok=True)
        (self.root / "config" / "default.conf").write_text(config + "\nMIN_FREE_DISK_MB=1\n", encoding="utf-8")
        app = App(self.root)
        app.init_folders()
        app.fast_mode_value = "true"
        return app

    def transcribe(self, app: App, name: str, content: str, duration: int = 42) -> bool:
        source = app.paths.incoming / name
        source.write_text(content, encoding="utf-8")

        def whisper(wav: Path, out: Path) -> bool:
            for suffix in (".txt", ".json", ".srt"):
                out.with_suffix(suffix).write_text("speech\n", encoding="utf-8")
            return True

        with patch.object(app, "_duration", return_value=duration), patch.object(
            app, "get_mean_volume", return_value="-20"
        ), patch.object(app, "convert_with_filter", return_value=True), patch.object(
            app, "run_whisper", side_effect=whisper
        ):
            return app.process_file(source)

    def test_first_run_creates_config(self) -> None:
        App(self.root).init_folders()
        self.assertEqual((self.root / "config" / "default.conf").read_bytes(), home.DEFAULT_CONFIG.read_bytes())

    def test_local_settings_override_the_defaults(self) -> None:
        self.app("LANGUAGE=en\nTHREADS=3")
        (self.root / "config" / "local.conf").write_text("LANGUAGE=auto\n", encoding="utf-8")
        app = App(self.root)
        self.assertEqual((app.language, app.threads), ("auto", "3"))
        self.assertEqual(app.default_model, "ggml-large-v3-turbo-q5_0.bin")

    def test_same_name_does_not_replace_finished_source(self) -> None:
        app = self.app()
        self.assertTrue(self.transcribe(app, "lecture.mp4", "first"))
        self.assertTrue(self.transcribe(app, "lecture.mp4", "second"))
        self.assertEqual((app.paths.done / "lecture.mp4").read_text(encoding="utf-8"), "first")
        self.assertEqual((app.paths.done / "lecture (2).mp4").read_text(encoding="utf-8"), "second")

    def test_recovery_does_not_replace_new_incoming_file(self) -> None:
        app = self.app()
        (app.paths.processing / "a.mp4").write_text("old", encoding="utf-8")
        (app.paths.incoming / "a.mp4").write_text("new", encoding="utf-8")
        app.recover_processing_queue()
        self.assertEqual((app.paths.incoming / "a.mp4").read_text(encoding="utf-8"), "new")
        self.assertEqual((app.paths.incoming / "a (2).mp4").read_text(encoding="utf-8"), "old")

    def test_interrupted_download_leaves_no_model(self) -> None:
        target = self.root / "ggml-medium.bin"

        def interrupted(url: str, path: Path) -> None:
            Path(path).write_text("half", encoding="utf-8")
            raise KeyboardInterrupt

        with patch("ultransc.core.urlretrieve", side_effect=interrupted), self.assertRaises(KeyboardInterrupt):
            download_file("https://example.test/model", target)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_italian_downloads_and_uses_multilingual_model(self) -> None:
        app = self.app("LANGUAGE=it")
        (app.paths.models / "ggml-medium.en.bin").write_text("english", encoding="utf-8")
        with patch("ultransc.core.urlretrieve", side_effect=lambda url, path: Path(path).write_text("model")) as get:
            app.init_model()
        self.assertTrue(get.call_args[0][0].endswith("/ggml-large-v3-turbo-q5_0.bin"))
        self.assertEqual(app.model, "ggml-large-v3-turbo-q5_0.bin")

    def test_english_still_uses_installed_english_model(self) -> None:
        app = self.app("LANGUAGE=en")
        (app.paths.models / "ggml-small.en.bin").write_text("english", encoding="utf-8")
        with patch("ultransc.core.urlretrieve") as get:
            app.init_model()
        get.assert_not_called()
        self.assertEqual(app.model, "ggml-small.en.bin")

    def test_english_only_model_is_rejected_for_italian(self) -> None:
        app = self.app("LANGUAGE=it\nMODEL=ggml-small.en.bin")
        with self.assertRaises(SystemExit):
            app.init_model()

    def test_conversion_timeout_grows_with_media(self) -> None:
        app = self.app()
        app.media_duration = 9000
        with patch("ultransc.core._run") as run:
            run.return_value.returncode = 0
            app.convert_with_filter(Path("a"), Path("b"), "volume=1", "Stage 1")
        self.assertEqual(run.call_args[1]["timeout"], 9000)

    def test_too_long_url_is_commented_out_and_comments_survive(self) -> None:
        app = self.app("MAX_DURATION=10")
        app.paths.links.write_text("# week 3\nhttps://example.test/long\n", encoding="utf-8")

        def download(args, **kwargs):
            template = args[args.index("-o") + 1]
            Path(template.replace("%(ext)s", "webm")).write_text("media", encoding="utf-8")
            return type("Result", (), {"returncode": 0})()

        with patch("ultransc.core._run", side_effect=download), patch.object(app, "_duration", return_value=20):
            app.process_url_queue()
        self.assertEqual(
            app.paths.links.read_text(encoding="utf-8").splitlines(),
            ["# week 3", "# skipped, 20s long, over MAX_DURATION=10: https://example.test/long"],
        )
        self.assertEqual(app.failed_jobs, 1)

    def test_failed_job_sets_exit_code(self) -> None:
        self.app()
        (self.root / "queue" / "incoming" / "bad.mp4").write_text("x", encoding="utf-8")
        with patch.object(App, "check_environment"), patch.object(App, "init_whisper"), patch.object(
            App, "init_model"
        ), patch.object(App, "_duration", return_value=None):
            self.assertEqual(run_pipeline(self.root, preflight=False), 1)
            self.assertEqual(run_pipeline(self.root, preflight=False), 0)


if __name__ == "__main__":
    unittest.main()
