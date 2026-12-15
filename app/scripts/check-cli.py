"""Regression checks for dfea883. Run after swift build. No weights or microphone."""
from pathlib import Path
import subprocess
import tempfile
import unittest
import unicodedata

CLI = Path(__file__).resolve().parents[1] / ".build/debug/transcribe"


class InputErrors(unittest.TestCase):
    def test_missing_and_unreadable_inputs_never_trap_or_write_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "existing.json"
            output.write_bytes(b"unchanged")
            for name in ("blank.wav", "two words.m4a", "talákayan.mp3", "-name.wav"):
                path = Path(tmp) / name
                for contents, code, reason in [(None, 2, "no such file"), (b"", 1, "could not read"),
                                                (b"not an audio stream", 1, "could not read")]:
                    with self.subTest(name=name, contents=contents):
                        if contents is not None:
                            path.write_bytes(contents)
                        result = subprocess.run([CLI, "--audio", path, "--json", output],
                                                capture_output=True, text=True, timeout=15)
                        self.assertEqual(result.returncode, code, result.stderr)
                        self.assertIn(reason, result.stderr)
                        self.assertIn(name, unicodedata.normalize("NFC", result.stderr))
                        self.assertEqual(output.read_bytes(), b"unchanged")


if __name__ == "__main__":
    unittest.main()
