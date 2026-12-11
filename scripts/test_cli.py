#!/usr/bin/env python3
"""End-to-end CLI checks using only Python's standard library and temp files."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unicodedata
import unittest


BINARY = Path(sys.argv.pop(1) if len(sys.argv) > 1 else "dist/kofix").resolve()


def misread(name, encoding="latin-1"):
    """The name a program shows when it reads CP949 bytes as Western text."""
    return name.encode("cp949").decode(encoding)


class CLITests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="kofix-cli-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def run_cli(self, *args):
        return subprocess.run(
            [str(BINARY), *map(str, args)], cwd=self.root,
            capture_output=True, text=True, check=False,
        )

    def names(self, folder="."):
        return sorted(os.listdir(self.root / folder))


class NormalizationTests(CLITests):
    def setUp(self):
        super().setUp()
        self.name = unicodedata.normalize("NFD", "한글 문서.txt")
        (self.root / self.name).write_bytes(b"unchanged\x00contents")

    def test_preview_is_read_only_then_conversion_is_idempotent(self):
        preview = self.run_cli("--dry-run", ".")
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertIn("1 to rename", preview.stdout)
        self.assertIn(self.name, os.listdir(self.root))
        converted = self.run_cli(".")
        self.assertEqual(converted.returncode, 0, converted.stdout)
        self.assertIn("1 converted", converted.stdout)
        self.assertIn("한글 문서.txt", os.listdir(self.root))
        self.assertEqual((self.root / "한글 문서.txt").read_bytes(), b"unchanged\x00contents")
        again = self.run_cli(".")
        self.assertEqual(again.returncode, 0)
        self.assertIn("0 converted", again.stdout)

    def test_multiple_inputs_and_spaces(self):
        second = unicodedata.normalize("NFD", "두 번째.pdf")
        (self.root / second).write_text("second")
        result = self.run_cli(self.name, second)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("2 converted", result.stdout)

    def test_shallow_leaves_grandchild_unchanged(self):
        child = self.root / "child"
        child.mkdir()
        (child / self.name).write_text("child")
        result = self.run_cli("--shallow", ".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(self.name, os.listdir(child))

    def test_dash_prefixed_path_after_separator(self):
        name = "-" + self.name
        (self.root / name).write_text("dash")
        result = self.run_cli("--", name)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("-한글 문서.txt", os.listdir(self.root))

    def test_missing_input_returns_error_and_processes_valid_path(self):
        result = self.run_cli("missing", self.name)
        self.assertEqual(result.returncode, 1)
        self.assertIn("1 converted", result.stdout)
        self.assertIn("1 errors", result.stdout)

    def test_usage_and_help_exit_codes(self):
        self.assertEqual(self.run_cli().returncode, 2)
        self.assertEqual(self.run_cli("--unknown").returncode, 2)
        self.assertEqual(self.run_cli("--help").returncode, 0)
        self.assertIn("2.0.0", self.run_cli("--version").stdout)

    def test_filename_control_characters_are_escaped_in_output(self):
        name = self.name + "\n\x1b[31m"
        (self.root / name).write_text("terminal controls")
        result = self.run_cli("--dry-run", name)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("\x1b", result.stdout)
        self.assertIn("\\n", result.stdout)


class EncodingRepairTests(CLITests):
    KOREAN = ["한글 문서.txt", "보고서(최종).hwp", "회의록 2024년 3월.docx", "똠방각하.avi", "가격 100€.txt"]

    def test_misread_names_are_restored_with_their_contents(self):
        for index, name in enumerate(self.KOREAN):
            (self.root / misread(name)).write_bytes(b"data %d\x00" % index)
        result = self.run_cli(".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("%d converted" % len(self.KOREAN), result.stdout)
        self.assertEqual(self.names(), sorted(self.KOREAN))
        for index, name in enumerate(self.KOREAN):
            self.assertEqual((self.root / name).read_bytes(), b"data %d\x00" % index)
        self.assertIn("0 converted", self.run_cli(".").stdout)

    def test_names_read_as_windows_1252_are_restored(self):
        # 0x8C is "Œ" in Windows-1252 and a control character in Latin-1.
        (self.root / misread("똠방각하.avi", "cp1252")).write_text("x")
        self.assertEqual(self.run_cli(".").returncode, 0)
        self.assertEqual(self.names(), ["똠방각하.avi"])

    def test_misread_folder_is_restored_after_its_children(self):
        folder = self.root / misread("자료")
        folder.mkdir()
        (folder / misread("한글 문서.txt")).write_text("x")
        result = self.run_cli(misread("자료"))
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.names(), ["자료"])
        self.assertEqual(self.names("자료"), ["한글 문서.txt"])

    def test_dry_run_names_each_kind_of_change_and_changes_nothing(self):
        (self.root / misread("한글 문서.txt")).write_text("x")
        (self.root / unicodedata.normalize("NFD", "사진.jpg")).write_text("x")
        (self.root / "DECLARAÇÃO.pdf").write_text("x")
        before = self.names()
        result = self.run_cli("--dry-run", ".")
        self.assertEqual(result.returncode, 0, result.stdout)
        lines = result.stdout.splitlines()
        self.assertEqual(sum(line.startswith("FIX") for line in lines), 1, result.stdout)
        self.assertEqual(sum(line.startswith("NFC") for line in lines), 1, result.stdout)
        self.assertEqual(sum(line.startswith("MAYBE") for line in lines), 1, result.stdout)
        self.assertTrue(any(line.startswith("FIX") and "한글 문서.txt" in line for line in lines))
        self.assertTrue(any(line.startswith("MAYBE") and "DECLARA플O.pdf" in line for line in lines))
        self.assertIn("2 to rename", result.stdout)
        self.assertIn("1 uncertain left out", result.stdout)
        self.assertEqual(self.names(), before)

    def test_uncertain_name_is_left_alone_unless_asked(self):
        (self.root / "DECLARAÇÃO.pdf").write_text("x")
        result = self.run_cli(".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("0 converted", result.stdout)
        self.assertEqual(self.names(), ["DECLARAÇÃO.pdf"])
        result = self.run_cli("--include-uncertain", ".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.names(), ["DECLARA플O.pdf"])
        # The finished rename is still reported as an uncertain one.
        self.assertIn("[encoding, uncertain]", result.stdout)
        self.assertIn("1 uncertain encoding", result.stdout)

    def test_path_through_a_symlink_and_dot_dot_selects_what_the_system_resolves(self):
        (self.root / "from" / "sub").mkdir(parents=True)
        (self.root / "shortcut").symlink_to("from/sub")
        broken = misread("한글.txt")
        (self.root / "from" / broken).write_text("physical")
        (self.root / broken).write_text("lexical")
        argument = "shortcut/../" + broken
        self.assertEqual((self.root / argument).read_text(), "physical")
        result = self.run_cli(argument)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual((self.root / "from" / "한글.txt").read_text(), "physical")
        self.assertEqual((self.root / broken).read_text(), "lexical")

    def test_missing_folder_before_dot_dot_is_an_error(self):
        broken = misread("한글.txt")
        (self.root / broken).write_text("x")
        result = self.run_cli("--dry-run", "NO_SUCH/../" + broken)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("0 to rename", result.stdout)

    def test_regular_file_before_dot_dot_is_an_error_and_renames_nothing(self):
        broken = misread("한글.txt")
        (self.root / broken).write_text("x")
        (self.root / "notdir").write_text("x")
        for argument in ("notdir/..", "notdir/../" + broken):
            result = self.run_cli(argument)
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("0 converted", result.stdout)
        self.assertEqual(self.names(), sorted([broken, "notdir"]))

    def test_named_pipe_keeps_its_name(self):
        os.mkfifo(self.root / misread("한글"), 0o600)
        result = self.run_cli(".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("0 converted", result.stdout)
        self.assertEqual(self.names(), [misread("한글")])

    def test_nfc_only_leaves_misread_names_and_still_normalizes(self):
        broken = misread("한글 문서.txt")
        (self.root / broken).write_text("x")
        (self.root / unicodedata.normalize("NFD", "사진.jpg")).write_text("x")
        result = self.run_cli("--nfc-only", ".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("1 converted", result.stdout)
        self.assertEqual(self.names(), sorted([broken, "사진.jpg"]))

    def test_nfc_only_and_include_uncertain_together_are_a_usage_error(self):
        (self.root / misread("한글 문서.txt")).write_text("x")
        result = self.run_cli("--nfc-only", "--include-uncertain", ".")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.names(), [misread("한글 문서.txt")])

    def test_ordinary_western_names_are_untouched(self):
        western = ["20°C.txt", "Ärzte.mp3", "café.txt", "Spacer 1½×¾×6 in.step", "ÆØÅæøå-font.svg"]
        for name in western:
            (self.root / name).write_text("x")
        result = self.run_cli(".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("0 converted", result.stdout)
        self.assertEqual(self.names(), sorted(western))

    def test_two_entries_with_one_restored_name_are_both_kept(self):
        first, second = misread("똠방각하.avi"), misread("똠방각하.avi", "cp1252")
        (self.root / first).write_text("first")
        (self.root / second).write_text("second")
        preview = self.run_cli("--dry-run", ".")
        self.assertEqual(preview.returncode, 1)
        self.assertIn("2 blocked", preview.stdout)
        result = self.run_cli(".")
        self.assertEqual(result.returncode, 1)
        self.assertIn("0 converted", result.stdout)
        self.assertEqual(self.names(), sorted([first, second]))
        self.assertEqual((self.root / first).read_text(), "first")
        self.assertEqual((self.root / second).read_text(), "second")

    def test_existing_restored_name_is_never_overwritten(self):
        (self.root / misread("한글 문서.txt")).write_text("broken")
        (self.root / "한글 문서.txt").write_text("existing")
        result = self.run_cli(".")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(self.names(), sorted([misread("한글 문서.txt"), "한글 문서.txt"]))
        self.assertEqual((self.root / "한글 문서.txt").read_text(), "existing")
        self.assertEqual((self.root / misread("한글 문서.txt")).read_text(), "broken")

    def test_invisible_and_control_characters_of_misread_names_are_escaped(self):
        # 1강.mp4 is shown with a soft hyphen (U+00AD); 똠 starts with the C1 control U+008C.
        (self.root / misread("1강.mp4")).write_text("x")
        (self.root / misread("똠방각하.avi")).write_text("x")
        result = self.run_cli("--dry-run", ".")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("\\u{AD}", result.stdout)
        self.assertIn("\\u{8C}", result.stdout)
        self.assertNotIn("­", result.stdout)
        self.assertNotIn("\u008c", result.stdout)


if __name__ == "__main__":
    unittest.main()
