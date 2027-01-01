import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/config_backup.dart';
import 'package:hermes_android/core/services/config_backup_service.dart';
import 'package:hermes_android/core/widgets/config_backup_card.dart';
import 'package:hermes_android/l10n/app_localizations.dart';

Widget wrap(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

const ConfigImportResult _noopResult = ConfigImportResult(
  connectionsAdded: 0,
  connectionsUpdated: 0,
  connectionsRemoved: 0,
  preferencesApplied: 0,
  preferencesSkipped: 0,
);

ConfigBackup buildBackup() => ConfigBackup(
  createdAt: DateTime.utc(2026, 12, 1),
  appVersion: '9.9.9',
  connections: [
    SavedConnection(
      id: 'a',
      label: 'Miniserver',
      host: 'mini.example',
      port: 8642,
      apiKey: 'k',
    ),
  ],
  preferences: const {'theme_mode': 'dark'},
);

ConfigImportPlan buildPlan({ConfigImportMode mode = ConfigImportMode.merge}) {
  final backup = buildBackup();
  return ConfigImportPlan(
    backup: backup,
    mode: mode,
    preview: ConfigImportPreview(
      createdAt: backup.createdAt,
      appVersion: backup.appVersion,
      entries: const [
        ConfigImportPreviewEntry(
          label: 'Miniserver',
          host: 'mini.example',
          port: 8642,
          isNew: true,
          hasSecrets: true,
          hasClientCertificate: false,
        ),
      ],
      removedConnectionLabels: const ['Old host'],
      preferencesCount: 1,
      certificatesCount: 0,
    ),
  );
}

ConfigBackupCard buildCard({
  Future<String> Function(String)? onExport,
  Future<String?> Function(String)? onDeliverExport,
  Future<String?> Function()? onPickBackupFile,
  Future<ConfigImportPlan> Function(String, String, ConfigImportMode)?
  onPlanImport,
  Future<ConfigImportResult> Function(ConfigImportPlan)? onApplyImport,
}) {
  return ConfigBackupCard(
    onExport: onExport ?? (_) async => 'encrypted',
    onDeliverExport: onDeliverExport ?? (_) async => 'shared',
    onPickBackupFile: onPickBackupFile ?? () async => 'encrypted',
    onPlanImport: onPlanImport ?? (_, _, mode) async => buildPlan(mode: mode),
    onApplyImport: onApplyImport ?? (_) async => _noopResult,
  );
}

Future<void> completeExportSheet(
  WidgetTester tester, {
  required String passphrase,
  String? confirm,
}) async {
  await tester.tap(find.byKey(const Key('config_export_button')));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const Key('export_passphrase_field')),
    passphrase,
  );
  await tester.enterText(
    find.byKey(const Key('export_passphrase_confirm_field')),
    confirm ?? passphrase,
  );
  await tester.tap(find.byKey(const Key('export_confirm_button')));
  await tester.pumpAndSettle();
}

Future<void> completeImportPassphraseSheet(
  WidgetTester tester, {
  required String passphrase,
  bool replace = false,
}) async {
  await tester.tap(find.byKey(const Key('config_import_button')));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(const Key('import_passphrase_field')),
    passphrase,
  );
  if (replace) {
    await tester.tap(find.byKey(const Key('import_mode_replace')));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byKey(const Key('import_confirm_button')));
  await tester.pumpAndSettle();
}

void main() {
  group('export flow', () {
    testWidgets('passes the confirmed passphrase to the exporter', (
      tester,
    ) async {
      String? seen;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onExport: (passphrase) async {
              seen = passphrase;
              return 'encrypted-blob';
            },
          ),
        ),
      );

      await completeExportSheet(tester, passphrase: 'correct horse battery staple');

      expect(seen, 'correct horse battery staple');
    });

    testWidgets('shows the passphrase requirements before any submit', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(buildCard()));
      await tester.tap(find.byKey(const Key('config_export_button')));
      await tester.pumpAndSettle();
      expect(
        find.text('Use at least 4 random unassociated words separated by spaces, or 16 or more randomized characters.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Examples: “violet glacier monkey thunder” or “Qz7!mR2#xK9@pL4&”.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('refuses to export when the confirmation does not match', (
      tester,
    ) async {
      var exported = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onExport: (_) async {
              exported = true;
              return 'blob';
            },
          ),
        ),
      );

      await completeExportSheet(
        tester,
        passphrase: 'correct horse battery staple',
        confirm: 'wrong horse battery staple',
      );

      expect(exported, isFalse);
      expect(find.text('The two passphrases do not match.'), findsOneWidget);
    });

    testWidgets('refuses a passphrase that is too weak to protect keys', (
      tester,
    ) async {
      var exported = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onExport: (_) async {
              exported = true;
              return 'blob';
            },
          ),
        ),
      );

      await completeExportSheet(tester, passphrase: 'short');

      expect(exported, isFalse);
      expect(
        find.text('Use at least 4 random unassociated words separated by spaces, or 16 or more randomized characters.'),
        findsOneWidget,
      );
    });

    testWidgets('refuses a well-known passphrase', (tester) async {
      var exported = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onExport: (_) async {
              exported = true;
              return 'blob';
            },
          ),
        ),
      );

      await completeExportSheet(tester, passphrase: 'password123');

      expect(exported, isFalse);
      expect(
        find.text(
          'That passphrase is too easy to guess. Pick a longer, less common one.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('hands the encrypted blob to the delivery callback', (
      tester,
    ) async {
      String? delivered;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onExport: (_) async => 'encrypted-blob',
            onDeliverExport: (contents) async {
              delivered = contents;
              return 'Saved to Downloads';
            },
          ),
        ),
      );

      await completeExportSheet(tester, passphrase: 'correct horse battery staple');

      expect(delivered, 'encrypted-blob');
      expect(find.text('Backup exported — Saved to Downloads'), findsOneWidget);
    });

    testWidgets('surfaces an export failure instead of failing silently', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          buildCard(
            onExport: (_) async =>
                throw const ConfigBackupException('Keystore unavailable.'),
          ),
        ),
      );

      await completeExportSheet(tester, passphrase: 'correct horse battery staple');

      expect(find.byKey(const Key('config_backup_error')), findsOneWidget);
      expect(find.text('Keystore unavailable.'), findsOneWidget);
    });
  });

  group('import flow', () {
    testWidgets('does nothing when the user cancels the file picker', (
      tester,
    ) async {
      var planned = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onPickBackupFile: () async => null,
            onPlanImport: (_, _, _) async {
              planned = true;
              return buildPlan();
            },
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('config_import_button')));
      await tester.pumpAndSettle();

      expect(planned, isFalse);
      expect(find.byKey(const Key('import_passphrase_field')), findsNothing);
    });

    testWidgets('shows a preview and only applies after confirmation', (
      tester,
    ) async {
      String? seenContents;
      String? seenPassphrase;
      ConfigImportMode? seenMode;
      var applied = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onPickBackupFile: () async => 'file-contents',
            onPlanImport: (contents, passphrase, mode) async {
              seenContents = contents;
              seenPassphrase = passphrase;
              seenMode = mode;
              return buildPlan();
            },
            onApplyImport: (_) async {
              applied = true;
              return const ConfigImportResult(
                connectionsAdded: 2,
                connectionsUpdated: 0,
                connectionsRemoved: 0,
                preferencesApplied: 5,
                preferencesSkipped: 0,
              );
            },
          ),
        ),
      );

      await completeImportPassphraseSheet(tester, passphrase: 'correct horse');

      // The preview must be visible before anything is applied.
      expect(applied, isFalse);
      expect(find.byKey(const Key('import_preview_sheet')), findsOneWidget);
      expect(find.text('Miniserver'), findsOneWidget);
      expect(find.text('mini.example:8642'), findsOneWidget);
      expect(find.text('New'), findsOneWidget);

      await tester.tap(find.byKey(const Key('import_apply_button')));
      await tester.pumpAndSettle();

      expect(seenContents, 'file-contents');
      expect(seenPassphrase, 'correct horse');
      expect(seenMode, ConfigImportMode.merge);
      expect(applied, isTrue);
      expect(
        find.text('Connections: 2 added · 5 settings restored'),
        findsOneWidget,
      );
    });

    testWidgets('cancelling the preview applies nothing', (tester) async {
      var applied = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onApplyImport: (_) async {
              applied = true;
              return _noopResult;
            },
          ),
        ),
      );

      await completeImportPassphraseSheet(tester, passphrase: 'correct horse');
      expect(find.byKey(const Key('import_preview_sheet')), findsOneWidget);

      await tester.tap(find.byKey(const Key('import_preview_cancel_button')));
      await tester.pumpAndSettle();

      expect(applied, isFalse);
      expect(find.byKey(const Key('import_preview_sheet')), findsNothing);
    });

    testWidgets('replace mode is carried into the plan and preview', (
      tester,
    ) async {
      ConfigImportMode? seenMode;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onPlanImport: (_, _, mode) async {
              seenMode = mode;
              return buildPlan(mode: mode);
            },
          ),
        ),
      );

      await completeImportPassphraseSheet(
        tester,
        passphrase: 'correct horse',
        replace: true,
      );

      expect(seenMode, ConfigImportMode.replace);
      expect(find.text('Will remove: Old host'), findsOneWidget);
    });

    testWidgets('shows the wrong-passphrase failure before any preview', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          buildCard(
            onPlanImport: (_, _, _) async => throw const ConfigBackupException(
              'Wrong passphrase, or this backup file has been altered.',
            ),
          ),
        ),
      );

      await completeImportPassphraseSheet(tester, passphrase: 'nope');

      expect(find.byKey(const Key('import_preview_sheet')), findsNothing);
      expect(find.byKey(const Key('config_backup_error')), findsOneWidget);
      expect(
        find.text('Wrong passphrase, or this backup file has been altered.'),
        findsOneWidget,
      );
    });

    testWidgets('refuses to import without a passphrase', (tester) async {
      var planned = false;
      await tester.pumpWidget(
        wrap(
          buildCard(
            onPlanImport: (_, _, _) async {
              planned = true;
              return buildPlan();
            },
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('config_import_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import_confirm_button')));
      await tester.pumpAndSettle();

      expect(planned, isFalse);
      expect(
        find.text('Enter the passphrase for this backup.'),
        findsOneWidget,
      );
    });
  });
}
