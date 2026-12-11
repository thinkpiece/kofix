#!/usr/bin/env python3
"""End-to-end CLI checks using only Python's standard library and temp files."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unicodedata
import unittest


BINARY = Path(sys.argv.pop(1) if len(sys.argv) > 1 else "dist/nfd2nfc").resolve()


class CLITests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="nfd2nfc-cli-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.name = unicodedata.normalize("NFD", "한글 문서.txt")
        (self.root / self.name).write_bytes(b"unchanged\x00contents")

    def run_cli(self, *args):
        return subprocess.run(
            [str(BINARY), *map(str, args)], cwd=self.root,
            capture_output=True, text=True, check=False,
        )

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
        self.assertIn("1.0.0", self.run_cli("--version").stdout)

    def test_filename_control_characters_are_escaped_in_output(self):
        name = self.name + "\n\x1b[31m"
        (self.root / name).write_text("terminal controls")
        result = self.run_cli("--dry-run", name)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("\x1b", result.stdout)
        self.assertIn("\\n", result.stdout)


if __name__ == "__main__":
    unittest.main()
