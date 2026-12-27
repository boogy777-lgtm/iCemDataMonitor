"""Verify the manual AddIn import without requiring the proprietary SDK."""
import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]


class ReleaseInputsTests(unittest.TestCase):
    def test_supplied_addin_uses_shared_module_from_release_job_directory(self):
        workflow = (REPO / ".github/workflows/rust-windows-release.yml").read_text(encoding="utf-8")
        job = workflow.split("\n  windows-x64:\n", 1)[1].split("\n  draft-release:", 1)[0]
        [directory] = re.findall(r"(?m)^ +working-directory: (\S+)$", job)
        [relative] = re.findall(r"(?m)^ +Import-Module (\S+/LegacyAddin\.psm1) -Force$", job)
        module = (REPO / directory / relative).resolve()
        self.assertEqual(module, REPO / "shared/icem-addin/tools/LegacyAddin.psm1")
        self.assertTrue(module.is_file())
        self.assertLess(job.index(relative), job.index("$Bundle = Test-LegacyAddinBundle"))
