"""Source regressions; these do not replace inspection of final signed artifacts."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class StorePolicySourcesTest(unittest.TestCase):
    def test_privacy_describes_current_android_profile_not_old_foundation(self):
        policy = (ROOT / 'PRIVACY.md').read_text()
        for stale in ('Standard builds\ndo not package', 'Ares 5.1 supports an opt-in',
                      'auth key would be held', 'Node keys would remain'):
            self.assertNotIn(stale, policy)
        for text in ('including Google\nPlay', 'not available on iOS, macOS, Windows or Linux',
                     'public IP addresses', 'Headscale', 'Failed setup', 'no-backup',
                     'does not disable control-service', 'HTTP gateway and control URLs'):
            self.assertIn(text, policy)

    def test_play_ci_selects_tailnet_without_private_runtime(self):
        workflow = (ROOT / '.github/workflows/release.yml').read_text()
        builds = [line for line in workflow.splitlines() if 'flutter build appbundle ' in line]
        self.assertEqual(len(builds), 2)
        for line in builds:
            for flag in ('ARES_PLAY_BUILD=true', 'ARES_LOCAL_RUNTIME=false',
                         'ARES_EMBEDDED_TAILSCALE=true'):
                self.assertIn('--dart-define=' + flag, line)
        self.assertEqual(workflow.count("ARES_LOCAL_RUNTIME: 'false'"), 2)
        self.assertEqual(workflow.count("ARES_EMBEDDED_TAILSCALE: 'true'"), 2)
        self.assertEqual(workflow.count("ARES_GITHUB_UPGRADE: 'false'"), 2)
        self.assertIn('scripts.test_store_policy_sources', workflow)

    def test_gradle_native_flags_remain_guarded(self):
        source = (ROOT / 'android/app/build.gradle.kts').read_text()
        for gate in ('require(!(localRuntime && playBuild))',
                     'require(!(localRuntime && parked))',
                     'require(localRuntime == dartFlag("ARES_LOCAL_RUNTIME"))',
                     'require(embeddedTailscale == embeddedTailscaleDart)',
                     'require(playBuild == dartFlag("ARES_PLAY_BUILD"))'):
            self.assertIn(gate, source)
        runtime = (ROOT / 'lib/core/services/tailnet_runtime.dart').read_text()
        self.assertIn('Platform.isAndroid', runtime)
        self.assertIn('suspendForBackground()', runtime)


if __name__ == '__main__':
    unittest.main()
