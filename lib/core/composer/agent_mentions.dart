/// Ordinary chat mentions are identification for message_agent, not fan-out.
/// Matches Desktop hermes-bots/plugin.tsx's mention middleware: the current
/// session composes its own message, and reports unavailable tools explicitly.
library;

class AgentMentionResolutionException implements Exception {
  const AgentMentionResolutionException();
}

String publicAgentMentionText(String text) {
  const marker =
      '\n\n[@mentions resolved from the Bot Mode roster — the user is referring to: ';
  const ending =
      'If this session has no message_agent tool, agent messaging is unavailable here — say so.]';
  final start = text.lastIndexOf(marker);
  return start >= 0 && text.endsWith(ending) ? text.substring(0, start) : text;
}

class AgentMentionToken {
  const AgentMentionToken(this.start, this.end, this.handle);
  final int start;
  final int end;
  final String handle;
}

Iterable<AgentMentionToken> agentMentionTokens(String text) sync* {
  final code = RegExp(r'```[\s\S]*?```|`[^`\n]*`').allMatches(text).toList();
  for (final m in RegExp(
    r'(^|[\s(\[{])@([a-zA-Z0-9][a-zA-Z0-9_.:-]*)',
  ).allMatches(text)) {
    final start = m.start + m.group(1)!.length;
    if (code.any((c) => start >= c.start && start < c.end)) continue;
    // Never treat a qualified/foreign identity or an email as a local tag.
    if (m.end < text.length && text[m.end] == '@') continue;
    yield AgentMentionToken(start, m.end, m.group(2)!);
  }
}

String identifyAgentMentions(
  String text,
  Map<String, dynamic> roster, {
  String? activeProfile,
}) {
  final raw = roster['profiles'];
  if (raw is! List) throw const FormatException('Invalid agent roster');
  final rows = raw
      .whereType<Map>()
      .where((r) => r['remoteSource'] != true && r['connectionId'] == null)
      .toList();
  final hermesTaken = rows.any((r) => r['name'] == 'hermes');
  final byHandle = <String, Map?>{};
  for (final row in rows) {
    final name = row['name'];
    if (name is! String ||
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]*$').hasMatch(name)) {
      continue;
    }
    final handle = name == 'default' && !hermesTaken ? 'hermes' : name;
    for (final form in {name.toLowerCase(), handle.toLowerCase()}) {
      if (byHandle.containsKey(form)) {
        byHandle[form] = null;
      } else {
        byHandle[form] = row;
      }
    }
  }
  final seen = <String>{};
  final lines = <String>[];
  for (final token in agentMentionTokens(text)) {
    final row = byHandle[token.handle.toLowerCase()];
    final name = row?['name'];
    if (name is! String || name == activeProfile || !seen.add(name)) continue;
    final handle = name == 'default' && !hermesTaken ? 'hermes' : name;
    lines.add(
      '@$handle = agent profile "$name" (message_agent target: "$handle")',
    );
  }
  if (lines.isEmpty) return text;
  return '$text\n\n[@mentions resolved from the Bot Mode roster — the user is referring to: ${lines.join('; ')}. If they want one of these agents contacted, compose your own message and send it with your message_agent tool; never forward the user’s text verbatim. If this session has no message_agent tool, agent messaging is unavailable here — say so.]';
}
