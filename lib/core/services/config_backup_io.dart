import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n/service_strings.dart';
import 'config_backup.dart';
import 'config_backup_service.dart';
import 'connection_manager.dart';

/// Overwrites a file's bytes with zeros, then deletes it. Best-effort.
///
/// This is defence-in-depth against casual recovery of exported secrets from
/// the cache directory, not a secure erase (flash wear-levelling can keep old
/// copies). It is still worth doing: an unlinked file's contents otherwise
/// linger until the block is reused.
///
/// The file is opened in append mode and rewound, never in write mode:
/// `FileMode.write` truncates first, which frees the original data blocks and
/// writes the zeros into freshly allocated ones — on a log-structured file
/// system (f2fs, the Android default) the original blocks would then be
/// untouched, defeating the whole point. Despite its name, `FileMode.append`
/// sets no `O_APPEND` in dart:io (checked against the 3.14.3 runtime), so the
/// `setPositionSync(0)` rewrite lands at offset 0 on every platform; append
/// is chosen only because it opens without truncating.
@visibleForTesting
void zeroAndDelete(File file) {
  try {
    final length = file.lengthSync();
    final raf = file.openSync(mode: FileMode.append);
    try {
      raf.setPositionSync(0);
      final zeros = Uint8List(64 * 1024);
      var written = 0;
      while (written < length) {
        final chunk = (length - written) < zeros.length
            ? (length - written)
            : zeros.length;
        raf.writeFromSync(zeros, 0, chunk);
        written += chunk;
      }
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    file.deleteSync();
  } catch (_) {
    // Cleanup is best-effort; the caller's flow must not fail on it.
  }
}

/// Deletes this app's stale export files from the cache: the top-level temp
/// dir and the `share_plus/` subdir that share_plus copies files into before
/// handing them to the share sheet. Matching is on the file name (not a path
/// substring with a hardcoded separator) so it holds on Windows too.
@visibleForTesting
void purgeStaleExports(Directory directory) {
  for (final path in <String>[directory.path, '${directory.path}/share_plus']) {
    try {
      // Links are listed as themselves, never followed: the cache directory
      // name may be predictable, and a planted `ares-config-*.json` symlink
      // would otherwise make the next export zero and unlink its target
      // anywhere the app can write. An export-named link is removed outright
      // (deleting a symlink never touches its target), so it cannot sit in
      // the cache and capture a future export written through its
      // second-precision name.
      for (final stale in Directory(path).listSync(followLinks: false)) {
        final name = stale.uri.pathSegments.last;
        // The export was renamed from hermes-config-* to ares-config-*;
        // legacy files must keep being purged or pre-rename exports would
        // linger in the cache forever.
        if ((name.startsWith('ares-config-') ||
                name.startsWith('hermes-config-')) &&
            name.endsWith('.json')) {
          if (stale is Link) {
            stale.deleteSync();
            continue;
          }
          if (stale is! File) continue;
          zeroAndDelete(stale);
        }
      }
    } catch (_) {
      // Cleanup is best-effort; the export itself must not fail on it.
    }
  }
}

/// Platform-facing half of the backup feature: picking files, writing the
/// export, and handing it to the share sheet.
///
/// Kept apart from [ConfigBackupService] so the pure logic stays testable, and
/// shared by both entry points — the first-run screens (needed on a fresh
/// install, where Settings is unreachable) and the Settings screen.
class ConfigBackupIo {
  final ConnectionManager connectionManager;

  ConfigBackupIo({required this.connectionManager});

  ConfigBackupService get _service => ConfigBackupService(
    connectionManager: connectionManager,
    preferences: connectionManager.prefs,
  );

  Future<String> exportEncrypted(String passphrase) async {
    String appVersion;
    try {
      final info = await PackageInfo.fromPlatform();
      appVersion = '${info.version}+${info.buildNumber}';
    } catch (_) {
      appVersion = 'unknown';
    }
    final backup = await _service.export(appVersion: appVersion);
    return ConfigBackupCodec.encrypt(backup, passphrase: passphrase);
  }

  /// Writes the encrypted backup to a temp file and offers it to the share
  /// sheet. Returns the file name, or null when the user dismisses the sheet.
  Future<String?> deliverExport(String contents) async {
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final directory = await getTemporaryDirectory();
    // Purge previous export files before writing a new one: the share
    // sheet gives no completion signal we can trust for deletion, so the
    // next export is the second cleanup point. Without this, every export
    // left an encrypted copy of all secrets in the cache forever — in the
    // cache dir proper and in share_plus's copy under share_plus/.
    purgeStaleExports(directory);
    final file = File('${directory.path}/ares-config-$stamp.json');
    await file.writeAsString(contents, flush: true);

    try {
      final result = await SharePlus.instance.share(
        ShareParams(
          subject: serviceStrings.rel_svc_backup_share_subject,
          files: <XFile>[XFile(file.path, mimeType: 'application/json')],
        ),
      );
      if (result.status == ShareResultStatus.dismissed) return null;
      return file.uri.pathSegments.last;
    } finally {
      // share() resolves only once the sheet is done with the file (Android
      // copies it into the share provider up front), so the plaintext-on-disk
      // window closes here whether the user shared or dismissed.
      zeroAndDelete(file);
    }
  }

  Future<String?> pickBackupFile() async {
    final result = await FilePicker.pickFiles(
      type: FileType.any,
      allowMultiple: false,
      withData: true,
    );
    final picked = result?.files.firstOrNull;
    if (picked == null) return null;

    final bytes = picked.bytes;
    if (bytes != null) return decodePickedBackup(picked);
    final path = picked.path;
    if (path == null) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_selected_file_unreadable,
      );
    }
    return readPickedBackup(path);
  }

  /// Largest file accepted as a picked backup.
  static const int maxBackupFileBytes = 32 * 1024 * 1024;

  @visibleForTesting
  static String decodePickedBackup(PlatformFile picked) {
    // On Android the picker returns the whole file in `bytes`, so the cap
    // must run here too; checking `size` first rejects the oversize case
    // without trusting how much the plugin already buffered.
    if (picked.size > maxBackupFileBytes ||
        (picked.bytes?.lengthInBytes ?? 0) > maxBackupFileBytes) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_selected_file_too_large,
      );
    }
    return utf8.decode(picked.bytes!, allowMalformed: true);
  }

  @visibleForTesting
  static String readPickedBackup(String path) {
    final file = File(path);
    if (file.lengthSync() > maxBackupFileBytes) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_selected_file_too_large,
      );
    }
    return file.readAsStringSync();
  }

  /// Decrypts a backup and computes what importing it would do, without
  /// applying anything. The caller must show the plan to the user first.
  Future<ConfigImportPlan> planEncrypted(
    String contents,
    String passphrase,
    ConfigImportMode mode,
  ) async {
    final backup = await ConfigBackupCodec.decrypt(
      contents,
      passphrase: passphrase,
    );
    return ConfigImportPlan(
      backup: backup,
      mode: mode,
      preview: _service.planImport(backup, mode: mode),
    );
  }

  /// Applies a plan the user already confirmed in the preview.
  ///
  /// The preview can go stale while its confirmation sheet is open: a
  /// connection created in the meantime would be silently deleted by replace
  /// mode, or an "added" entry would overwrite a live connection. Re-plan
  /// against the current state and refuse unless the user reviewed exactly
  /// what this apply would do.
  Future<ConfigImportResult> applyPlan(ConfigImportPlan plan) async {
    final current = _service.planImport(plan.backup, mode: plan.mode);
    if (!_sameReview(plan.preview, current)) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_changed_during_review,
      );
    }
    return _service.import(plan.backup, mode: plan.mode);
  }

  static bool _sameReview(
    ConfigImportPreview reviewed,
    ConfigImportPreview now,
  ) {
    if (reviewed.entries.length != now.entries.length) {
      return false;
    }
    for (var i = 0; i < reviewed.entries.length; i++) {
      // Entries follow backup order, so index alignment is stable; only
      // per-device state (`isNew`) can drift between review and apply.
      if (reviewed.entries[i].isNew != now.entries[i].isNew) {
        return false;
      }
    }
    final wasRemoved = [...reviewed.removedConnectionLabels]..sort();
    final wouldRemove = [...now.removedConnectionLabels]..sort();
    if (wasRemoved.length != wouldRemove.length) {
      return false;
    }
    for (var i = 0; i < wasRemoved.length; i++) {
      if (wasRemoved[i] != wouldRemove[i]) {
        return false;
      }
    }
    return true;
  }
}
