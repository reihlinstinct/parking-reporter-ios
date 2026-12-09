"""Synthetic controls prove both current and deleted historical secrets fail."""
# Local runs: these controls only execute when GITLEAKS_BIN points at the checksum-verified scanner.
# CI sets it (see .github/workflows/gitleaks.yml) and really runs them. A local skip because
# GITLEAKS_BIN is unset is NOT a passing detection test.
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCANNER = os.environ.get("GITLEAKS_BIN")
ROOT = Path(__file__).resolve().parents[1]

@unittest.skipUnless(SCANNER, "Set GITLEAKS_BIN to the checksum-verified scanner")
class FullHistoryControls(unittest.TestCase):
    def test_deleted_secret_is_still_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            def git(*args):
                subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)
            git("init")
            git("config", "user.email", "synthetic@example.invalid")
            git("config", "user.name", "Synthetic fixture")
            git("config", "commit.gpgsign", "false")
            (root / "clean.txt").write_text("synthetic clean fixture\n")
            git("add", "."); git("commit", "-m", "clean")
            env = dict(os.environ, GITLEAKS_BIN=SCANNER)
            def scan():
                return subprocess.run(["bash", str(ROOT / "scripts/ci/scan_gitleaks_history.sh")], cwd=root, env=env, capture_output=True).returncode
            self.assertEqual(0, scan())
            # Construct a synthetic detector canary, never a live credential.
            (root / "synthetic.txt").write_text("token = ghp_" + "aB3dE6gH9jK2mN5pQ8sT1vW4yZ7cF0iL3oR6" + "\n")
            git("add", "."); git("commit", "-m", "synthetic negative control")
            self.assertEqual(2, scan())
            git("rm", "synthetic.txt"); git("commit", "-m", "delete fixture")
            self.assertEqual(2, scan())

if __name__ == "__main__":
    unittest.main()
