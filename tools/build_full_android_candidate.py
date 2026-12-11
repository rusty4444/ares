"""Named full private Android profile. No Vault, signing or publication.

The parent's secured signer may call build_configuration() and merge its private
signing environment afterwards. The CLI deliberately uses an environment allowlist.
Debug proof always uses the existing isolated localdebug application id.
"""
from __future__ import annotations
import argparse
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PROFILE = ROOT / 'tools/android_full_candidate_profile.json'


def build_configuration(*, proof: bool, cache: Path, build_number: str | None = None):
    profile = json.loads(PROFILE.read_text())
    if (profile.get('name') != 'full-private-candidate' or
            profile.get('target_platform') != 'android-arm64' or
            profile.get('split_per_abi') is not False or
            profile['environment'].get('ARES_BUILD_PROFILE') != 'full-private-candidate'):
        raise ValueError('Invalid full candidate profile identity/ABI/split contract')
    if profile['environment']['ARES_LOCAL_RUNTIME'] != 'true' or profile['environment']['ARES_EMBEDDED_TAILSCALE'] != 'true':
        raise ValueError('Full candidate requires both native features')
    for name, value in profile['dart_defines'].items():
        if value != profile['environment'][name]:
            raise ValueError(f'Environment/Dart flag mismatch: {name}')
    if not cache.is_dir():
        raise ValueError('Explicit existing verified runtime cache required')
    env = {k: os.environ[k] for k in ('HOME', 'USER', 'LANG', 'TMPDIR') if k in os.environ}
    java = '/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home'
    sdk = str(Path.home() / 'Library/Android/sdk')
    env.update(profile['environment'])
    env.update(JAVA_HOME=java, ANDROID_HOME=sdk, ANDROID_SDK_ROOT=sdk,
               PATH=f'{java}/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin',
               GRADLE_USER_HOME='/Volumes/Storage/Hermes/gradle-home',
               ARES_LOCAL_RUNTIME_CACHE=str(cache.resolve()),
               GRADLE_OPTS='-Dorg.gradle.daemon=false -Dorg.gradle.configuration-cache=false -Dorg.gradle.workers.max=2 -Dorg.gradle.parallel=false -Dorg.gradle.jvmargs=-Xmx2048m',
               JAVA_TOOL_OPTIONS='-XX:ActiveProcessorCount=2', CMAKE_BUILD_PARALLEL_LEVEL='2', CI='true')
    command = ['flutter', 'build', 'apk', '--debug' if proof else '--release', '--no-pub',
               '--target-platform', profile['target_platform']]
    if proof:
        env['ARES_GITHUB_UPGRADE'] = 'false'
        command += ['--target', 'lib/full_feature_smoke_main.dart']
    if build_number:
        if not build_number.isdecimal() or int(build_number) < 1:
            raise ValueError('Invalid build number')
        command.append(f'--build-number={build_number}')
    command += [f'--dart-define={key}={value}' for key, value in profile['dart_defines'].items()]
    return env, command


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--proof-debug', action='store_true')
    parser.add_argument('--runtime-cache', required=True, type=Path)
    parser.add_argument('--build-number')
    args = parser.parse_args()
    if (ROOT / 'key.properties').exists():
        raise SystemExit('Refusing inherited key.properties')
    env, command = build_configuration(proof=args.proof_debug, cache=args.runtime_cache, build_number=args.build_number)
    subprocess.run(command, cwd=ROOT, env=env, check=True)
    apk = ROOT / 'build/app/outputs/flutter-apk' / ('app-debug.apk' if args.proof_debug else 'app-release.apk')
    verification = ['python3', '-m', 'tools.verify_full_android_candidate', '--apk', str(apk)]
    if args.proof_debug:
        verification.append('--proof-debug')
    subprocess.run(verification, cwd=ROOT, env=env, check=True)

if __name__ == '__main__':
    main()
