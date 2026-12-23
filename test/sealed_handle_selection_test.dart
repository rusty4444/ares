// Regression guard for #595 (Android selection-handle drag freeze).
//
// The framework's selection-handle hit detector is translucent and returns its
// child's hit result. Material's teardrop covers only the central 22x22 of the
// 48x48 interactive box, so a drag that starts on the transparent ring leaks
// through to the transcript; the region's eager drag recognizer then enters the
// gesture arena and steals the drag, freezing the selection.
// SealedHandleSelectionControls makes the whole box opaque so the pointer stays
// with the handle and the drag extends. Upstream framework fix:
// flutter/flutter#199199. If the seal regresses (the box stops being opaque)
// the ring drag below stops extending and this test goes red.
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/ui/transcript_selection_to_composer.dart';

const String _dense =
    'Alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo '
    'lima mike november oscar papa quebec romeo sierra tango uniform '
    'victor whiskey xray yankee zulu alpha bravo charlie delta echo '
    'foxtrot golf hotel india juliet kilo lima mike november oscar papa '
    'quebec romeo sierra tango uniform victor whiskey xray yankee zulu '
    'alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo '
    'lima mike november oscar papa quebec romeo sierra tango.';

const String _word = 'kilo';

// The 48x48 interactive box of the end handle (rightmost box; the end handle
// sits at the selection's end in LTR text). Takes the largest gesture-detector
// rect under each handle overlay so it works whether or not the seal wraps the
// teardrop in an extra detector.
Rect? _endHandleBox(WidgetTester tester) {
  final handles = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_SelectionHandleOverlay',
  );
  Rect? endBox;
  for (final el in handles.evaluate()) {
    Rect? box;
    for (final e
        in find
            .descendant(
              of: find.byWidgetPredicate((w) => identical(w, el.widget)),
              matching: find.byType(RawGestureDetector),
            )
            .evaluate()) {
      final ro = e.renderObject!;
      final r = MatrixUtils.transformRect(
        ro.getTransformTo(null),
        Offset.zero & ro.paintBounds.size,
      );
      if (box == null || (r.width * r.height) > (box.width * box.height)) {
        box = r;
      }
    }
    if (box != null && (endBox == null || box.left > endBox.left)) endBox = box;
  }
  return endBox;
}

// Mounts [child] the way the transcript does. Forcing the platform on ThemeData
// lets a test pin that the wiring reads Theme.of(context).platform rather than
// defaultTargetPlatform, because here the two differ.
Widget _harness(Widget child, TargetPlatform platform) {
  return MaterialApp(
    locale: const Locale('en'),
    theme: ThemeData(platform: platform),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  group('sealed handle selection (#595)', () {
    test('the seal is applied on Android only', () {
      expect(
        sealedHandleControlsFor(TargetPlatform.android),
        same(sealedHandleSelectionControls),
      );
      expect(sealedHandleControlsFor(TargetPlatform.iOS), isNull);
      expect(sealedHandleControlsFor(TargetPlatform.macOS), isNull);
      expect(sealedHandleControlsFor(TargetPlatform.windows), isNull);
      expect(sealedHandleControlsFor(TargetPlatform.linux), isNull);
    });

    testWidgets('a drag that starts on the handle ring extends the selection', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(420, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectableRegion(
              selectionControls: sealedHandleSelectionControls,
              // Zero-size toolbar: isolates the handle behavior from toolbar
              // layout. It never hit-tests, so it cannot mask the handle box.
              contextMenuBuilder: (context, state) => const SizedBox.shrink(),
              child: SingleChildScrollView(child: const Text(_dense)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rich = find.byType(RichText).evaluate().firstWhere(
        (e) => (e.widget as RichText).text.toPlainText().contains(_word),
      );
      final paragraph = rich.renderObject! as RenderParagraph;
      paragraph.showOnScreen();
      await tester.pumpAndSettle();

      final text = paragraph.text.toPlainText();
      final wordStart = text.indexOf(_word);
      final caret = paragraph.getOffsetForCaret(
        TextPosition(offset: wordStart + 1),
        Rect.zero,
      );
      await tester.longPressAt(
        paragraph.localToGlobal(caret) + const Offset(4, 8),
      );
      await tester.pumpAndSettle();

      expect(
        paragraph.selections,
        isNotEmpty,
        reason: 'long-press should select the word',
      );
      final before = paragraph.selections.first;

      final box = _endHandleBox(tester);
      expect(box, isNotNull, reason: 'the end handle should be present');

      // A point on the transparent ring: inside the 48x48 box, outside the
      // centered 22x22 teardrop. Before the seal this leaked to the transcript
      // and the region's drag recognizer stole the drag, freezing the selection.
      final start = box!.topLeft + const Offset(2, 2);
      final hit = tester.hitTestOnBinding(start);
      expect(
        hit.path.any((e) => e.target == paragraph),
        isFalse,
        reason: 'a ring pointer must not reach the transcript behind the handle',
      );

      final gesture = await tester.startGesture(start);
      await tester.pump();
      for (var step = 1; step <= 12; step++) {
        await gesture.moveTo(start + Offset(step * 6.0, step * 6.0));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      final after = paragraph.selections.isEmpty
          ? null
          : paragraph.selections.first;
      expect(after, isNotNull);
      expect(
        after!.end,
        greaterThan(before.end),
        reason: 'a ring drag must extend the selection, not freeze it',
      );
    });
  });

  group('wiring: the transcript surfaces pass the scoped controls', () {
    testWidgets(
      'TranscriptSelectionArea seals on Android and is native elsewhere',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            TranscriptSelectionArea(child: const Text(_dense)),
            TargetPlatform.android,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SelectionArea>(find.byType(SelectionArea))
              .selectionControls,
          same(sealedHandleSelectionControls),
        );

        await tester.pumpWidget(
          _harness(
            TranscriptSelectionArea(child: const Text(_dense)),
            TargetPlatform.iOS,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SelectionArea>(find.byType(SelectionArea))
              .selectionControls,
          isNull,
        );
      },
    );

    testWidgets(
      'TranscriptSelectableText seals on Android and is native elsewhere',
      (tester) async {
        await tester.pumpWidget(
          _harness(TranscriptSelectableText(_dense), TargetPlatform.android),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SelectableText>(find.byType(SelectableText))
              .selectionControls,
          same(sealedHandleSelectionControls),
        );

        await tester.pumpWidget(
          _harness(TranscriptSelectableText(_dense), TargetPlatform.iOS),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SelectableText>(find.byType(SelectableText))
              .selectionControls,
          isNull,
        );
      },
    );
  });
}