import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/config_backup.dart';
import 'package:hermes_android/core/services/config_backup_io.dart';

void main() {
  test('zeroAndDelete overwrites the bytes and removes the file', () {
    final dir = Directory.systemTemp.createTempSync('zero-delete-test');
    try {
      final file = File('${dir.path}/hermes-config-secret.json');
      file.writeAsStringSync('super secret contents ' * 100);
      zeroAndDelete(file);
      expect(file.existsSync(), isFalse);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('purgeStaleExports never follows a planted symlink', () {
    final dir = Directory.systemTemp.createTempSync('purge-symlink-test');
    try {
      final secretDir = Directory.systemTemp.createTempSync('outside-cache');
      addTearDown(() {
        if (secretDir.existsSync()) secretDir.deleteSync(recursive: true);
      });
      final victim = File('${secretDir.path}/secrets.json')
        ..writeAsStringSync('do not zero me');
      Link('${dir.path}/ares-config-stale.json').createSync(victim.path);
      // An unrelated link must survive: purge only removes entries that
      // match the export-name pattern, and deleting a symlink (never its
      // target) is always safe.
      Link('${dir.path}/unrelated-link.json').createSync(victim.path);
      final real = File('${dir.path}/ares-config-real.json')
        ..writeAsStringSync('mine');

      purgeStaleExports(dir);

      expect(victim.existsSync(), isTrue);
      expect(victim.readAsStringSync(), 'do not zero me');
      expect(
        Link('${dir.path}/ares-config-stale.json').existsSync(),
        isFalse,
        reason:
            'planted export-named link must not linger and capture '
            'a future export written through it',
      );
      expect(Link('${dir.path}/unrelated-link.json').existsSync(), isTrue);
      expect(real.existsSync(), isFalse);
    } finally {
      dir.deleteSync(recursive: true);
    }
  }, skip: Platform.isWindows);

  test('zeroAndDelete is best-effort and never throws', () {
    zeroAndDelete(File('/nonexistent/hermes-config-none.json'));
  });

  test('purgeStaleExports clears the cache dir and share_plus subdir', () {
    // share_plus copies the file into a share_plus/ subdir of the same
    // cache dir, so a top-level-only purge leaves the shared copy behind.
    // Both the current ares-config- prefix and the legacy hermes-config-
    // prefix must be purged so pre-rename exports do not linger forever.
    final dir = Directory.systemTemp.createTempSync('purge-test');
    try {
      final stale = File('${dir.path}/hermes-config-old.json')
        ..writeAsStringSync('x');
      final current = File('${dir.path}/ares-config-old.json')
        ..writeAsStringSync('x');
      final shareDir = Directory('${dir.path}/share_plus')..createSync();
      final shared = File('${shareDir.path}/hermes-config-old.json')
        ..writeAsStringSync('y');
      final foreign = File('${shareDir.path}/other-app.png')
        ..writeAsStringSync('z');
      final keep = File('${dir.path}/notes.txt')..writeAsStringSync('k');

      purgeStaleExports(dir);

      expect(stale.existsSync(), isFalse);
      expect(current.existsSync(), isFalse);
      expect(shared.existsSync(), isFalse);
      expect(foreign.existsSync(), isTrue);
      expect(keep.existsSync(), isTrue);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  // The zeroing is invisible once the file is gone, so make the delete fail
  // (read-only parent directory) and inspect the bytes that remain. Linux
  // only: POSIX unlink permission lives on the directory; on Windows the
  // read-only attribute blocks the open instead and the test would measure
  // the wrong mechanism.
  test('zeroAndDelete overwrites the bytes in place before unlinking', () {
    final dir = Directory.systemTemp.createTempSync('zero-content-test');
    try {
      final file = File('${dir.path}/hermes-config-secret.json');
      file.writeAsStringSync('super secret contents ' * 100);
      dirchmod(dir.path, '755'); // writable dir so setup works
      dirchmod(dir.path, '555'); // unlink inside now fails
      zeroAndDelete(file); // best-effort: the failed delete is swallowed
      expect(file.existsSync(), isTrue);
      final bytes = file.readAsBytesSync();
      expect(bytes.length, 'super secret contents '.length * 100);
      expect(bytes.every((b) => b == 0), isTrue);
    } finally {
      dirchmod(dir.path, '755');
      dir.deleteSync(recursive: true);
    }
  }, skip: !Platform.isLinux);

  test('decodePickedBackup refuses bytes too large to be a backup', () {
    // On Android the picker loads the whole file into `bytes` before we see
    // it, so the cap must also run on the decoded side; without this the
    // size limit never guards the primary platform path.
    final big = Uint8List.fromList(utf8.encode('x' * 1024));
    final picked = PlatformFile(name: 'huge', size: 1 << 40, bytes: big);
    expect(
      () => ConfigBackupIo.decodePickedBackup(picked),
      throwsA(isA<ConfigBackupException>()),
    );
    final small = PlatformFile(name: 'ok', size: 2, bytes: utf8.encode('{}'));
    expect(ConfigBackupIo.decodePickedBackup(small), '{}');
  });

  test('readPickedBackup refuses a file too large to be a backup', () {
    // Picking a disk image or video by mistake must not pull it whole into
    // memory; genuine exports are kilobytes to a few megabytes.
    final dir = Directory.systemTemp.createTempSync('oversize-backup-test');
    try {
      final huge = File('${dir.path}/hermes-config-huge.json');
      final raf = huge.openSync(mode: FileMode.write);
      raf.setPositionSync(ConfigBackupIo.maxBackupFileBytes);
      raf.writeByteSync(0);
      raf.closeSync();
      expect(
        () => ConfigBackupIo.readPickedBackup(huge.path),
        throwsA(isA<ConfigBackupException>()),
      );
      final small = File('${dir.path}/ares-config-ok.json')
        ..writeAsStringSync('{}');
      expect(ConfigBackupIo.readPickedBackup(small.path), '{}');
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}

/// chmod for the test above; keeps the mode in the shell's native octal form.
void dirchmod(String path, String mode) {
  final result = Process.runSync('chmod', [mode, path]);
  if (result.exitCode != 0) {
    throw StateError('chmod failed: ${result.stderr}');
  }
}
