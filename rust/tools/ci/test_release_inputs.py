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

    def test_only_the_approved_external_beta_can_leave_draft(self):
        workflow = (REPO / '.github/workflows/rust-windows-release.yml').read_text(encoding='utf-8')
        draft, promotion = workflow.split('\n  publish-approved-beta:\n')
        self.assertIn('--draft --prerelease', draft)
        self.assertNotIn('--method PATCH', draft)
        guard, steps = promotion.split('    steps:\n', 1)
        for condition in ("needs: [windows-x64, draft-release]", "github.event_name == 'push'",
                          "github.ref == 'refs/heads/main'", "github.repository == 'boogy777-lgtm/iCemDataMonitor'",
                          "github.event.before == 'f43d535dd45bd546f6768ffb5d4f2669cb1d39c9'",
                          "needs.windows-x64.outputs.version == '0.2.0-beta.3'",
                          "needs.windows-x64.outputs.package == 'external'"):
            self.assertIn(condition, guard)
        checks, result = steps.split('gh api --method PATCH')
        for assertion in ('ci.yml legacy-ci.yml', '.head_sha == $sha', 'success) break',
                          'tag=rust-v0.2.0-beta.3', '.target_commitish == $sha',
                          '(.assets | length) == 2', '.digest == $digest', '.digest == $sum',
                          '.draft and .prerelease', 'matching-refs/tags/'):
            self.assertIn(assertion, checks)
        self.assertIn('-F draft=false -F prerelease=true -f make_latest=false', result)
        self.assertIn('git/ref/tags/$tag', result)
        self.assertNotIn('git push', promotion)
        self.assertIn('Удаление данных необратимо', draft)
        self.assertIn('Резервные копии не создаются', draft)
        self.assertNotIn('Автоматического удаления нет', draft)
