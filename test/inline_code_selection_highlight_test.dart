// Inline code (the monospace "different font" spans) must stay visibly
// selectable. Flutter paints TextStyle.backgroundColor AFTER the selection
// highlight, so an opaque code background hides the highlight: the text is
// still selected and copies fine, but the user sees no tint when selecting
// it. The contract this pins: the inline code style's background must be
// clearly translucent, so the selection highlight shows through it — for
// the built-in palettes AND the profile/imported-palette path, where the
// stroke token maps to the opaque outlineVariant.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/markdown_prose.dart';

TextStyle? _codeSpanStyle(WidgetTester tester, String codeText) {
  for (final e in find.byType(RichText).evaluate()) {
    TextStyle? found;
    (e.widget as RichText).text.visitChildren((span) {
      if (span is TextSpan && span.text == codeText) {
        found = span.style;
        return false;
      }
      return true;
    });
    if (found != null) return found;
  }
  return null;
}

void main() {
  Future<void> mount(WidgetTester tester, ThemeData theme) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: SelectionArea(
          child: NgMarkdownProse(text: 'Run `hermes model` now'),
        ),
      ),
    );
    await tester.pump();
  }

  void expectTranslucentCodeChip(WidgetTester tester) {
    final style = _codeSpanStyle(tester, 'hermes model');
    expect(style, isNotNull, reason: 'inline code span not rendered');
    final bg = style!.backgroundColor;
    expect(bg, isNotNull, reason: 'inline code keeps its chip look');
    expect(
      bg!.a,
      lessThanOrEqualTo(0.25),
      reason: 'a near-opaque code background paints over the selection '
          'highlight, so selected inline code never appears highlighted',
    );
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'inline code chip stays translucent under ${brightness.name} built-in '
      'theme so the selection highlight shows through',
      (tester) async {
        await mount(
          tester,
          nextGenTheme(brightness, NextGenLook.instance),
        );
        expectTranslucentCodeChip(tester);
      },
    );
  }

  testWidgets(
    'inline code chip stays translucent under a profile/imported palette '
    '(stroke maps to the opaque outlineVariant there)',
    (tester) async {
      final scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xFF6750A4),
        brightness: Brightness.light,
      );
      // The D1 trap: the profile path maps stroke to outlineVariant, which
      // is opaque — the use site must force translucency itself.
      expect(scheme.outlineVariant.a, 1.0);
      await mount(
        tester,
        nextGenTheme(
          Brightness.light,
          NextGenLook.instance,
          profileScheme: scheme,
        ),
      );
      expectTranslucentCodeChip(tester);
    },
  );
}
