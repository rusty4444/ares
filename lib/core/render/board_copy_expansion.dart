import 'dart:async';

final _fenceMarkerLine = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
final _boardDirectiveLine = RegExp(
  r'^ {0,3}::blocks\{id="([0-9a-f]{8})"\}[ \t]*(\r?)$',
);

/// Tracks a monotonic copy sequence so a slower, superseded async copy cannot
/// overwrite the clipboard or show a stale toast after a newer copy starts.
class CopyGate {
  int _seq = 0;

  /// Begins a new copy operation and returns its monotonic sequence token.
  int begin() => ++_seq;

  /// Returns true if [seq] is still the most recently started copy operation.
  bool isCurrent(int seq) => seq == _seq;
}

/// Expands standalone `::blocks{id="..."}` board placeholders (8-hex IDs,
/// outside fenced code blocks) by fetching each distinct ID once concurrently
/// with [fetch].
///
/// Never throws: any fetch error, timeout, or empty result leaves that
/// placeholder's raw tag untouched. Text without placeholders passes through
/// unchanged.
Future<String> expandBoardTags(
  String text,
  Future<String> Function(String) fetch, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  if (!text.contains('::blocks')) return text;

  final lines = text.split('\n');
  final slots = <({int lineIndex, String id, String cr})>[];
  String? fence;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final mark = _fenceMarkerLine.firstMatch(line);
    if (fence == null && mark != null) {
      fence = mark.group(1)!;
    } else if (fence != null && mark != null) {
      final closing = mark.group(1)!;
      if (closing[0] == fence[0] &&
          closing.length >= fence.length &&
          mark.group(2)!.trim().isEmpty) {
        fence = null;
      }
    } else if (fence == null) {
      final match = _boardDirectiveLine.firstMatch(line);
      if (match != null) {
        slots.add((lineIndex: i, id: match.group(1)!, cr: match.group(2)!));
      }
    }
  }

  if (slots.isEmpty) return text;

  final distinctIds = <String>{for (final slot in slots) slot.id}.toList();
  final results = await Future.wait<String?>(
    distinctIds.map((id) => _fetchBoardMarkdown(id, fetch, timeout)),
  );

  final resolved = <String, String>{};
  for (var i = 0; i < distinctIds.length; i++) {
    final markdown = results[i];
    if (markdown != null) {
      resolved[distinctIds[i]] = markdown;
    }
  }

  if (resolved.isEmpty) return text;

  for (final slot in slots) {
    final markdown = resolved[slot.id];
    if (markdown != null) {
      lines[slot.lineIndex] = slot.cr.isEmpty
          ? markdown
          : '${markdown.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n')}${slot.cr}';
    }
  }
  return lines.join('\n');
}

Future<String?> _fetchBoardMarkdown(
  String id,
  Future<String> Function(String) fetch,
  Duration timeout,
) async {
  try {
    final markdown = await fetch(id).timeout(timeout);
    if (markdown.trim().isEmpty) return null;
    return markdown;
  } catch (_) {
    return null;
  }
}
