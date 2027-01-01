import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Provenance gate for the committed `libserverpod_argon2.so` prebuilts.
///
/// A glibc dynamic loader cannot resolve bionic-only symbols, so a blob that
/// was linked for Android (for example one referencing `getauxval` with no
/// `NEEDED` libc entry, as `binary/linux-arm64` once was) fails at `dlopen`
/// and the app dies with "Could not load serverpod_argon2" at runtime. The
/// scan below is a deliberately blunt ASCII substring proxy over each blob,
/// scoped per platform:
///
/// - `linux-*`: no bionic-only symbol names (a handful beyond the one that
///   caused the incident; on glibc these never appear in a correct build).
///   On `android-*` such names are legitimate — bionic libc exports them.
/// - `android-*`: must mention `libc.so`, i.e. declare their libc in
///   `DT_NEEDED` the way the NDK toolchain does; a blob without it failed
///   to load in exactly this incident's shape.
///
/// `native_src/build_binaries.sh` runs the real nm/readelf checks on every
/// blob it builds; this gate backstops hand-dropped binaries.
void main() {
  const bionicOnlySymbols = [
    'getauxval',
    '__system_property_get',
    '__android_log_print',
    'android_set_abort_message',
  ];

  List<File> libsFor(String platformPrefix) {
    final binaryRoot = Directory('third_party/serverpod_argon2/binary');
    expect(binaryRoot.existsSync(), isTrue, reason: 'run from the repo root');
    return binaryRoot
        .listSync()
        .whereType<Directory>()
        .where(
          // Directory.path ends with a separator, so pathSegments.last would
          // be empty; take the last non-empty segment.
          (target) {
            final segments = target.uri.pathSegments.where((s) => s.isNotEmpty);
            return segments.last.startsWith(platformPrefix);
          },
        )
        .expand(
          (target) => target.listSync().whereType<File>().where(
            (f) => f.path.endsWith('.so'),
          ),
        )
        .toList();
  }

  test('committed linux argon2 prebuilts carry no bionic symbols', () {
    final libraries = libsFor('linux-');
    expect(libraries, isNotEmpty);
    for (final library in libraries) {
      final contents = String.fromCharCodes(library.readAsBytesSync());
      for (final symbol in bionicOnlySymbols) {
        expect(
          contents,
          isNot(contains(symbol)),
          reason:
              '${library.path} references $symbol; rebuild it with '
              'zig cc --target=<triple> (see '
              'third_party/serverpod_argon2/native_src/build_binaries.sh)',
        );
      }
    }
  });

  test('committed android argon2 prebuilts declare their libc', () {
    final libraries = libsFor('android-');
    expect(libraries, isNotEmpty);
    for (final library in libraries) {
      final contents = String.fromCharCodes(library.readAsBytesSync());
      expect(
        contents,
        contains('libc.so'),
        reason:
            '${library.path} has no libc.so NEEDED entry; a blob without '
            'a declared libc fails at dlopen. Rebuild with the NDK via '
            'third_party/serverpod_argon2/native_src/build_binaries.sh',
      );
    }
  });
}
