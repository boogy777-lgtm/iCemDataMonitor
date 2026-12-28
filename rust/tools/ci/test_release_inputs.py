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

    def test_public_and_private_paths_are_disjoint(self):
        workflows = REPO / '.github/workflows'
        workflow = (workflows / 'rust-windows-release.yml').read_text(encoding='utf-8')
        resolution, build = workflow.split('\n  windows-x64:\n')
        self.assertIn("if ($Package -eq 'embedded' -and $env:PRIVATE_REPO -ne 'true')", resolution)
        self.assertIn("PRIVATE_REPO: ${{ github.event.repository.private }}", resolution)
        self.assertIn("needs.resolve-version.result == 'success'", build)
        self.assertIn("if ($env:ICEM_PACKAGE -eq 'external')", build)
        self.assertIn("if: needs.resolve-version.outputs.package == 'external'", build)
        self.assertIn("if ($Hash -cne $env:SETUP_SHA256)", build)
        self.assertIn("--draft --prerelease", build)
        self.assertNotIn('gh release edit', build)
        self.assertIn("paths: ['.github/rust-beta.version']", resolution)
        requested = (REPO / '.github/rust-beta.version').read_text(encoding='utf-8').strip()
        self.assertRegex(requested, r'^\d+\.\d+\.\d+-beta\.[1-9]\d*$')
        sdk = (workflows / 'rust-addin-build.yml').read_text(encoding='utf-8')
        self.assertIn("if: github.event.repository.private == true && github.ref == 'refs/heads/main'", sdk)
        runtime = (workflows / 'opc-runtime-acceptance.yml').read_text(encoding='utf-8')
        self.assertIn('needs: require-private-ci\n    if: github.event.repository.private == true', runtime)
        self.assertIn('Test-SharedOpcRuntimeSafety.ps1', runtime)
