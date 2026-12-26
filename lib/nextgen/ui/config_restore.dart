// Shared restore flow for the pre-connection screens.
//
// On a fresh install Settings is unreachable, so every screen shown before
// the first connection (the guided first run and the plain connect form)
// needs to restore an encrypted configuration backup itself. This is that
// flow: pick the file, ask for the passphrase and mode, import, report.
import 'package:flutter/material.dart';

import '../../core/l10n/l10n.dart';
import '../../core/services/config_backup.dart';
import '../../core/services/config_backup_io.dart';
import '../../core/services/config_backup_service.dart';
import '../../core/services/connection_manager.dart';
import '../../core/widgets/config_backup_card.dart';
import 'widgets.dart';

/// Guards against concurrent restore flows. The Settings card hides its
/// buttons behind a busy flag during an import; the first-run entries are
/// plain buttons, so the flow itself must refuse re-entry — two racing
/// imports (possibly different modes) would apply in arbitrary order.
var _restoreInFlight = false;

/// Clears the in-flight guard so a test that failed mid-flow cannot poison
/// every later restore-tap test in the same file.
@visibleForTesting
void resetRestoreFlowForTest() => _restoreInFlight = false;

/// Runs the full backup restore flow anchored at [context].
///
/// [pickBackupFile], [planImport] and [applyImport] are test seams;
/// production uses [ConfigBackupIo]. [onRestored] fires after a successful
/// import so the caller can reload with the restored connections.
Future<void> ngRestoreConfigurationBackup(
  BuildContext context, {
  required ConnectionManager connManager,
  Future<String?> Function()? pickBackupFile,
  Future<ConfigImportPlan> Function(
    String contents,
    String passphrase,
    ConfigImportMode mode,
  )?
  planImport,
  Future<ConfigImportResult> Function(ConfigImportPlan plan)? applyImport,
  VoidCallback? onRestored,
}) async {
  if (_restoreInFlight) return;
  _restoreInFlight = true;
  try {
    await _runRestore(
      context,
      connManager: connManager,
      pickBackupFile: pickBackupFile,
      planImport: planImport,
      applyImport: applyImport,
      onRestored: onRestored,
    );
  } finally {
    _restoreInFlight = false;
  }
}

Future<void> _runRestore(
  BuildContext context, {
  required ConnectionManager connManager,
  Future<String?> Function()? pickBackupFile,
  Future<ConfigImportPlan> Function(
    String contents,
    String passphrase,
    ConfigImportMode mode,
  )?
  planImport,
  Future<ConfigImportResult> Function(ConfigImportPlan plan)? applyImport,
  VoidCallback? onRestored,
}) async {
  final backupIo = ConfigBackupIo(connectionManager: connManager);
  // The sheets live on the root Navigator, so the host screen can swap out
  // underneath the flow (e.g. an auto-connect completing). Resolving the
  // root navigator up front lets the preview sheet still open after the
  // host context is gone.
  final rootNavigator = Navigator.of(context, rootNavigator: true);
  String? contents;
  try {
    contents = await (pickBackupFile?.call() ?? backupIo.pickBackupFile());
  } catch (error) {
    if (!context.mounted) return;
    ngToast(
      context,
      error is ConfigBackupException
          ? error.message
          : context.l10n.the_backup_could_not_be_restored,
    );
    return;
  }
  if (contents == null || !context.mounted) return;

  final choice = await showModalBottomSheet<ImportChoice>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const ImportOptionsSheet(),
  );
  if (choice == null) return;
  // No context.mounted gate here: planning is a data-layer duty and the
  // preview rides the pre-resolved root navigator; only the toast needs a
  // live context.

  final ConfigImportPlan plan;
  try {
    plan = await (planImport ?? backupIo.planEncrypted)(
      contents,
      choice.passphrase,
      choice.mode,
    );
  } catch (error) {
    if (!context.mounted) return;
    ngToast(
      context,
      error is ConfigBackupException
          ? error.message
          : context.l10n.the_backup_could_not_be_restored,
    );
    return;
  }

  // The file is untrusted input: show exactly what applying it does —
  // hosts added or repointed, connections replace mode deletes — and
  // require an explicit confirmation before anything is written. Same
  // preview the Settings card shows.
  final confirmed = await rootNavigator.push<bool>(
    ModalBottomSheetRoute<bool>(
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ImportPreviewSheet(plan: plan),
    ),
  );
  if (confirmed != true) return;

  try {
    final result = await (applyImport ?? backupIo.applyPlan)(plan);
    // The parent reload is a data-layer duty and needs no BuildContext:
    // fire it even if the host screen unmounted while the import ran (e.g.
    // the user completed a connection underneath the running import).
    onRestored?.call();
    if (!context.mounted) return;
    ngToast(context, result.summary);
  } catch (error) {
    if (!context.mounted) return;
    ngToast(
      context,
      error is ConfigBackupException
          ? error.message
          : context.l10n.the_backup_could_not_be_restored,
    );
  }
}
