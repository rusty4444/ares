import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/config_backup.dart';
import '../services/config_backup_service.dart';

import 'package:hermes_android/core/l10n/l10n.dart';

/// Result of the export sheet: the passphrase the user chose.
class ExportPassphraseChoice {
  final String passphrase;

  const ExportPassphraseChoice(this.passphrase);
}

/// Result of the import sheet: the passphrase plus how to apply the backup.
class ImportChoice {
  final String passphrase;
  final ConfigImportMode mode;

  const ImportChoice({required this.passphrase, required this.mode});
}

/// Maps a [PassphraseWeakness] to the user-facing message.
String? passphraseWeaknessMessage(BuildContext context, String passphrase) {
  switch (PassphrasePolicy.weaknessOf(passphrase)) {
    case null:
      return null;
    case PassphraseWeakness.weakStructure:
      return context.l10n.passphrase_needs_four_words_or_16;
    case PassphraseWeakness.common:
      return context.l10n.passphrase_too_common;
    case PassphraseWeakness.repeated:
      return context.l10n.passphrase_repeated_characters;
    case PassphraseWeakness.tooLong:
      return context.l10n.passphrase_too_long;
  }
}

/// Asks for a passphrase to protect an export, requiring confirmation so a
/// typo cannot lock the user out of their own backup.
class ExportPassphraseSheet extends StatefulWidget {
  const ExportPassphraseSheet({super.key});

  @override
  State<ExportPassphraseSheet> createState() => _ExportPassphraseSheetState();
}

class _ExportPassphraseSheetState extends State<ExportPassphraseSheet> {
  final TextEditingController _passphrase = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  String? _error;
  bool _obscure = true;

  @override
  void dispose() {
    _passphrase.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _passphrase.text;
    if (value.trim().isEmpty) {
      setState(() => _error = context.l10n.enter_a_passphrase);
      return;
    }
    final weakness = passphraseWeaknessMessage(context, value);
    if (weakness != null) {
      setState(() => _error = weakness);
      return;
    }
    if (value != _confirm.text) {
      setState(() => _error = context.l10n.the_two_passphrases_do_not_match);
      return;
    }
    // Drop the plaintext from the controllers before handing the value back;
    // the sheet's state dies here but the buffers would otherwise linger.
    _passphrase.clear();
    _confirm.clear();
    Navigator.of(context).pop(ExportPassphraseChoice(value));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.protect_this_backup,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              context
                  .l10n
                  .the_file_contains_your_api_keys_and_dashboard_password_so,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('export_passphrase_field'),
              controller: _passphrase,
              obscureText: _obscure,
              autofocus: true,
              decoration: InputDecoration(
                labelText: context.l10n.passphrase,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                  tooltip: _obscure
                      ? context.l10n.show_passphrase
                      : context.l10n.hide_passphrase,
                ),
              ),
            ),
            const SizedBox(height: 6),
            if (_error == null) ...[
              // State the requirements up front instead of only after a
              // failed submit; hidden while an error shows so the same
              // sentence is not printed twice.
              Text(
                context.l10n.passphrase_needs_four_words_or_16,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 2),
            ],
            Text(
              context.l10n.passphrase_format_examples,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('export_passphrase_confirm_field'),
              controller: _confirm,
              obscureText: _obscure,
              decoration: InputDecoration(
                labelText: context.l10n.confirm_passphrase,
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.l10n.cancel),
                ),
                const Spacer(),
                FilledButton.icon(
                  key: const Key('export_confirm_button'),
                  onPressed: _submit,
                  icon: const Icon(Icons.lock),
                  label: Text(context.l10n.export_label),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks for the passphrase of a backup file and how it should be applied.
class ImportOptionsSheet extends StatefulWidget {
  const ImportOptionsSheet({super.key});

  @override
  State<ImportOptionsSheet> createState() => _ImportOptionsSheetState();
}

class _ImportOptionsSheetState extends State<ImportOptionsSheet> {
  final TextEditingController _passphrase = TextEditingController();
  ConfigImportMode _mode = ConfigImportMode.merge;
  String? _error;
  bool _obscure = true;

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  void _submit() {
    if (_passphrase.text.trim().isEmpty) {
      setState(
        () => _error = context.l10n.enter_the_passphrase_for_this_backup,
      );
      return;
    }
    final choice = ImportChoice(passphrase: _passphrase.text, mode: _mode);
    _passphrase.clear();
    Navigator.of(context).pop(choice);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.restore_configuration,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('import_passphrase_field'),
            controller: _passphrase,
            obscureText: _obscure,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.l10n.passphrase,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _obscure = !_obscure),
                tooltip: _obscure
                    ? context.l10n.show_passphrase
                    : context.l10n.hide_passphrase,
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 16),
          RadioGroup<ConfigImportMode>(
            groupValue: _mode,
            onChanged: (value) => setState(() => _mode = value!),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                RadioListTile<ConfigImportMode>(
                  key: Key('import_mode_merge'),
                  value: ConfigImportMode.merge,
                  title: Text(context.l10n.merge),
                  subtitle: Text(
                    context
                        .l10n
                        .add_and_update_connections_from_the_backup_keep_the_rest,
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
                RadioListTile<ConfigImportMode>(
                  key: Key('import_mode_replace'),
                  value: ConfigImportMode.replace,
                  title: Text(context.l10n.replace),
                  subtitle: Text(
                    context.l10n.delete_connections_that_are_not_in_the_backup,
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.l10n.cancel),
              ),
              const Spacer(),
              FilledButton.icon(
                key: const Key('import_confirm_button'),
                onPressed: _submit,
                icon: const Icon(Icons.restore),
                label: Text(context.l10n.restore),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Shows what a decrypted backup would do — which hosts are added or updated,
/// which existing connections replace mode deletes — and only returns true
/// once the user explicitly confirms applying it. An imported file is
/// untrusted input; nothing is written before this gate.
class ImportPreviewSheet extends StatelessWidget {
  final ConfigImportPlan plan;

  const ImportPreviewSheet({required this.plan, super.key});

  @override
  Widget build(BuildContext context) {
    final preview = plan.preview;
    final theme = Theme.of(context);
    final created = DateFormat.yMMMd().format(preview.createdAt.toLocal());
    return SafeArea(
      child: Padding(
        key: const Key('import_preview_sheet'),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.review_backup_title,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.backup_created_on_by(created, preview.appVersion),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final entry in preview.entries)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            entry.isNew ? Icons.add_circle_outline : Icons.sync,
                            size: 18,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.label,
                                  style: theme.textTheme.bodyMedium,
                                ),
                                Text(
                                  '${entry.host}:${entry.port}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _Tag(
                            label: entry.isNew
                                ? context.l10n.new_connection_tag
                                : context.l10n.updates_existing_tag,
                          ),
                          if (entry.hasSecrets)
                            Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Icon(
                                Icons.key,
                                size: 16,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (preview.removedConnectionLabels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                context.l10n.will_remove_connections(
                  preview.removedConnectionLabels.join(', '),
                ),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              [
                context.l10n.settings_count(preview.preferencesCount),
                if (preview.certificatesCount > 0)
                  context.l10n.certificates_count(preview.certificatesCount),
              ].join(' · '),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton(
                  key: const Key('import_preview_cancel_button'),
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(context.l10n.cancel),
                ),
                const Spacer(),
                FilledButton.icon(
                  key: const Key('import_apply_button'),
                  onPressed: () => Navigator.of(context).pop(true),
                  icon: const Icon(Icons.restore),
                  label: Text(context.l10n.restore),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  final String label;

  const _Tag({required this.label});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: scheme.secondaryContainer,
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, color: scheme.onSecondaryContainer),
      ),
    );
  }
}

/// Settings card that exports the current configuration to an encrypted file
/// and restores it on another device.
class ConfigBackupCard extends StatefulWidget {
  /// Produces the encrypted backup file contents. Injected so the card can be
  /// tested without touching the platform file system.
  final Future<String> Function(String passphrase) onExport;

  /// Hands the encrypted contents to the platform (share sheet, file save).
  /// Returns a short description of where it went, or null if the user
  /// cancelled.
  final Future<String?> Function(String contents) onDeliverExport;

  /// Reads a backup file chosen by the user. Returns null if cancelled.
  final Future<String?> Function() onPickBackupFile;

  /// Decrypts a backup and computes what applying it would do. Nothing is
  /// written yet — the result is shown in a preview the user must confirm.
  final Future<ConfigImportPlan> Function(
    String contents,
    String passphrase,
    ConfigImportMode mode,
  )
  onPlanImport;

  /// Applies a plan the user confirmed in the preview.
  final Future<ConfigImportResult> Function(ConfigImportPlan plan)
  onApplyImport;

  const ConfigBackupCard({
    required this.onExport,
    required this.onDeliverExport,
    required this.onPickBackupFile,
    required this.onPlanImport,
    required this.onApplyImport,
    super.key,
  });

  @override
  State<ConfigBackupCard> createState() => _ConfigBackupCardState();
}

class _ConfigBackupCardState extends State<ConfigBackupCard> {
  bool _busy = false;
  String? _status;
  String? _error;

  Future<void> _runExport() async {
    final choice = await showModalBottomSheet<ExportPassphraseChoice>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const ExportPassphraseSheet(),
    );
    if (choice == null || !mounted) return;

    setState(() {
      _busy = true;
      _status = null;
      _error = null;
    });
    try {
      final contents = await widget.onExport(choice.passphrase);
      final destination = await widget.onDeliverExport(contents);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = destination == null
            ? null
            : context.l10n.backup_exported(destination);
      });
    } on ConfigBackupException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = context.l10n.the_backup_could_not_be_exported;
      });
    }
  }

  Future<void> _runImport() async {
    final contents = await widget.onPickBackupFile();
    if (contents == null || !mounted) return;

    final choice = await showModalBottomSheet<ImportChoice>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const ImportOptionsSheet(),
    );
    if (choice == null || !mounted) return;

    setState(() {
      _busy = true;
      _status = null;
      _error = null;
    });
    final ConfigImportPlan plan;
    try {
      plan = await widget.onPlanImport(
        contents,
        choice.passphrase,
        choice.mode,
      );
    } on ConfigBackupException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = context.l10n.the_backup_could_not_be_restored;
      });
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);

    // The file is untrusted input: show exactly what applying it does —
    // hosts added or repointed, connections replace mode deletes — and
    // require an explicit confirmation before anything is written.
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ImportPreviewSheet(plan: plan),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.onApplyImport(plan);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = result.summary;
      });
    } on ConfigBackupException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = context.l10n.the_backup_could_not_be_restored;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.settings_backup_restore,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.l10n.backup_restore,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              context
                  .l10n
                  .save_your_connections_and_settings_to_an_encrypted_file_then,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            if (_busy)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('config_export_button'),
                      onPressed: _runExport,
                      icon: const Icon(Icons.upload_file),
                      label: Text(context.l10n.export_label),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('config_import_button'),
                      onPressed: _runImport,
                      icon: const Icon(Icons.download),
                      label: Text(context.l10n.import_label),
                    ),
                  ),
                ],
              ),
            if (_status != null) ...[
              const SizedBox(height: 12),
              Text(
                _status!,
                key: const Key('config_backup_status'),
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                key: const Key('config_backup_error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
