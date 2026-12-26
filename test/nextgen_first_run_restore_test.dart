// First-run restore entry point regression.
//
// A fresh install shows the connect screen, where Settings is unreachable —
// so restoring a configuration backup must be possible from this screen.
// The entry point existed (9348a99d) and was lost in the Classic-UI removal
// refactor; this test pins it back in place.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/config_backup.dart';
import 'package:hermes_android/core/services/config_backup_service.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/nextgen_home.dart';
import 'package:hermes_android/nextgen/nextgen_l10n.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/config_restore.dart';
import 'package:hermes_android/nextgen/ui/connect_screen.dart';
import 'package:hermes_android/nextgen/ui/first_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Credentials implements CredentialStore {
  final values = <String, String>{};

  @override
  String? readCached(String key) => values[key];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

Future<NgConnectScreen> _mountFirstRun() async {
  SharedPreferences.setMockInitialValues({});
  final manager = ConnectionManager(
    await SharedPreferences.getInstance(),
    credentialStore: _Credentials(),
  );
  return NgConnectScreen(connManager: manager, onConnected: (_) {});
}

const ConfigImportResult _oneHostResult = ConfigImportResult(
  connectionsAdded: 1,
  connectionsUpdated: 0,
  connectionsRemoved: 0,
  preferencesApplied: 0,
  preferencesSkipped: 0,
);

ConfigImportPlan _buildPlan({
  ConfigImportMode mode = ConfigImportMode.merge,
}) {
  final backup = ConfigBackup(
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
      removedConnectionLabels: const [],
      preferencesCount: 1,
      certificatesCount: 0,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    resetRestoreFlowForTest();
    NextGenLook.instance.themeMode = ThemeMode.system;
    NextGenLook.instance.accent = NgAccent.blue;
    NextGenLook.instance.pureBlack = false;
    NextGenLook.instance.glow = true;
  });

  testWidgets('first-run connect screen offers Restore configuration', (
    tester,
  ) async {
    final screen = await _mountFirstRun();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: screen,
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('connect-restore-config-button')),
      findsOneWidget,
    );
  });

  testWidgets('guided first-run welcome offers Restore configuration', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var restored = false;
    String? pickedContents;
    String? usedPassphrase;
    ConfigImportMode? usedMode;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          onRestored: () => restored = true,
          pickBackupFile: () async => 'encrypted-blob',
          planImport: (contents, passphrase, mode) async {
            pickedContents = contents;
            usedPassphrase = passphrase;
            usedMode = mode;
            return _buildPlan(mode: mode);
          },
          applyImport: (_) async => const ConfigImportResult(
            connectionsAdded: 1,
            connectionsUpdated: 0,
            connectionsRemoved: 0,
            preferencesApplied: 2,
            preferencesSkipped: 0,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();

    // ImportOptionsSheet asks for the passphrase, then the preview sheet
    // shows what the file would do, then Apply runs the import.
    await tester.enterText(
      find.byKey(const Key('import_passphrase_field')),
      'my-secret-pass',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_confirm_button')));
    await tester.pumpAndSettle();

    expect(pickedContents, 'encrypted-blob');
    expect(usedPassphrase, 'my-secret-pass');
    expect(usedMode, ConfigImportMode.merge);
    expect(find.byKey(const Key('import_preview_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('import_apply_button')));
    await tester.pumpAndSettle();

    expect(restored, isTrue);
    // The import summary is the flow's only success feedback.
    expect(find.textContaining('settings restored'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirmed import survives the host screen swapping out', (
    tester,
  ) async {
    // The sheet lives on the root Navigator, so an auto-connect underneath
    // can swap the host screen while the passphrase sheet is still open.
    // The confirmed import is a data-layer duty and must still run.
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var restored = false;
    var imported = false;
    Widget app({required bool host}) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: nextGenTheme(Brightness.light, NextGenLook.instance),
      home: host
          ? NgConnectScreen(
              connManager: manager,
              onConnected: (_) {},
              onRestored: () => restored = true,
              pickBackupFile: () async => 'blob',
              planImport: (_, _, _) async => _buildPlan(),
              applyImport: (_) async {
                imported = true;
                return _oneHostResult;
              },
            )
          : const SizedBox(),
    );
    await tester.pumpWidget(app(host: true));
    await tester.pump();
    await tester.tap(find.byKey(const Key('connect-restore-config-button')));
    await tester.pumpAndSettle();

    // Host screen goes away underneath the still-open sheet.
    await tester.pumpWidget(app(host: false));
    await tester.pump();

    await tester.enterText(
      find.byKey(const Key('import_passphrase_field')),
      'passphrase123',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_confirm_button')));
    await tester.pumpAndSettle();

    // The preview sheet rides the root navigator too: it still opens after
    // the host screen died, and Apply runs the confirmed import.
    expect(find.byKey(const Key('import_preview_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('import_apply_button')));
    await tester.pumpAndSettle();

    expect(imported, isTrue);
    expect(restored, isTrue);
    expect(tester.takeException(), isNull);
  });

  // Review round 1 pins.

  testWidgets('restore reload fires even if the screen unmounts mid-import', (
    tester,
  ) async {
    // The parent reload is a data-layer duty: if the user completes a
    // connection while the (slow) import is still running and the connect
    // screen unmounts underneath it, onRestored must still fire.
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var restored = false;
    final importGate = Completer<ConfigImportResult>();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgConnectScreen(
          connManager: manager,
          onConnected: (_) {},
          onRestored: () => restored = true,
          pickBackupFile: () async => 'blob',
          planImport: (_, _, _) async => _buildPlan(),
          applyImport: (_) => importGate.future,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('connect-restore-config-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('import_passphrase_field')),
      'passphrase123',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_confirm_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_apply_button')));
    await tester.pump(); // sheet closes; import still in flight

    // Host screen goes away while the import runs.
    await tester.pumpWidget(const SizedBox());
    importGate.complete(
      const ConfigImportResult(
        connectionsAdded: 1,
        connectionsUpdated: 0,
        connectionsRemoved: 0,
        preferencesApplied: 0,
        preferencesSkipped: 0,
      ),
    );
    await tester.pump();

    expect(restored, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('double tap does not start two restore flows', (tester) async {
    // The Settings card hides its buttons behind _busy during an import;
    // the first-run entries must not spawn concurrent imports either.
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var picks = 0;
    final pickGate = Completer<String?>();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () {
            picks++;
            return pickGate.future;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pump();
    pickGate.complete(null);
    await tester.pumpAndSettle();

    expect(picks, 1);
  });

  testWidgets('restore entry is absent once past first run', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgConnectScreen(
          connManager: manager,
          firstRun: false,
          onConnected: (_) {},
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const Key('connect-restore-config-button')),
      findsNothing,
    );
  });

  testWidgets('import failure shows only the sanitized message', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var restored = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          onRestored: () => restored = true,
          pickBackupFile: () async => 'blob',
          planImport: (_, _, _) async {
            throw const ConfigBackupException('sanitized boom');
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('import_passphrase_field')),
      'passphrase123',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_confirm_button')));
    await tester.pumpAndSettle();

    expect(find.text('sanitized boom'), findsOneWidget);
    expect(restored, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unexpected import error shows the generic message only', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () async => 'blob',
          planImport: (_, _, _) async {
            throw StateError('raw /home/user/.hermes/secrets leaked');
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('import_passphrase_field')),
      'passphrase123',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_confirm_button')));
    await tester.pumpAndSettle();

    expect(find.text('The backup could not be restored.'), findsOneWidget);
    expect(find.textContaining('secrets leaked'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dismissing the passphrase sheet cancels without importing', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var imported = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () async => 'blob',
          applyImport: (_) async {
            imported = true;
            return _oneHostResult;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();
    // Tap the modal barrier to dismiss the sheet.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Prove the dismiss actually happened, else this test is vacuous.
    expect(find.byKey(const Key('import_passphrase_field')), findsNothing);
    expect(imported, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dismissing the preview sheet does not apply the import', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var applied = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () async => 'blob',
          planImport: (_, _, _) async => _buildPlan(),
          applyImport: (_) async {
            applied = true;
            return _oneHostResult;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('import_passphrase_field')),
      'passphrase123',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import_confirm_button')));
    await tester.pumpAndSettle();

    // The preview opened; dismissing it must leave everything untouched.
    expect(find.byKey(const Key('import_preview_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('import_preview_cancel_button')));
    await tester.pumpAndSettle();

    expect(applied, isFalse);
    expect(find.byKey(const Key('import_preview_sheet')), findsNothing);
  });

  testWidgets('no crash when the host unmounts while the file pick runs', (
    tester,
  ) async {
    // The pick guard exists for a reason: completing the pick after the
    // host screen died must bail out, not open a sheet on a dead context.
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    var imported = false;
    final pickGate = Completer<String?>();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgConnectScreen(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () => pickGate.future,
          applyImport: (_) async => _oneHostResult,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('connect-restore-config-button')));
    await tester.pump();

    await tester.pumpWidget(const SizedBox()); // host dies mid-pick
    pickGate.complete('blob');
    await tester.pumpAndSettle();

    expect(imported, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('file pick failure shows the sanitized message', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () async {
            throw const ConfigBackupException('pick boom');
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();

    expect(find.text('pick boom'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unexpected pick failure shows the generic message only', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final manager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        home: NgFirstRunFlow(
          connManager: manager,
          onConnected: (_) {},
          pickBackupFile: () async {
            throw StateError('raw /home/user/.hermes/secrets leaked');
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('ng-first-run-restore')));
    await tester.pumpAndSettle();

    expect(find.text('The backup could not be restored.'), findsOneWidget);
    expect(find.textContaining('secrets leaked'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('NextGenHome wires the restore reload on both first-run mounts', (
    tester,
  ) async {
    // Property-level pin for the two onRestored lines in nextgen_home:
    // deleting either leaves the restored state invisible until restart.
    SharedPreferences.setMockInitialValues({});
    final guidedManager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        builder: (context, child) => NgLocalizationScope(child: child!),
        home: NextGenHome(connManager: guidedManager),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      tester.widget<NgFirstRunFlow>(find.byType(NgFirstRunFlow)).onRestored,
      isNotNull,
    );

    // Fallback mount: first run done but no saved connections left.
    SharedPreferences.setMockInitialValues({ngFirstRunDoneKey: true});
    final fallbackManager = ConnectionManager(
      await SharedPreferences.getInstance(),
      credentialStore: _Credentials(),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: nextGenTheme(Brightness.light, NextGenLook.instance),
        builder: (context, child) => NgLocalizationScope(child: child!),
        home: NextGenHome(connManager: fallbackManager),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      tester.widget<NgConnectScreen>(find.byType(NgConnectScreen)).onRestored,
      isNotNull,
    );
  });
}
