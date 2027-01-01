from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ultransc.cli import main as cli_main
from ultransc.core import VAD_MODEL, App
from ultransc.library import build_library
from ultransc.transcripts import Line, audio_extension, find_loops, has_words, load_lectures, search
from ultransc.watch import finished_copying, snapshot, watch


def lines(*texts: str) -> list:
    return [Line(i * 10_000, (i + 1) * 10_000, text) for i, text in enumerate(texts)]


def transcript(*texts: str) -> str:
    return json.dumps(
        {
            "transcription": [
                {"offsets": {"from": line.start_ms, "to": line.end_ms}, "text": f" {line.text}"} for line in lines(*texts)
            ]
        }
    )


class LoopTests(unittest.TestCase):
    def test_finds_one_line_and_two_line_loops(self) -> None:
        one = find_loops(lines("Start.", *["Thank you."] * 5, "End."))
        self.assertEqual([(loop.first, loop.last, loop.pattern) for loop in one], [(1, 5, 1)])
        two = find_loops(lines("Start.", *["So it is.", "And then."] * 4, "End."))
        self.assertEqual([(loop.first, loop.last, loop.pattern) for loop in two], [(1, 8, 2)])

    def test_normal_speech_and_silence_markers_are_not_loops(self) -> None:
        self.assertEqual(find_loops(lines("Yes.", "Yes.", "Yes.", "Now, matrices.")), [])
        self.assertEqual(find_loops(lines(*["[BLANK_AUDIO]"] * 20)), [])

    def test_lecture_of_only_dots_is_a_loop_without_words(self) -> None:
        self.assertEqual(len(find_loops(lines(*["."] * 50))), 1)
        self.assertFalse(has_words(".\n.\n[BLANK_AUDIO]\n"))
        self.assertTrue(has_words("[BLANK_AUDIO]\nHello.\n"))


class LibraryTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def lecture(self, name: str, *texts: str) -> Path:
        folder = self.root / "workspace" / name
        folder.mkdir(parents=True)
        (folder / "transcript.json").write_text(transcript(*texts), encoding="utf-8")
        return folder

    def test_search_ignores_case_accents_and_line_breaks(self) -> None:
        self.lecture("Algebra_20260101_090000_12", "La probabilità è", "condizionata, oggi.", "Fine.")
        lectures = load_lectures(self.root)
        self.assertEqual(lectures[0].title, "Algebra")
        self.assertEqual(lectures[0].date, "2026-01-01 09:00")
        self.assertEqual([hit.line for hit in search(lectures, "PROBABILITA e condizionata")], [0])
        self.assertEqual(search(lectures, "..."), [])

    def test_search_counts_a_loop_once(self) -> None:
        self.lecture("Talk_20260101_090000", "Intro.", *["Thank you."] * 30)
        self.assertEqual(len(search(load_lectures(self.root), "thank you")), 1)

    def test_unreadable_transcripts_are_skipped(self) -> None:
        self.lecture("Good_20260101_090000", "Hello.")
        bad = self.lecture("Bad_20260101_090000", "x")
        (bad / "transcript.json").write_text("{", encoding="utf-8")
        self.assertEqual([item.title for item in load_lectures(self.root)], ["Good"])

    def test_page_is_safe_and_links_audio(self) -> None:
        folder = self.lecture("Web_20260101_090000", "Close it with </script><b>.")
        (folder / "source.mp3").write_bytes(b"ID3audio")
        page = build_library(self.root)
        html = page.read_text(encoding="utf-8")
        self.assertEqual(html.count("</script>"), 1)
        self.assertIn('"audio":"audio/1.mp3"', html)
        self.assertEqual((page.parent / "audio" / "1.mp3").read_bytes(), b"ID3audio")
        build_library(self.root)
        self.assertEqual(len(list((page.parent / "audio").iterdir())), 1)

    def test_old_audio_without_extension_is_recognised(self) -> None:
        raw = self.root / "raw_input"
        raw.write_bytes(b"\x00\x00\x00\x20ftypM4A ")
        self.assertEqual(audio_extension(raw), ".m4a")

    def test_commands(self) -> None:
        self.lecture("Algebra_20260101_090000", "The determinant is zero.")
        self.lecture("Broken_20260102_090000", *["."] * 40)
        root = ["--root", str(self.root)]
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(cli_main(["search", "determinant", *root]), 0)
            self.assertEqual(cli_main(["search", "eigenvalue", *root]), 1)
            self.assertEqual(cli_main(["doctor", *root]), 1)
            self.assertEqual(cli_main(["open", "--no-browser", *root]), 0)
        self.assertIn("Algebra  0:00:00", out.getvalue())
        self.assertIn("98%  Broken", out.getvalue())
        self.assertIn("2 lecture(s)", out.getvalue())


class PipelineTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = App(Path(tmp.name).resolve())
        self.app.init_folders()
        self.app.fast_mode_value = "true"

    def run_job(self, *results: list) -> bool:
        source = self.app.paths.incoming / "talk.mp3"
        source.write_bytes(b"ID3audio")
        attempts = iter(results)

        def whisper(wav: Path, out: Path) -> bool:
            texts = next(attempts)
            out.with_suffix(".json").write_text(transcript(*texts), encoding="utf-8")
            for suffix in (".txt", ".srt"):
                out.with_suffix(suffix).write_text("\n".join(texts) + "\n", encoding="utf-8")
            return True

        with patch.object(self.app, "_duration", return_value=60), patch.object(
            self.app, "get_mean_volume", return_value="-20"
        ), patch.object(self.app, "convert_with_filter", return_value=True), patch.object(
            self.app, "run_whisper", side_effect=whisper
        ) as self.whisper:
            return self.app.process_file(source)

    def text(self) -> str:
        return next(self.app.paths.workspace.glob("talk_*/transcript.txt")).read_text(encoding="utf-8")

    def test_repetitive_transcript_is_retried_and_replaced(self) -> None:
        self.assertTrue(self.run_job(["Hi.", *["Thank you."] * 9], ["Hi.", "Real words."]))
        self.assertIn("Real words.", self.text())
        self.assertFalse(list(self.app.paths.workspace.glob("*/transcript_retry*")))

    def test_first_transcript_is_kept_when_the_retry_is_no_better(self) -> None:
        self.assertTrue(self.run_job(["First.", *["Thank you."] * 9], ["Second.", *["Bye."] * 12]))
        self.assertIn("First.", self.text())

    def test_good_transcript_is_not_retried(self) -> None:
        self.assertTrue(self.run_job(["One.", "Two.", "Three."]))
        self.assertEqual(self.whisper.call_count, 1)
        folder = next(self.app.paths.workspace.glob("talk_*"))
        self.assertTrue((folder / "source.mp3").samefile(self.app.paths.done / "talk.mp3"))
        self.assertEqual(json.loads((folder / "info.json").read_text(encoding="utf-8"))["title"], "talk")

    def test_recording_without_speech_fails_and_leaves_no_transcript(self) -> None:
        silent = [["."] * 40, ["."] * 40]
        self.assertFalse(self.run_job(*silent))
        self.assertEqual(list(self.app.paths.workspace.iterdir()), [])
        self.assertTrue((self.app.paths.failed / "talk.mp3").exists())

    def test_silence_skipping_is_used_only_when_available(self) -> None:
        with patch.object(self.app, "_run_with_progress", return_value=0) as run:
            self.app.run_whisper(Path("a.wav"), Path("a"))
            self.assertNotIn("--vad", run.call_args[0][0])
            self.app.whisper_flags = {"--vad", "--max-context", "--print-progress"}
            (self.app.paths.models / VAD_MODEL).write_bytes(b"x")
            self.app.run_whisper(Path("a.wav"), Path("a"))
            self.assertNotIn("--vad", run.call_args[0][0])
            self.app.careful = True
            self.app.run_whisper(Path("a.wav"), Path("a"))
            args = run.call_args[0][0]
        self.assertIn("--vad", args)
        self.assertEqual(args[args.index("--max-context") + 1], "0")

    def test_voice_model_with_wrong_checksum_is_rejected(self) -> None:
        with patch("ultransc.core.urlretrieve", side_effect=lambda url, path: Path(path).write_bytes(b"bad")):
            self.app.ensure_vad_model()
        self.assertEqual(list(self.app.paths.models.iterdir()), [])

    def test_whisper_output_and_progress(self) -> None:
        code = "import sys; print('words'); [print('progress = %d%%' % p, file=sys.stderr) for p in (25, 50, 100)]; sys.exit(3)"
        out = io.StringIO()
        self.app.batch_position, self.app.current_name = "Lecture 2 of 5", "talk.mp3"
        with contextlib.redirect_stdout(out):
            self.assertEqual(self.app._run_with_progress([sys.executable, "-c", code], timeout=30), 3)
        self.assertIn("Lecture 2 of 5 · talk.mp3 · 50%", out.getvalue())
        self.assertNotIn("words", out.getvalue())
        self.assertIn("words", (self.app.paths.logs / "whisper.log").read_text(encoding="utf-8"))
        self.assertEqual(self.app._progress_text(40, 480), "  Lecture 2 of 5 · talk.mp3 · 40% · about 12 min left")

    def test_whisper_is_stopped_at_the_time_limit(self) -> None:
        self.assertNotEqual(
            self.app._run_with_progress([sys.executable, "-c", "import time; time.sleep(30)"], timeout=0.2), 0
        )


class WatchTests(unittest.TestCase):
    def test_waits_until_a_file_stops_changing(self) -> None:
        self.assertEqual(finished_copying({}, {"a": (5, 1)}), set())
        self.assertEqual(finished_copying({"a": (5, 1)}, {"a": (9, 2)}), set())
        self.assertEqual(finished_copying({"a": (9, 2), "b": (0, 1)}, {"a": (9, 2), "b": (0, 1)}), {"a"})

    def test_processes_only_finished_files_and_leaves_partial_downloads(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            incoming = root / "queue" / "incoming"
            incoming.mkdir(parents=True)
            (incoming / "a.mp3").write_bytes(b"x")
            (incoming / "b.mp3.part").write_bytes(b"x")
            self.assertEqual(set(snapshot(incoming)), {"a.mp3"})
            with patch("ultransc.watch.run_pipeline", return_value=0) as run, patch("ultransc.watch.notify") as notify:
                watch(root, rounds=2, interval=0)
            run.assert_called_once_with(root, preflight=False, only_files={"a.mp3"}, course=None)
            notify.assert_called_once_with("Transcribed a.mp3")
            app = App(root)
            app.init_folders()
            app.only_files = {"a.mp3"}
            with patch.object(app, "process_file", return_value=True) as process:
                app.process_incoming_queue()
            self.assertEqual([call[0][0].name for call in process.call_args_list], ["a.mp3"])
            self.assertTrue((incoming / "b.mp3.part").exists())

    def test_failed_link_is_not_retried_until_the_list_changes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "queue").mkdir()
            (root / "queue" / "links.txt").write_text("https://example.test/a\n", encoding="utf-8")
            with patch("ultransc.watch.run_pipeline", return_value=1) as run, patch("ultransc.watch.notify"):
                watch(root, rounds=4, interval=0)
            self.assertEqual(run.call_count, 1)


if __name__ == "__main__":
    unittest.main()
