import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show HitTestBehavior, SelectedContent;
import 'package:flutter/services.dart';

import '../../core/l10n/l10n.dart';
import '../../core/services/shortcuts_store.dart';
import '../../core/widgets/desktop_shortcuts.dart';

/// Formats selected transcript text as a Markdown blockquote for the composer.
///
/// Blank interior lines become bare `>` so the whole selection stays one
/// continuous quote block. Returns `''` when [selection] has no visible text.
String formatTranscriptQuoteBlock(String selection) {
  final normalised = selection
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (normalised.isEmpty) return '';
  return normalised
      .split('\n')
      .map((line) => line.isEmpty ? '>' : '> $line')
      .join('\n');
}

/// Inserts [selection] into [controller] as a Markdown blockquote block,
/// separated cleanly from any existing draft (matching Desktop's block insert
/// in `apps/desktop/src/app/chat/composer/hooks/use-composer-draft.ts:285-288`),
/// and places the caret on a blank line beneath it.
///
/// Returns true when text was inserted.
bool insertQuotedSelectionIntoComposer(
  TextEditingController controller,
  String selection,
) {
  final quoted = formatTranscriptQuoteBlock(selection);
  if (quoted.isEmpty) return false;
  final current = controller.text;
  final String next;
  if (current.trim().isEmpty) {
    next = '$quoted\n\n';
  } else if (current.endsWith('\n\n')) {
    next = '$current$quoted\n\n';
  } else if (current.endsWith('\n')) {
    next = '$current\n$quoted\n\n';
  } else {
    next = '$current\n\n$quoted\n\n';
  }
  controller.value = TextEditingValue(
    text: next,
    selection: TextSelection.collapsed(offset: next.length),
  );
  return true;
}

/// The platform-appropriate Cmd/Ctrl+L chord for desktop platforms, or null
/// on touch platforms where desktop shortcuts are inactive.
KeyChord? selectionToComposerChordForPlatform([TargetPlatform? platform]) {
  final target = platform ?? defaultTargetPlatform;
  if (!desktopShortcutsAvailable(target)) return null;
  return target == TargetPlatform.macOS
      ? const KeyChord(key: LogicalKeyboardKey.keyL, meta: true)
      : const KeyChord(key: LogicalKeyboardKey.keyL, ctrl: true);
}

/// True when [event] is the desktop Cmd+L (macOS) or Ctrl+L (Windows/Linux)
/// send-selection-to-composer chord (matching Hermes Desktop's `mod+l`,
/// `apps/desktop/src/lib/keybinds/actions.ts:533`).
bool isSelectionToComposerChord(KeyEvent event, {TargetPlatform? platform}) {
  if (event is! KeyDownEvent) return false;
  final chord = selectionToComposerChordForPlatform(platform);
  if (chord == null) return false;
  final activator = SingleActivator(
    chord.key,
    meta: chord.meta,
    control: chord.ctrl,
    shift: chord.shift,
    alt: chord.alt,
  );
  return activator.accepts(event, HardwareKeyboard.instance);
}

/// True when a shell shortcut in [ShortcutsStore] already claims the Cmd/Ctrl+L
/// chord on [platform], so the transcript handler yields and never shadows it.
bool isSelectionToComposerShadowed(
  ShortcutsStore? store, {
  TargetPlatform? platform,
}) {
  final target = platform ?? defaultTargetPlatform;
  final chord = selectionToComposerChordForPlatform(target);
  if (chord == null) return false;
  final plan =
      store?.plan(platform: target) ??
      ShortcutPlan.resolve(const <String, String>{}, target);
  return plan.firing.containsKey(chord);
}

/// Tracks the currently selected transcript text for the Cmd/Ctrl+L shortcut.
class TranscriptSelectionController {
  Object? _source;
  String _selectedText = '';

  String get selectedText => _selectedText;
  bool get hasSelection => _selectedText.trim().isNotEmpty;

  void updateSelection(Object source, String? text) {
    final value = text ?? '';
    if (value.trim().isEmpty) {
      if (identical(_source, source)) {
        _source = null;
        _selectedText = '';
      }
      return;
    }
    _source = source;
    _selectedText = value;
  }

  void updateFromTextSelection(
    Object source,
    String fullText,
    TextSelection selection,
  ) {
    if (!selection.isValid ||
        selection.isCollapsed ||
        selection.start < 0 ||
        selection.end > fullText.length) {
      updateSelection(source, '');
      return;
    }
    updateSelection(source, selection.textInside(fullText));
  }

  void clearIfSource(Object source) {
    if (identical(_source, source)) {
      _source = null;
      _selectedText = '';
    }
  }

  void clear() {
    _source = null;
    _selectedText = '';
  }
}

/// Provides the chat composer's "Add to chat" action to transcript selection
/// toolbars and tracks the active transcript selection for Cmd/Ctrl+L.
class TranscriptSelectionScope extends InheritedWidget {
  const TranscriptSelectionScope({
    super.key,
    required this.controller,
    required this.onAddToChat,
    required super.child,
  });

  final TranscriptSelectionController controller;
  final void Function(String text) onAddToChat;

  static TranscriptSelectionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TranscriptSelectionScope>();

  @override
  bool updateShouldNotify(TranscriptSelectionScope oldWidget) =>
      !identical(oldWidget.controller, controller) ||
      oldWidget.onAddToChat != onAddToChat;
}

/// Wraps a chat view with [TranscriptSelectionScope] and binds desktop
/// Cmd/Ctrl+L to send the active transcript selection to the composer without
/// shadowing any binding registered in [ShortcutsStore].
class TranscriptSelectionShortcutHost extends StatelessWidget {
  const TranscriptSelectionShortcutHost({
    super.key,
    required this.controller,
    required this.onAddToChat,
    required this.child,
    this.shortcutsStore,
    this.platformOverride,
  });

  final TranscriptSelectionController controller;
  final void Function(String text) onAddToChat;
  final ShortcutsStore? shortcutsStore;
  final TargetPlatform? platformOverride;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TranscriptSelectionScope(
      controller: controller,
      onAddToChat: onAddToChat,
      child: Focus(
        includeSemantics: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (!controller.hasSelection) return KeyEventResult.ignored;
          if (!isSelectionToComposerChord(event, platform: platformOverride)) {
            return KeyEventResult.ignored;
          }
          if (isSelectionToComposerShadowed(
            shortcutsStore,
            platform: platformOverride,
          )) {
            return KeyEventResult.ignored;
          }
          final text = controller.selectedText;
          controller.clear();
          onAddToChat(text);
          return KeyEventResult.handled;
        },
        child: child,
      ),
    );
  }
}

/// Context-menu builder for a [SelectionArea] in the transcript that appends
/// the localised "Add to chat" action alongside the platform's Copy / Select All
/// items.
Widget transcriptSelectionAreaMenu(
  BuildContext context,
  SelectableRegionState state, {
  required String Function() selectedText,
}) {
  final items = List<ContextMenuButtonItem>.of(state.contextMenuButtonItems);
  final scope =
      TranscriptSelectionScope.maybeOf(state.context) ??
      TranscriptSelectionScope.maybeOf(context);
  final text = selectedText();
  if (scope != null && text.trim().isNotEmpty) {
    items.add(
      ContextMenuButtonItem(
        label: state.context.sharedL10n.ng_h1cr_add_to_chat,
        onPressed: () {
          state.clearSelection();
          state.hideToolbar();
          scope.controller.clear();
          scope.onAddToChat(text);
        },
      ),
    );
  }
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: state.contextMenuAnchors,
    buttonItems: items,
  );
}

/// Context-menu builder for a [SelectableText] in the transcript that appends
/// the localised "Add to chat" action when text is selected.
Widget transcriptSelectableTextMenu(
  BuildContext context,
  EditableTextState state,
) {
  final items = List<ContextMenuButtonItem>.of(state.contextMenuButtonItems);
  final scope =
      TranscriptSelectionScope.maybeOf(state.context) ??
      TranscriptSelectionScope.maybeOf(context);
  final value = state.textEditingValue;
  final selected = value.selection.isValid && !value.selection.isCollapsed
      ? value.selection.textInside(value.text)
      : '';
  if (scope != null && selected.trim().isNotEmpty) {
    items.add(
      ContextMenuButtonItem(
        label: state.context.sharedL10n.ng_h1cr_add_to_chat,
        onPressed: () {
          state.hideToolbar();
          scope.controller.clear();
          scope.onAddToChat(selected);
        },
      ),
    );
  }
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: state.contextMenuAnchors,
    buttonItems: items,
  );
}

/// Selection controls that seal the selection handle's interactive box against
/// hit-test passthrough (ares #595; upstream fix flutter/flutter#199199).
///
/// The framework's handle detector is translucent: a translucent box always
/// adds itself to the hit path but *returns the child's hit result*
/// ([RenderProxyBoxWithHitTestBehavior.hitTest]). Material's teardrop covers
/// only the central 22x22 of the 48x48 box, so a finger landing on the outer
/// ring misses the child, the detector reports a miss, and `_RenderTheater`
/// continues hit-testing into the entry behind the handle. The transcript is
/// then hit too, and the region's drag-to-select recognizer
/// (`eagerVictoryOnDrag` on Android) enters the gesture arena and can steal a
/// diagonal handle drag -- the selection appears to freeze.
///
/// Making the handle's hit target fill the whole interactive box means the
/// outer detector always claims the pointer, the transcript behind the handle
/// never enters the arena, and every handle drag works. The teardrop is drawn
/// at the same spot as the Material default, so there is no visual change.
class SealedHandleSelectionControls
    extends MaterialTextSelectionHandleControls {
  /// The framework expands a handle's hit box to this size
  /// (`kMinInteractiveDimension`).
  static const double _box = kMinInteractiveDimension;

  /// Material's teardrop size (`_kHandleSize` in material/text_selection.dart).
  static const double _teardrop = 22.0;

  /// Centers the 22x22 teardrop within the 48x48 box.
  static const Offset _center = Offset(
    (_box - _teardrop) / 2,
    (_box - _teardrop) / 2,
  );

  @override
  Size getHandleSize(double textLineHeight) => const Size(_box, _box);

  @override
  Offset getHandleAnchor(TextSelectionHandleType type, double textLineHeight) {
    // The teardrop is centered in the larger box, while Material's anchor is
    // relative to the 22x22 teardrop, so shift it by the centering offset.
    return super.getHandleAnchor(type, textLineHeight) + _center;
  }

  @override
  Widget buildHandle(
    BuildContext context,
    TextSelectionHandleType type,
    double textHeight, [
    VoidCallback? onTap,
  ]) {
    // An opaque Listener fills the whole box and claims every pointer that
    // lands in it, so the translucent detector above always reports a hit and
    // the theater never falls through to the transcript. It carries no gesture
    // callbacks: a tap on the ring is absorbed (selection preserved), while the
    // teardrop keeps its own tap-to-collapse via the onTap passed to super.
    return Listener(
      behavior: HitTestBehavior.opaque,
      child: SizedBox.square(
        dimension: _box,
        child: Stack(
          children: [
            Positioned(
              left: _center.dx,
              top: _center.dy,
              child: super.buildHandle(context, type, textHeight, onTap),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shared instance for the transcript's selection surfaces.
final SealedHandleSelectionControls sealedHandleSelectionControls =
    SealedHandleSelectionControls();

/// Returns the sealed handle controls on Android, or `null` on every other
/// platform so that platform keeps its native handle appearance.
///
/// The #595 arena leak is a touch problem: a finger landing on the
/// transparent ring of the 48x48 handle box leaks through to the transcript,
/// and the region's eager drag recognizer steals the drag. Android is the
/// platform where this was reported and reproduced. Sealing there fixes the
/// freeze without changing the handle appearance on iOS, macOS, and Windows,
/// which keep their Cupertino or desktop controls.
TextSelectionControls? sealedHandleControlsFor(TargetPlatform platform) {
  return platform == TargetPlatform.android
      ? sealedHandleSelectionControls
      : null;
}

/// Drop-in replacement for [SelectionArea] inside the NextGen transcript that
/// wires both the "Add to chat" toolbar action and desktop Cmd/Ctrl+L tracking.
class TranscriptSelectionArea extends StatefulWidget {
  const TranscriptSelectionArea({super.key, required this.child});

  final Widget child;

  @override
  State<TranscriptSelectionArea> createState() =>
      _TranscriptSelectionAreaState();
}

class _TranscriptSelectionAreaState extends State<TranscriptSelectionArea> {
  String _selected = '';
  TranscriptSelectionController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = TranscriptSelectionScope.maybeOf(context)?.controller;
    if (!identical(_controller, next)) {
      _controller?.clearIfSource(this);
      _controller = next;
    }
  }

  @override
  void dispose() {
    _controller?.clearIfSource(this);
    super.dispose();
  }

  void _onSelectionChanged(SelectedContent? content) {
    _selected = content?.plainText ?? '';
    _controller?.updateSelection(this, _selected);
  }

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      selectionControls: sealedHandleControlsFor(Theme.of(context).platform),
      onSelectionChanged: _onSelectionChanged,
      contextMenuBuilder: (menuContext, state) => transcriptSelectionAreaMenu(
        menuContext,
        state,
        selectedText: () => _selected,
      ),
      child: widget.child,
    );
  }
}

/// Drop-in replacement for [SelectableText] inside the NextGen transcript that
/// wires both the "Add to chat" toolbar action and desktop Cmd/Ctrl+L tracking.
class TranscriptSelectableText extends StatefulWidget {
  const TranscriptSelectableText(this.data, {super.key, this.style});

  final String data;
  final TextStyle? style;

  @override
  State<TranscriptSelectableText> createState() =>
      _TranscriptSelectableTextState();
}

class _TranscriptSelectableTextState extends State<TranscriptSelectableText> {
  TranscriptSelectionController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = TranscriptSelectionScope.maybeOf(context)?.controller;
    if (!identical(_controller, next)) {
      _controller?.clearIfSource(this);
      _controller = next;
    }
  }

  @override
  void dispose() {
    _controller?.clearIfSource(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SelectableText(
      widget.data,
      style: widget.style,
      selectionControls: sealedHandleControlsFor(Theme.of(context).platform),
      contextMenuBuilder: transcriptSelectableTextMenu,
      onSelectionChanged: (selection, _) =>
          _controller?.updateFromTextSelection(this, widget.data, selection),
    );
  }
}
