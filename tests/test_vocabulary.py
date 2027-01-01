from __future__ import annotations

import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ultransc.cli import main as cli_main
from ultransc.core import App, _take_prompt
from ultransc.vocabulary import MAX_CHARACTERS, load_vocabulary, match_course


class VocabularyTests(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.app = App(self.root)
        self.app.init_folders()
        self.folder = self.app.paths.vocabulary_dir

    def write(self, name: str, text: str) -> None:
        (self.folder / f"{name}.txt").write_text(text, encoding="utf-8")

    def test_first_run_creates_an_empty_general_list(self) -> None:
        self.assertTrue((self.folder / "general.txt").is_file())
        self.assertEqual(load_vocabulary(self.folder, "Lecture").prompt, "")

    def test_course_is_found_in_the_recording_name(self) -> None:
        names = ["circuits", "circuits-lab", "ai"]
        self.assertEqual(match_course(names, "Circuits_Lab 03"), "circuits-lab")
        self.assertEqual(match_course(names, "2026 circuits 07"), "circuits")
        self.assertEqual(match_course(names, "Main lecture"), "")

    def test_course_terms_come_first_without_duplicates(self) -> None:
        self.write("general", "Torino\nkarnaugh map\n")
        self.write("circuits", "# signals\nKarnaugh map  # K-map\n\nTellegen\n")
        words = load_vocabulary(self.folder, "Circuits 02")
        self.assertEqual((words.course, words.prompt), ("circuits", "Karnaugh map, Tellegen, Torino."))
        self.assertEqual(load_vocabulary(self.folder, "Voice 12", "circuits").course, "circuits")

    def test_long_lists_are_cut_to_what_whisper_accepts(self) -> None:
        self.write("general", "\n".join(f"term number {i}" for i in range(100)))
        words = load_vocabulary(self.folder, "x")
        self.assertLessEqual(len(words.prompt), MAX_CHARACTERS)
        self.assertEqual(len(words.terms) + words.dropped, 100)
        self.assertEqual(words.terms[0], "term number 0")

    def whisper_args(self) -> list:
        with patch.object(self.app, "_run_with_progress", return_value=0) as run:
            self.app.run_whisper(Path("a.wav"), Path("a"))
        return run.call_args[0][0]

    def test_prompt_is_kept_for_the_whole_lecture(self) -> None:
        self.app.whisper_flags = {"--max-context", "--carry-initial-prompt"}
        self.app.vocabulary_prompt = "Tellegen."
        args = self.whisper_args()
        self.assertEqual(args[args.index("--prompt") + 1], "Tellegen.")
        self.assertIn("--carry-initial-prompt", args)
        self.assertGreater(int(args[args.index("--max-context") + 1]), 0)

    def test_prompt_from_whisper_args_still_works(self) -> None:
        self.assertEqual(_take_prompt(["-tr", "--prompt", "course lecture", "-sns"]), (["-tr", "-sns"], "course lecture"))
        self.app.whisper_flags = {"--max-context"}
        self.app.whisper_args = '--prompt "course lecture" -sns'
        self.app.vocabulary_prompt = "Tellegen."
        args = self.whisper_args()
        self.assertEqual(args.count("--prompt"), 1)
        self.assertEqual(args[args.index("--prompt") + 1], "Tellegen., course lecture")
        self.assertNotEqual(args[args.index("--max-context") + 1], "0")
        self.assertIn("-sns", args)

    def test_no_prompt_or_a_careful_retry_uses_no_context(self) -> None:
        self.app.whisper_flags = {"--max-context", "--carry-initial-prompt"}
        for prompt, careful in (("", False), ("Tellegen.", True)):
            self.app.vocabulary_prompt, self.app.careful = prompt, careful
            args = self.whisper_args()
            self.assertEqual(args[args.index("--max-context") + 1], "0")
            self.assertNotIn("--prompt", args)

    def test_course_option(self) -> None:
        self.write("circuits", "Tellegen\n")
        with patch("ultransc.cli.run_pipeline", return_value=0) as run:
            self.assertEqual(cli_main(["--root", str(self.root), "--course", "circuits"]), 0)
        run.assert_called_once_with(self.root, preflight=None, course="circuits")
        with contextlib.redirect_stderr(io.StringIO()) as err, self.assertRaises(SystemExit):
            cli_main(["--root", str(self.root), "--course", "nope"])
        self.assertIn("Found: circuits", err.getvalue())

    def test_italian_prefers_turbo_over_medium(self) -> None:
        self.app.language, self.app.ram_gb = "it", 8
        for name in ("ggml-medium.en.bin", "ggml-medium.bin", "ggml-large-v3-turbo-q5_0.bin"):
            (self.app.paths.models / name).write_bytes(b"x")
        self.assertEqual(self.app.choose_model(), "ggml-large-v3-turbo-q5_0.bin")
        self.app.language = "en"
        self.assertEqual(self.app.choose_model(), "ggml-medium.en.bin")


if __name__ == "__main__":
    unittest.main()
