import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:url_launcher/url_launcher.dart';

import 'render_contract.dart';

/// Renders a Hermes GenUI board. [markdown] is a trusted, local renderer; it
/// must not itself fetch resources or execute links.
class GenuiBoard extends StatefulWidget {
  const GenuiBoard({
    super.key,
    required this.id,
    required this.loadBoard,
    required this.markdown,
    this.loadMarkdown,
    this.onIntent,
  });

  final String id;
  final Future<Map<String, dynamic>> Function(String) loadBoard;
  final Widget Function(String) markdown;
  final Future<String> Function(String)? loadMarkdown;
  final Future<void> Function(String)? onIntent;

  @override
  State<GenuiBoard> createState() => _GenuiBoardState();
}

class _GenuiBoardState extends State<GenuiBoard> {
  late Future<Map<String, dynamic>> _board;
  String? _actionError;
  int _generation = 0;
  final Stopwatch _clock = Stopwatch()..start();
  int? _lastAcceptedAt;
  bool _inFlight = false;
  bool _fallbackLoading = false;
  int _fallbackGeneration = 0;
  String? _fallbackText;
  String? _fallbackError;
  bool _includedHasUnsupported = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _generation++;
    _actionError = null;
    _includedHasUnsupported = false;
    _clearFallback();
    _board = Future.sync(() => widget.loadBoard(widget.id));
  }

  void _markIncludedUnsupported(int generation) {
    if (_includedHasUnsupported || generation != _generation || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation && !_includedHasUnsupported) {
        setState(() => _includedHasUnsupported = true);
      }
    });
  }

  void _clearFallback() {
    _fallbackGeneration++;
    _fallbackLoading = false;
    _fallbackText = null;
    _fallbackError = null;
  }

  @override
  void didUpdateWidget(covariant GenuiBoard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.loadBoard != widget.loadBoard) {
      _load();
    } else if (oldWidget.loadMarkdown != widget.loadMarkdown) {
      _clearFallback();
    }
  }

  Future<void> _loadFallback() async {
    if (_fallbackLoading) return;
    final load = widget.loadMarkdown;
    if (load == null) {
      setState(() => _fallbackError = 'Plain-text fallback unavailable.');
      return;
    }
    final generation = _fallbackGeneration;
    setState(() {
      _fallbackLoading = true;
      _fallbackError = null;
    });
    try {
      final result = await load(widget.id);
      if (mounted && generation == _fallbackGeneration) {
        setState(() {
          _fallbackLoading = false;
          _fallbackText = result.isEmpty
              ? null
              : result.length > 12000
                  ? '${result.substring(0, 12000)}…'
                  : result;
          _fallbackError = result.isEmpty ? 'Plain-text fallback unavailable.' : null;
        });
      }
    } catch (_) {
      if (mounted && generation == _fallbackGeneration) {
        setState(() {
          _fallbackLoading = false;
          _fallbackError = 'Could not load plain-text fallback.';
        });
      }
    }
  }

  String _safeFallback(String value) {
    const limit = 12000;
    final bounded = value.length > limit ? '${value.substring(0, limit)}…' : value;
    const replacements = {
      '[': '［', ']': '］', '<': '＜', '>': '＞', '!': '！',
      ':': '：', '/': '／', '\\': '＼', '@': '＠', '.': '．',
    };
    return bounded.replaceAllMapped(
      RegExp(r'[\[\]<>!:./\\@]'),
      (match) => replacements[match[0]]!,
    );
  }

  Future<void> _send(String message) async {
    final now = _clock.elapsedMilliseconds;
    if (_inFlight ||
        (_lastAcceptedAt != null && now - _lastAcceptedAt! < intentThrottleMs)) {
      setState(() => _actionError = 'Message refused: please wait before sending again.');
      return;
    }
    _inFlight = true;
    final generation = _generation;
    final deliver = widget.onIntent;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Send this message?'),
          content: SingleChildScrollView(child: SelectableText(message.trim())),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Send'),
            ),
          ],
        ),
      );
      if (!mounted ||
          generation != _generation ||
          confirmed != true ||
          deliver == null ||
          deliver != widget.onIntent) {
        return;
      }
      _lastAcceptedAt = _clock.elapsedMilliseconds;
      await deliver(message.trim());
      if (mounted && generation == _generation && _actionError != null) {
        setState(() => _actionError = null);
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _actionError = 'Message refused: could not send message.');
      }
    } finally {
      _inFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _board,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError || snapshot.data?['blocks'] is! List) {
          return const Text('Could not load board.');
        }
        final renderer = _BoardRenderer(
          context,
          widget.markdown,
          widget.onIntent == null ? null : _send,
          boardGeneration: _generation,
          loadBoard: widget.loadBoard,
          ancestors: {widget.id},
          onIncludedUnsupported: () => _markIncludedUnsupported(_generation),
        );
        final board = snapshot.data!;
        final content = renderer.blocks(board['blocks'], 0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ...content,
            if (board['follow_ups'] != null)
              renderer.actions(board['follow_ups']),
            if (renderer.hasUnsupported || _includedHasUnsupported) ...[
              OutlinedButton(
                onPressed: _fallbackLoading ? null : _loadFallback,
                child: const Text('Load plain-text fallback'),
              ),
              if (_fallbackLoading) const Text('Loading plain-text fallback…'),
              if (_fallbackError != null) Text(_fallbackError!),
              if (_fallbackText != null) widget.markdown(_safeFallback(_fallbackText!)),
            ],
            if (_actionError != null) Text(_actionError!),
          ],
        );
      },
    );
  }
}

class _BoardRenderer {
  _BoardRenderer(
    this.context,
    this.markdown,
    this.send, {
    required this.boardGeneration,
    this.loadBoard,
    this.ancestors = const <String>{},
    this.onIncludedUnsupported,
  });

  final BuildContext context;
  final Widget Function(String) markdown;
  final Future<void> Function(String)? send;
  final int boardGeneration;
  final Future<Map<String, dynamic>> Function(String)? loadBoard;
  final Set<String> ancestors;
  final VoidCallback? onIncludedUnsupported;
  static const int maxItems = 30;
  static const int maxDepth = 6;
  static const int maxText = 2000;
  int remaining = 200;
  int remainingTableCells = 1200;
  int tableIndex = 0;
  int flipIndex = 0;
  int includeIndex = 0;
  bool hasUnsupported = false;

  String text(Object? value, [int limit = maxText]) {
    if (value is! String && value is! num) return '';
    final s = value.toString();
    return s.length > limit ? '${s.substring(0, limit)}…' : s;
  }

  String first(Map block, List<String> keys) {
    for (final key in keys) {
      final value = text(block[key]);
      if (value.trim().isNotEmpty) return value;
    }
    return '';
  }

  List? firstList(Map block, List<String> keys) {
    for (final key in keys) {
      if (block[key] is List) return block[key] as List;
    }
    return null;
  }

  Widget prose(Object? value) {
    final s = text(value);
    // Keep potentially active markdown (links, images, HTML, autolinks) inert.
    if (RegExp(r'[\[\]<>!:./\\@]').hasMatch(s)) return Text(s);
    return markdown(s);
  }

  List<Widget> blocks(Object? value, int depth) {
    if (value is! List) return [const Text('Invalid block list.')];
    if (depth > maxDepth) return [const Text('Nested content omitted.')];
    final result = <Widget>[];
    var count = 0;
    for (final block in value) {
      if (count >= maxItems || remaining <= 0) {
        result.add(const Text('Additional content omitted.'));
        break;
      }
      count++;
      remaining--;
      result.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: render(block, depth),
      ));
    }
    return result;
  }

  Widget render(Object? raw, int depth) {
    if (raw is! Map) {
      hasUnsupported = true;
      return const Text('Unsupported block.');
    }
    final kind = text(raw['type'], 80);
    switch (kind) {
      case 'heading':
        return Text(text(raw['text']), style: Theme.of(context).textTheme.titleLarge);
      case 'text':
        return prose(raw['text']);
      case 'callout':
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (first(raw, ['title']).isNotEmpty)
                Text(text(raw['title']), style: Theme.of(context).textTheme.titleMedium),
              prose(raw['text']),
            ]),
          ),
        );
      case 'divider':
        return const Divider();
      case 'stat':
        return stat(raw);
      case 'kpis':
        final items = raw['items'];
        if (items is! List) return fallback(raw);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final item in items.take(maxItems))
            item is Map ? stat(item) : const Text('Invalid stat.'),
          if (items.length > maxItems) const Text('Additional items omitted.'),
        ]);
      case 'list':
        return list(raw);
      case 'chart':
        return chart(raw);
      case 'table':
        return table(raw);
      case 'source':
        return source(raw);
      case 'badge':
        return badge(raw);
      case 'link':
        return link(raw);
      case 'image':
        return image(raw);
      case 'images':
        return images(raw);
      case 'bar':
        return bar(raw);
      case 'checklist':
        return checklist(raw);
      case 'progress':
        return progress(raw);
      case 'streak':
        return streak(raw);
      case 'tiles':
        return tiles(raw);
      case 'upnext':
        return upnext(raw);
      case 'weather':
        return weather(raw);
      case 'timeline':
        return timeline(raw);
      case 'steps':
        return steps(raw);
      case 'layers':
        return layers(raw);
      case 'heatmap':
        return heatmap(raw);
      case 'flip':
        return flip(raw);
      case 'calendar':
        return calendar(raw);
      case 'button':
        return action(raw);
      case 'actions':
        return actions(raw['items']);
      case 'section':
      case 'row':
      case 'grid':
      case 'columns':
        final children = firstList(raw, ['children', 'items', 'blocks', 'content']);
        if (children == null) return fallback(raw);
        final contents = blocks(children, depth + 1);
        final title = first(raw, ['title', 'label']);
        if (kind == 'section' && raw['collapsed'] == true) {
          return ExpansionTile(
            title: Text(title.isEmpty ? 'Details' : title),
            children: contents,
          );
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (title.isNotEmpty)
            Text(title, style: Theme.of(context).textTheme.titleMedium),
          ...contents,
        ]);
      case 'tabs':
        final tabs = raw['tabs'];
        if (tabs is! List) return fallback(raw);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final tab in tabs.take(maxItems))
            if (tab is Map)
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(first(tab, ['label']), style: Theme.of(context).textTheme.titleMedium),
                ...blocks(tab['children'], depth + 1),
              ])
            else
              const Text('Invalid tab.'),
          if (tabs.length > maxItems) const Text('Additional tabs omitted.'),
        ]);
      case 'flow':
        return flow(raw);
      case 'calculator':
        return calculator(raw);
      case 'simulate':
        return simulate(raw);
      case 'form':
        return form(raw);
      case 'include':
        return include(raw, depth);
      default:
        return fallback(raw);
    }
  }

  Widget stat(Map raw) {
    final label = first(raw, ['label', 'title']);
    final value = text(raw['value']);
    final unit = text(raw['unit'], 80);
    return Text('$label: ${value.isEmpty ? 'no data' : '$value${unit.isEmpty ? '' : ' $unit'}'}');
  }

  Widget list(Map raw) {
    final items = firstList(raw, ['items', 'rows']);
    if (items == null) return fallback(raw);
    final title = first(raw, ['title']);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.titleMedium),
      for (var i = 0; i < items.length && i < maxItems; i++)
        listItem(items[i], i, raw['ranked'] == true),
      if (items.length > maxItems) const Text('Additional items omitted.'),
    ]);
  }

  Widget listItem(Object? item, int index, bool ranked) {
    final prefix = ranked ? '${index + 1}.' : '•';
    if (item is String) return Text('$prefix ${text(item)}');
    if (item is! Map) return Text('$prefix Unsupported item');
    final name = first(item, ['title', 'name', 'label', 'text']);
    final subtitle = first(item, ['subtitle']);
    final value = first(item, ['value', 'price', 'rating', 'score', 'meta', 'badge']);
    return Text('$prefix $name${subtitle.isEmpty ? '' : ' — $subtitle'}${value.isEmpty ? '' : ' · $value'}');
  }

  Widget chart(Map raw) {
    final chartKind = text(raw['kind'], 80).trim().toLowerCase();
    final normalized = chartKind.replaceAll(RegExp(r'[\s_-]'), '');
    if (normalized == 'bar' ||
        normalized == 'hbar' ||
        normalized == 'horizontalbar' ||
        normalized == 'barh' ||
        normalized == 'line') {
      return _xyChart(raw, normalized);
    }
    if (chartKind != 'pie' && chartKind != 'donut') return fallback(raw);
    final rawX = raw['x'];
    final rawSeries = raw['series'];
    if (rawX is! List || rawSeries is! List || rawSeries.isEmpty) {
      return fallback(raw);
    }
    final firstSeries = rawSeries.first;
    if (firstSeries is! Map) return fallback(raw);
    final rawData = firstSeries['data'];
    if (rawData is! List) return fallback(raw);

    final count = math.min(math.min(rawX.length, rawData.length), maxItems);
    final entries = <({String label, double value})>[];
    var total = 0.0;
    for (var i = 0; i < count; i++) {
      final rawValue = rawData[i];
      if (rawValue is! num || !rawValue.isFinite || rawValue <= 0) continue;
      final label = text(rawX[i]);
      final value = rawValue.toDouble();
      entries.add((label: label, value: value));
      total += value;
    }
    if (entries.isEmpty || total <= 0) return fallback(raw);

    final slices = <_PieSlice>[];
    if (entries.length > _piePalette.length) {
      final named = [
        for (var i = 0; i < entries.length; i++)
          if (entries[i].label != 'Other') (index: i, entry: entries[i]),
      ]..sort((a, b) {
          final cmp = b.entry.value.compareTo(a.entry.value);
          return cmp != 0 ? cmp : a.index.compareTo(b.index);
        });
      final keepCount = _piePalette.length - 1;
      final keepIndexes = <int>{
        for (var i = 0; i < keepCount && i < named.length; i++) named[i].index,
      };
      var otherValue = 0.0;
      for (final entry in entries) {
        if (entry.label == 'Other') otherValue += entry.value;
      }
      // The web reference keeps the top slices in input order
      // (`shown = slices.filter(s => kept.has(s))`) and assigns palette
      // colors by position, so replay the kept set through `entries`
      // instead of emitting them in sorted-descending order.
      var palettePos = 0;
      for (var i = 0; i < entries.length; i++) {
        if (keepIndexes.contains(i)) {
          slices.add(_PieSlice(
            label: entries[i].label,
            value: entries[i].value,
            color: _piePalette[palettePos++],
          ));
        } else if (entries[i].label != 'Other') {
          otherValue += entries[i].value;
        }
      }
      if (otherValue > 0) {
        slices.add(_PieSlice(
          label: 'Other',
          value: otherValue,
          color: _pieOtherColor,
        ));
      }
    } else {
      for (final entry in entries) {
        final color = entry.label == 'Other'
            ? _pieOtherColor
            : _piePalette[slices.length % _piePalette.length];
        slices.add(_PieSlice(label: entry.label, value: entry.value, color: color));
      }
    }

    final rawTitle = first(raw, ['title']);
    final seriesName = first(firstSeries, ['name']);
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (seriesName.isNotEmpty ? seriesName : 'Chart');
    final seriesUnit = text(firstSeries['unit'], 40).trim();
    final chartUnit = text(raw['unit'], 40).trim();
    final unit = seriesUnit.isNotEmpty ? seriesUnit : chartUnit;
    final rawHeight = raw['height'];
    final size = rawHeight is num && rawHeight.isFinite
        ? rawHeight.toDouble().clamp(120.0, 480.0)
        : 240.0;

    return _PieChartBlock(
      title: title,
      seriesName: seriesName,
      unit: unit,
      donut: chartKind == 'donut',
      size: size,
      total: total,
      slices: slices,
    );
  }

  Widget _xyChart(Map raw, String normalizedKind) {
    final rawX = raw['x'];
    final rawSeries = raw['series'];
    if (rawX is! List || rawX.isEmpty || rawSeries is! List || rawSeries.isEmpty) {
      return fallback(raw);
    }
    final isLine = normalizedKind == 'line';
    final pointCap = isLine ? 120 : maxItems;
    final xCount = math.min(rawX.length, pointCap);
    var xLabels = [for (var i = 0; i < xCount; i++) text(rawX[i])];
    final chartUnit = text(raw['unit'], 40).trim();

    final parsedSeries = <_XYSeries>[];
    for (final entry in rawSeries) {
      if (parsedSeries.length >= 3) break;
      if (entry is! Map || entry['data'] is! List) continue;
      final rawData = entry['data'] as List;
      final data = <double?>[
        for (var i = 0; i < xLabels.length; i++)
          () {
            if (i >= rawData.length) return null;
            final v = rawData[i];
            if (v is num && v.isFinite) return v.toDouble();
            return null;
          }(),
      ];
      final seriesName = first(entry, ['name']);
      final seriesUnit = text(entry['unit'], 40).trim();
      parsedSeries.add(_XYSeries(
        name: seriesName,
        data: data,
        unit: seriesUnit.isNotEmpty ? seriesUnit : chartUnit,
      ));
    }
    if (parsedSeries.isEmpty ||
        parsedSeries.every((s) => s.data.every((v) => v == null))) {
      return fallback(raw);
    }

    final requestedType = isLine
        ? 'line'
        : (normalizedKind == 'bar' ? 'bar' : 'hbar');
    final drawnKind = requestedType == 'bar'
        ? _kindToDrawBar(xLabels, parsedSeries.length)
        : requestedType;

    var finalSeries = parsedSeries;
    if (raw['sortDesc'] == true && (drawnKind == 'bar' || drawnKind == 'hbar')) {
      final firstData = parsedSeries.first.data;
      final order = [for (var i = 0; i < xLabels.length; i++) i]
        ..sort((a, b) {
          final av = firstData[a];
          final bv = firstData[b];
          if (av == null && bv == null) return a.compareTo(b);
          if (av == null) return 1;
          if (bv == null) return -1;
          final cmp = bv.compareTo(av);
          return cmp != 0 ? cmp : a.compareTo(b);
        });
      xLabels = [for (final i in order) xLabels[i]];
      finalSeries = [
        for (final s in parsedSeries)
          _XYSeries(
            name: s.name,
            unit: s.unit,
            data: [for (final i in order) s.data[i]],
          ),
      ];
    }

    final rawTitle = first(raw, ['title']);
    final firstSeriesName = finalSeries.first.name;
    final title = rawTitle.isNotEmpty
        ? rawTitle
        : (firstSeriesName.isNotEmpty ? firstSeriesName : 'Chart');
    final rawHeight = raw['height'];
    final defaultHeight = drawnKind == 'line' ? 220.0 : 210.0;
    final height = rawHeight is num && rawHeight.isFinite
        ? rawHeight.toDouble().clamp(120.0, 480.0)
        : defaultHeight;
    final caveat = _clipCaption(raw['caveat'], 120);
    final source = _clipCaption(raw['source'], 120);
    final rawXLabel = _clipCaption(raw['xLabel'], 40);
    final rawYLabel = _clipCaption(raw['yLabel'], 40);
    final xLabel = drawnKind == 'hbar' ? (rawXLabel ?? rawYLabel) : rawXLabel;
    final yLabel = drawnKind == 'hbar' ? null : rawYLabel;
    final showFigure = raw['figure'] is bool ? raw['figure'] as bool : true;
    final changeTone = drawnKind == 'line' &&
        raw['tone'] == 'change' &&
        finalSeries.length == 1;
    final stepped = raw['stepped'] == true;

    final spec = _XYChartSpec(
      kind: drawnKind,
      title: title,
      x: xLabels,
      series: finalSeries,
      unit: chartUnit,
      height: height,
      caveat: caveat,
      source: source,
      xLabel: xLabel,
      yLabel: yLabel,
      showFigure: showFigure,
      changeTone: changeTone,
      stepped: stepped,
    );

    switch (drawnKind) {
      case 'hbar':
        return _HBarChartBlock(spec: spec);
      case 'bar':
        return _BarChartBlock(spec: spec);
      default:
        return _LineChartBlock(spec: spec);
    }
  }

  Widget table(Map raw) {
    final columns = raw['columns'];
    final rows = raw['rows'];
    if (columns is! List || columns.isEmpty || rows is! List) return fallback(raw);
    final cols = columns.take(8).toList();
    final rowCount = (remainingTableCells ~/ cols.length).clamp(0, maxItems);
    final visibleRows = rows.take(rowCount).toList();
    remainingTableCells -= visibleRows.length * cols.length;
    final omitted = columns.length > 8 || rows.length > visibleRows.length;
    if (omitted) hasUnsupported = true;
    final title = first(raw, ['caption', 'title']);
    String cell(Object? value) {
      if (value is Map) return text(value['text'] ?? value['value']);
      return value == null ? '–' : text(value);
    }

    if (cols.every((col) => col is Map)) {
      final locale = Localizations.localeOf(context).toString();
      final parsedCols = [
        for (final col in cols.cast<Map>())
          _TableColumn(
            id: col['id'],
            label: first(col, ['label', 'title', 'name', 'id']),
            kind: text(col['kind'], 40).trim().toLowerCase(),
            unit: text(col['unit'], 12).trim(),
            align: _parseTableAlign(col['align']),
            tone: _parseTableTone(col['tone']),
            max: _parsePositiveMax(col['max']),
          ),
      ];
      final parsedRows = [
        for (final row in visibleRows)
          () {
            final rowSources = row is Map
                ? _readTableSources(row['sources'] ?? row['sourceIds'])
                : const <_TableSource>[];
            return _TableRow(
              cells: [
                for (var i = 0; i < parsedCols.length; i++)
                  () {
                    final col = parsedCols[i];
                    final rawCell = _lookupStructuredCell(row, col, i);
                    if (col.kind == 'sources') {
                      final cellSources = _readTableSources(
                        rawCell is List
                            ? rawCell
                            : rawCell != null
                                ? [rawCell]
                                : const [],
                      );
                      final sources = cellSources.isNotEmpty
                          ? cellSources
                          : rowSources;
                      final display = sources.isEmpty
                          ? '–'
                          : sources.map((s) => s.label).join(', ');
                      return _TableCellData(
                        display: display,
                        sortKey: _parseSortKey(null, display, col.kind),
                        sources: sources,
                      );
                    }
                    final display = _formatTableCell(
                      rawCell,
                      col,
                      cell,
                      locale: locale,
                    );
                    final rawValue = rawCell is Map ? rawCell['value'] ?? rawCell['number'] : rawCell;
                    double? numericValue;
                    if (rawValue is num && rawValue.isFinite) {
                      numericValue = rawValue.toDouble();
                    } else if (rawValue is String &&
                        (col.kind == 'number' ||
                            col.kind == 'currency' ||
                            col.kind == 'percent' ||
                            col.kind == 'bar')) {
                      numericValue = _parseNumeric(rawValue);
                    }
                    final url = rawCell is Map
                        ? _safeHttpUrl(rawCell['url'] ?? rawCell['href'])
                        : null;
                    final tone = rawCell is Map
                        ? _parseTableTone(rawCell['tone'])
                        : null;
                    return _TableCellData(
                      display: display,
                      sortKey: _parseSortKey(rawCell, display, col.kind),
                      numericValue: numericValue,
                      url: url,
                      tone: tone,
                    );
                  }(),
              ],
            );
          }(),
      ];
      final aggregates = _readTableAggregates(raw['aggregates'], parsedCols);
      return _SortableTable(
        key: ValueKey('genui_table_${boardGeneration}_${tableIndex++}'),
        title: title,
        columns: parsedCols,
        rows: parsedRows,
        aggregates: aggregates,
        omitted: omitted,
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (title.isNotEmpty) Text(title, style: Theme.of(context).textTheme.titleMedium),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns: [
            for (final col in cols)
              DataColumn(label: Text(col is Map ? first(col, ['label', 'id']) : text(col))),
          ],
          rows: [
            for (final row in visibleRows)
              DataRow(cells: [
                for (var i = 0; i < cols.length; i++)
                  DataCell(Text(cell(
                    row is List
                        ? (i < row.length ? row[i] : '')
                        : row is Map
                            ? (cols[i] is Map
                                ? (row['cells'] is Map ? (row['cells'] as Map)[(cols[i] as Map)['id']] : row[(cols[i] as Map)['id']])
                                : row[cols[i]])
                            : '',
                  ))),
              ]),
          ],
        ),
      ),
      if (omitted)
        const Text('Additional table data omitted.'),
    ]);
  }

  bool safeMessage(Object? value) {
    if (value is! String || value.length > maxText ||
        value.trim().isEmpty || value.trim().length > maxIntentLength) {
      return false;
    }
    // Refuse control and Unicode format characters, including invisible
    // prefixes that can hide commands from a visual inspection.
    for (final c in value.runes) {
      if (c <= 0x1f || (c >= 0x7f && c <= 0x9f) ||
          c == 0xad || (c >= 0x600 && c <= 0x605) || c == 0x61c ||
          c == 0x6dd || c == 0x70f || (c >= 0x890 && c <= 0x891) ||
          c == 0x8e2 || c == 0x180e || (c >= 0x200b && c <= 0x200f) ||
          (c >= 0x202a && c <= 0x202e) || (c >= 0x2060 && c <= 0x206f) ||
          c == 0xfeff || (c >= 0xfff9 && c <= 0xfffb) || c == 0x110bd ||
          c == 0x110cd || (c >= 0x13430 && c <= 0x1343f) ||
          (c >= 0x1bca0 && c <= 0x1bca3) || (c >= 0x1d173 && c <= 0x1d17a) ||
          c == 0xe0001 || (c >= 0xe0020 && c <= 0xe007f)) {
        return false;
      }
    }
    final s = value.trim();
    return !RegExp(r'^[/@!]|@\w[\w-]*:|@(?:diff|staged)\b', caseSensitive: false).hasMatch(s);
  }

  Widget source(Map raw) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final captionStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 11.5,
      color: scheme.onSurfaceVariant,
    );
    final title = text(raw['title'], 80).trim();

    // Structured list form (mirrors web/src/blocks/source/read.ts & Source.tsx).
    final rawItems = raw['items'];
    if (rawItems is List && rawItems.isNotEmpty) {
      final items = <_SourceBlockItem>[];
      for (final entry in rawItems) {
        if (items.length >= 32) break;
        if (entry is! Map) continue;
        final label = text(entry['label'], 80).trim();
        if (label.isEmpty) continue;
        final url = _safeHttpUrl(entry['url']);
        final rawKind = entry['kind'] is String
            ? (entry['kind'] as String).trim().toLowerCase()
            : '';
        final kind = _sourceBlockKinds.contains(rawKind) ? rawKind : null;
        final rawAccessed = entry['accessed'] is String
            ? (entry['accessed'] as String).trim()
            : '';
        final accessedMatch = _sourceAccessedDate.firstMatch(rawAccessed);
        final accessed = accessedMatch?.group(1);
        final note = text(entry['note'], 160).trim();
        items.add(_SourceBlockItem(
          label: label,
          url: url,
          kind: kind,
          accessed: accessed,
          note: note.isEmpty ? null : note,
        ));
      }
      if (items.isNotEmpty) {
        return Padding(
          key: const ValueKey('genui_source_block'),
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (title.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.source_outlined,
                        size: 14,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          title,
                          style: captionStyle?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              for (var i = 0; i < items.length; i++)
                _buildSourceItemRow(items[i], i, captionStyle, scheme),
            ],
          ),
        );
      }
    }

    // Single-line / legacy `sources` list form.
    final namedNames = <String>[];
    String? firstSourceUrl;
    final rawSources = raw['sources'];
    if (rawSources is List) {
      for (final entry in rawSources) {
        if (entry is Map) {
          final name = first(entry, const ['name', 'title', 'label']);
          if (name.isNotEmpty) {
            namedNames.add(text(name, 80).trim());
          }
          firstSourceUrl ??= _safeHttpUrl(entry['url']);
        } else if (entry is String && entry.trim().isNotEmpty) {
          namedNames.add(text(entry, 80).trim());
        }
      }
    }

    var body = text(raw['text'], 500).trim();
    if (body.isEmpty) body = text(raw['caption'], 500).trim();
    if (body.isEmpty && namedNames.isNotEmpty) body = namedNames.join(' · ');
    if (body.isEmpty) body = text(raw['label'], 500).trim();
    if (body.isEmpty) body = title;
    if (body.isEmpty) {
      return const SizedBox.shrink(key: ValueKey('genui_source_block'));
    }

    final url = _safeHttpUrl(raw['url']) ?? firstSourceUrl;
    final content = url != null
        ? InkWell(
            onTap: () => _openSafeTableLink(url),
            child: Text(
              body,
              style: captionStyle?.copyWith(
                decoration: TextDecoration.underline,
                decorationColor: scheme.onSurfaceVariant,
              ),
            ),
          )
        : Text(body, style: captionStyle);

    return Padding(
      key: const ValueKey('genui_source_block'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 5),
            child: Icon(
              url != null ? Icons.link : Icons.info_outline,
              size: 13.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget action(Object? raw) {
    if (raw is! Map) return const Text('Unsupported action.');
    final label = first(raw, ['label', 'text']);
    final message = raw['run'] ?? raw['ask'] ?? raw['message'];
    final enabled = label.isNotEmpty && safeMessage(message) && send != null;
    return OutlinedButton(
      onPressed: enabled ? () => send!(message as String) : null,
      child: Text(label.isEmpty ? 'Unsupported action' : label),
    );
  }

  Widget actions(Object? raw) {
    if (raw is! List) return const Text('Unsupported actions.');
    return Wrap(spacing: 8, runSpacing: 4, children: [
      for (final item in raw.take(maxItems)) action(item),
      if (raw.length > maxItems) const Text('Additional actions omitted.'),
    ]);
  }

  Widget badge(Map raw) {
    final label = _clipText(first(raw, ['text', 'label']), 40);
    if (label.isEmpty) return fallback(raw);
    final tone = _parseBadgeTone(raw['tone']);
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (tone) {
      'good' => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      'warn' => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      _ => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: const ValueKey('genui_badge_block'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
        ),
      ),
    );
  }

  Widget link(Map raw) {
    final url = _safeHttpsUrl(raw['url']) ?? _safeHttpsUrl(raw['href']);
    if (url == null) return fallback(raw);
    final explicit = _clipText(first(raw, ['text', 'label', 'title']), 80);
    final label = explicit.isNotEmpty ? explicit : _siteName(url);
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        key: const ValueKey('genui_link_block'),
        onTap: () => _openSafeTableLink(url),
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.language, size: 15, color: scheme.primary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: scheme.primary,
                        decoration: TextDecoration.underline,
                        decorationColor: scheme.primary,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget image(Map raw) {
    final url = _safeHttpsUrl(raw['url']) ??
        _safeHttpsUrl(raw['src']) ??
        _safeHttpsUrl(raw['image']);
    if (url == null) return fallback(raw);
    final caption = _clipText(first(raw, ['caption', 'alt', 'title']), 80);
    return _buildRemoteImagePlaceholder(
      context,
      key: const ValueKey('genui_image_block'),
      host: _siteName(url),
      caption: caption,
    );
  }

  Widget images(Map raw) {
    final rawList = firstList(raw, ['images', 'photos']);
    if (rawList == null) return fallback(raw);
    final items = <({String host, String caption, String source})>[];
    var totalValid = 0;
    for (final entry in rawList.take(maxItems)) {
      if (entry is! Map) continue;
      final url = _safeHttpsUrl(entry['url']) ?? _safeHttpsUrl(entry['src']);
      if (url == null) continue;
      totalValid++;
      if (items.length < 12) {
        items.add((
          host: _siteName(url),
          caption: _clipText(first(entry, ['caption', 'alt', 'title']), 120),
          source: _clipText(first(entry, ['source', 'credit']), 60),
        ));
      } else {
        break;
      }
    }
    if (items.isEmpty) return fallback(raw);
    final title = _clipText(first(raw, ['title']), 60);
    return Column(
      key: const ValueKey('genui_images_block'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in items)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: _buildRemoteImagePlaceholder(
                  context,
                  host: item.host,
                  caption: item.caption,
                  source: item.source,
                ),
              ),
          ],
        ),
        if (totalValid > 12)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Additional items omitted.'),
          ),
      ],
    );
  }

  Widget bar(Map raw) {
    final label = _clipText(first(raw, ['label', 'title']), 40);
    if (label.isEmpty || !raw.containsKey('value')) return fallback(raw);
    final rawValue = raw['value'];
    final double? value;
    if (rawValue == null) {
      value = null;
    } else {
      value = _asFiniteDouble(rawValue);
      if (value == null) return fallback(raw);
    }
    final rawMax = _asFiniteDouble(raw['max']) ??
        _asFiniteDouble(raw['goal']) ??
        _asFiniteDouble(raw['total']) ??
        100.0;
    final max = rawMax > 0 ? rawMax : 100.0;
    final unit = text(raw['unit'], 12).trim();
    final share = value == null ? 0.0 : (value / max).clamp(0.0, 1.0);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('genui_bar_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(label, style: theme.textTheme.titleSmall),
                ),
                const SizedBox(width: 8),
                Text(
                  _formatBarAmount(value, max, unit),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              height: 8,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: share,
                child: Container(
                  height: 8,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget checklist(Map raw) {
    final collected = <_ChecklistItem>[];
    final flat = firstList(raw, ['items', 'tasks', 'steps']);
    if (flat != null) {
      for (final entry in flat.take(maxItems + 1)) {
        final parsed = _parseChecklistItem(entry, null);
        if (parsed != null) {
          collected.add(parsed);
          if (collected.length > maxItems) break;
        }
      }
    }
    final rawGroups = firstList(raw, ['groups', 'sections']);
    if (rawGroups != null && collected.length <= maxItems) {
      for (final g in rawGroups.take(maxItems)) {
        if (collected.length > maxItems) break;
        if (g is! Map) continue;
        final groupLabel = _clipText(first(g, ['label', 'title', 'name']), 60);
        final groupItems = firstList(g, ['items', 'tasks']);
        if (groupItems == null) continue;
        for (final entry in groupItems.take(maxItems + 1)) {
          final parsed = _parseChecklistItem(
            entry,
            groupLabel.isEmpty ? null : groupLabel,
          );
          if (parsed != null) {
            collected.add(parsed);
            if (collected.length > maxItems) break;
          }
        }
      }
    }
    if (collected.isEmpty) return fallback(raw);

    final omitted = collected.length > maxItems;
    final items = collected.take(maxItems).toList();
    final title = _clipText(first(raw, ['title', 'label']), 80);
    final numbered = raw['numbered'] == true || raw['ordered'] == true;
    final rawDensity = text(raw['density'], 20).trim().toLowerCase();
    final compact = rawDensity == 'compact';

    var doneCount = 0;
    var blockedCount = 0;
    var skippedCount = 0;
    for (final item in items) {
      switch (item.state) {
        case 'done':
          doneCount++;
        case 'blocked':
          blockedCount++;
        case 'skipped':
          skippedCount++;
      }
    }
    final countLabel = _checklistCountText(
      doneCount,
      items.length,
      blockedCount,
      skippedCount,
    );
    final share = items.isEmpty ? 0.0 : (doneCount / items.length).clamp(0.0, 1.0);

    // Split into contiguous group segments preserving input order.
    final segments = <({String? label, List<({int index, _ChecklistItem item})> rows})>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final row = (index: i, item: item);
      if (item.group != null) {
        if (segments.isNotEmpty && segments.last.label == item.group) {
          segments.last.rows.add(row);
        } else {
          segments.add((label: item.group, rows: [row]));
        }
      } else if (segments.isNotEmpty && segments.last.label == null) {
        segments.last.rows.add(row);
      } else {
        segments.add((label: null, rows: [row]));
      }
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cardPadding = compact ? 8.0 : 12.0;
    final rowVerticalPadding = compact ? 2.0 : 6.0;

    Widget buildRow(int index, _ChecklistItem item) {
      final IconData icon;
      final Color iconColor;
      String? stateBadge;
      Color? badgeColor;
      var textStyle = theme.textTheme.bodyMedium;

      switch (item.state) {
        case 'active':
          icon = Icons.indeterminate_check_box;
          iconColor = scheme.primary;
          stateBadge = 'In progress';
          badgeColor = scheme.primary;
        case 'done':
          icon = Icons.check_box;
          iconColor = scheme.primary;
          textStyle = textStyle?.copyWith(
            color: scheme.onSurfaceVariant,
            decoration: TextDecoration.lineThrough,
          );
        case 'blocked':
          icon = Icons.error_outline;
          iconColor = scheme.error;
          stateBadge = 'Blocked';
          badgeColor = scheme.error;
        case 'skipped':
          icon = Icons.remove_circle_outline;
          iconColor = scheme.onSurfaceVariant;
          stateBadge = 'Skipped';
          badgeColor = scheme.onSurfaceVariant;
          textStyle = textStyle?.copyWith(color: scheme.onSurfaceVariant);
        default:
          icon = Icons.check_box_outline_blank;
          iconColor = scheme.onSurfaceVariant;
      }

      final subtitleParts = <String>[
        if (item.owner != null) item.owner!,
        if (item.note != null) item.note!,
        if (item.sourceIds.isNotEmpty) 'sources ${item.sourceIds.join(', ')}',
      ];

      return Padding(
        key: ValueKey('genui_checklist_row_$index'),
        padding: EdgeInsets.symmetric(vertical: rowVerticalPadding),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1, right: 8),
              child: Icon(icon, size: 18, color: iconColor),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: Text(
                          numbered ? '${index + 1}. ${item.text}' : item.text,
                          style: textStyle,
                        ),
                      ),
                      if (stateBadge != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          stateBadge,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: badgeColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (subtitleParts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        subtitleParts.join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      key: const ValueKey('genui_checklist_block'),
      child: Padding(
        key: const ValueKey('genui_checklist_padding'),
        padding: EdgeInsets.all(cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (title.isNotEmpty)
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleMedium),
                  )
                else
                  const Spacer(),
                Text(
                  countLabel,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: doneCount == items.length
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              height: 4,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: share,
                child: Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
            SizedBox(height: compact ? 4 : 8),
            for (final segment in segments) ...[
              if (segment.label != null)
                Padding(
                  padding: EdgeInsets.only(
                    top: compact ? 4 : 8,
                    bottom: compact ? 2 : 4,
                  ),
                  child: Text(
                    segment.label!,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
              for (final row in segment.rows) buildRow(row.index, row.item),
            ],
            if (omitted)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Additional items omitted.'),
              ),
          ],
        ),
      ),
    );
  }

  Widget progress(Map raw) {
    final title = _clipText(first(raw, ['title', 'label']), 60);
    if (title.isEmpty || !raw.containsKey('value') || !raw.containsKey('goal')) {
      return fallback(raw);
    }
    final rawValue = raw['value'];
    final double? value;
    if (rawValue == null) {
      value = null;
    } else {
      value = _asFiniteDouble(rawValue);
      if (value == null) return fallback(raw);
    }
    final rawGoal = raw['goal'];
    final double? goal;
    if (rawGoal == null) {
      goal = null;
    } else {
      goal = _asFiniteDouble(rawGoal);
      if (goal == null || goal <= 0) return fallback(raw);
    }

    final unit = text(raw['unit'], 12).trim();
    final shape = _parseProgressShape(raw['shape']) ?? 'line';
    final showPercent = raw['show_percent'] == true;
    final explicitTone = _parseProgressTone(raw['tone']);

    final thresholds = <_ProgressThreshold>[];
    final rawThresholds = raw['thresholds'];
    if (rawThresholds is List) {
      for (final entry in rawThresholds.take(maxItems)) {
        if (entry is! Map) continue;
        final at = _asFiniteDouble(entry['at']);
        if (at == null) continue;
        final rawLabel = entry['label'];
        String? label;
        if (rawLabel is num && rawLabel.isFinite) {
          label = _formatChartValue(rawLabel.toDouble(), unit);
        } else if (rawLabel is String && rawLabel.trim().isNotEmpty) {
          label = _clipText(rawLabel, 28);
        }
        thresholds.add(_ProgressThreshold(
          at: at,
          label: label,
          tone: _parseProgressTone(entry['tone']),
        ));
      }
      thresholds.sort((a, b) => a.at.compareTo(b.at));
      if (thresholds.length > 6) thresholds.removeRange(6, thresholds.length);
    }

    final steps = <_ProgressStep>[];
    final rawSteps = raw['steps'];
    if (thresholds.isEmpty && rawSteps is List) {
      for (final entry in rawSteps.take(maxItems)) {
        if (entry is! Map) continue;
        final at = _asFiniteDouble(entry['at']);
        final rawLabel = entry['label'];
        if (at == null || rawLabel == null) continue;
        String label;
        if (rawLabel is num && rawLabel.isFinite) {
          label = _formatChartValue(rawLabel.toDouble(), unit);
        } else {
          label = _clipText(text(rawLabel, 28), 28);
        }
        if (label.isEmpty) continue;
        steps.add(_ProgressStep(label: label, at: at));
      }
      steps.sort((a, b) => a.at.compareTo(b.at));
      if (steps.length > 6) steps.removeRange(6, steps.length);
    }

    final segments = <_ProgressSegment>[];
    final rawSegments = raw['segments'];
    if (rawSegments is List) {
      for (final entry in rawSegments.take(maxItems)) {
        if (segments.length >= 5) break;
        if (entry is! Map) continue;
        final segVal = _asFiniteDouble(entry['value']);
        if (segVal == null || segVal < 0) continue;
        final label = _clipText(text(entry['label'], 28), 28);
        segments.add(_ProgressSegment(
          value: segVal,
          label: label.isEmpty ? null : label,
          tone: _parseProgressTone(entry['tone']) ?? 'good',
        ));
      }
    }

    final isRing = shape == 'circle' || shape == 'dashboard';
    final share = isRing
        ? _progressPlace(value, goal)
        : _progressTrackShare(value, goal, steps);
    final hasKnownRatio = value != null && goal != null;
    final percent = !hasKnownRatio
        ? 0
        : ((value / goal).clamp(0.0, 1.0) * 100).round();
    final showRingPercent = showPercent && hasKnownRatio;
    final showInlinePercent =
        showPercent && !isRing && hasKnownRatio && unit != '%';
    final activeTone = _progressZoneTone(
      value,
      thresholds,
      explicitTone ?? 'good',
      goal ?? double.infinity,
    );

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Color toneColor(String t) => switch (t) {
          'warn' => scheme.tertiary,
          'bad' => scheme.error,
          _ => scheme.primary,
        };
    final activeColor = toneColor(activeTone);

    Widget trackWidget;
    if (isRing) {
      trackWidget = Center(
        child: SizedBox(
          width: 112,
          height: 112,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CustomPaint(
                size: const Size(112, 112),
                painter: _ProgressRingPainter(
                  dashboard: shape == 'dashboard',
                  share: share,
                  trackColor: scheme.surfaceContainerHighest,
                  fillColor: activeColor,
                  markColor: scheme.onSurfaceVariant,
                  marks: [
                    for (final m in thresholds) _progressPlace(m.at, goal),
                  ],
                  segments: [
                    for (final s in segments)
                      (
                        share: goal == null ? 0.0 : (s.value / goal).clamp(0.0, 1.0),
                        color: toneColor(s.tone),
                      ),
                  ],
                ),
              ),
              if (showRingPercent)
                Text(
                  '$percent%',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: activeColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
        ),
      );
    } else if (segments.isNotEmpty) {
      var used = 0.0;
      final parts = <({double width, String? label, double value, String tone})>[];
      for (final seg in segments) {
        final rawPart = goal == null ? 0.0 : (seg.value / goal).clamp(0.0, 1.0);
        final width = (used + rawPart).clamp(0.0, 1.0) - used;
        used = (used + rawPart).clamp(0.0, 1.0);
        parts.add((width: width, label: seg.label, value: seg.value, tone: seg.tone));
      }
      trackWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 10,
              color: scheme.surfaceContainerHighest,
              child: LayoutBuilder(
                builder: (context, constraints) => Row(
                  children: [
                    for (final part in parts)
                      if (part.width > 0)
                        Container(
                          width: constraints.maxWidth * part.width,
                          height: 10,
                          color: toneColor(part.tone),
                        ),
                  ],
                ),
              ),
            ),
          ),
          if (parts.any((p) => p.label != null))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 10,
                runSpacing: 4,
                children: [
                  for (final part in parts)
                    if (part.label != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: toneColor(part.tone),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${part.label} ${_formatChartValue(part.value, unit)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                ],
              ),
            ),
        ],
      );
    } else {
      trackWidget = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: 10,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(999),
            ),
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: share,
              child: Container(
                height: 10,
                decoration: BoxDecoration(
                  color: activeColor,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ),
          if (steps.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final step in steps)
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            value != null && value >= step.at
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            size: 16,
                            color: value != null && value >= step.at
                                ? activeColor
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            step.label,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            )
          else if (thresholds.any((m) => m.label != null))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final mark in thresholds)
                    if (mark.label != null)
                      Text(
                        mark.label!,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: mark.tone != null
                              ? toneColor(mark.tone!)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                ],
              ),
            ),
        ],
      );
    }

    return Card(
      key: const ValueKey('genui_progress_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.emoji_events_outlined, size: 18, color: activeColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                Text(
                  _formatProgressAmount(value, goal, unit),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (showInlinePercent) ...[
                  const SizedBox(width: 6),
                  Text(
                    '$percent%',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: activeColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            trackWidget,
          ],
        ),
      ),
    );
  }

  Widget streak(Map raw) {
    final count = _asFiniteDouble(raw['count']);
    if (count == null) return fallback(raw);
    final rawLabel = _clipText(text(raw['label'], 30), 30);
    final label = rawLabel.isEmpty ? 'Current streak' : rawLabel;
    final rawUnit = text(raw['unit'], 12).trim();
    final baseUnit = rawUnit.isEmpty ? 'days' : rawUnit;
    final displayUnit =
        (count == 1 && baseUnit.length > 1 && baseUnit.endsWith('s'))
            ? baseUnit.substring(0, baseUnit.length - 1)
            : baseUnit;

    final days = <({String label, String? date, bool done, bool today})>[];
    final rawDays = raw['days'];
    if (rawDays is List) {
      for (final entry in rawDays.take(maxItems)) {
        if (days.length >= 7) break;
        if (entry is! Map) continue;
        final dayLabel = _clipText(text(entry['label'], 4), 4);
        if (dayLabel.isEmpty) continue;
        final dayDate = _clipText(text(entry['date'], 3), 3);
        days.add((
          label: dayLabel,
          date: dayDate.isEmpty ? null : dayDate,
          done: entry['done'] == true,
          today: entry['today'] == true,
        ));
      }
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('genui_streak_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        '${_formatChartNumber(count)} $displayUnit',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.star_rounded,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ],
            ),
            if (days.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  for (final day in days)
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            day.label,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: day.today
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                              fontWeight: day.today ? FontWeight.w700 : null,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: 28,
                            height: 28,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: day.done
                                  ? scheme.primary
                                  : scheme.surfaceContainerHighest,
                              shape: BoxShape.circle,
                              border: day.today
                                  ? Border.all(color: scheme.primary, width: 2)
                                  : null,
                            ),
                            child: day.done
                                ? Icon(
                                    Icons.check,
                                    size: 16,
                                    color: scheme.onPrimary,
                                  )
                                : Text(
                                    day.date ?? '·',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget tiles(Map raw) {
    final rawItems = firstList(raw, ['items', 'tiles']);
    if (rawItems == null) return fallback(raw);
    const titleFields = ['title', 'label', 'name', 'caption', 'text'];
    const moreFields = ['subtitle', 'value', 'text', 'caption', 'note', 'description'];
    final parsed = <({String title, String? subtitle, IconData? icon, String? imageHost})>[];
    var totalValid = 0;
    for (final entry in rawItems.take(maxItems)) {
      if (entry is! Map) continue;
      String? titleKey;
      var tileTitle = '';
      for (final k in titleFields) {
        final v = _clipText(text(entry[k], 40), 40);
        if (v.isNotEmpty) {
          titleKey = k;
          tileTitle = v;
          break;
        }
      }
      if (titleKey == null) continue;
      totalValid++;
      if (parsed.length >= 8) break;
      final more = <String>[];
      for (final k in moreFields) {
        if (k == titleKey) continue;
        final v = text(entry[k], 120).trim();
        if (v.isNotEmpty) more.add(v);
      }
      final subtitle = more.isEmpty ? null : _clipText(more.join(' · '), 120);
      final imgUrl = _safeHttpsUrl(entry['image']);
      parsed.add((
        title: tileTitle,
        subtitle: subtitle,
        icon: _genuiIcon(text(entry['icon'], 30)),
        imageHost: imgUrl == null ? null : _siteName(imgUrl),
      ));
    }
    if (parsed.length < 2) return fallback(raw);

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final palette = [
      (scheme.primaryContainer, scheme.onPrimaryContainer),
      (scheme.secondaryContainer, scheme.onSecondaryContainer),
      (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      (scheme.surfaceContainerHighest, scheme.onSurface),
    ];

    return Column(
      key: const ValueKey('genui_tiles_block'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i = 0; i < parsed.length; i++)
              SizedBox(
                width: 170,
                child: Card(
                  color: palette[i % palette.length].$1,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (parsed[i].imageHost != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: _buildRemoteImagePlaceholder(
                              context,
                              host: parsed[i].imageHost!,
                            ),
                          ),
                        if (parsed[i].icon != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Icon(
                              parsed[i].icon,
                              size: 18,
                              color: palette[i % palette.length].$2,
                            ),
                          ),
                        Text(
                          parsed[i].title,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: palette[i % palette.length].$2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (parsed[i].subtitle != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            parsed[i].subtitle!,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: palette[i % palette.length].$2,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (totalValid > 8)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Additional items omitted.'),
          ),
      ],
    );
  }

  Widget upnext(Map raw) {
    final rawItems = firstList(raw, ['items', 'events']);
    if (rawItems == null) return fallback(raw);
    final items = <_UpNextItem>[];
    var totalValid = 0;
    for (final entry in rawItems.take(maxItems)) {
      if (entry is! Map) continue;
      final date = _parseIsoDate(entry['date']);
      final title = _clipText(first(entry, ['title', 'name']), 80);
      if (date == null || title.isEmpty) continue;
      totalValid++;
      if (items.length >= 12) break;
      final rawSource = text(entry['source'], 20).trim().toLowerCase();
      final source =
          rawSource == 'mail' || rawSource == 'calendar' ? rawSource : null;
      final rawState = text(entry['state'], 20).trim().toLowerCase();
      final state =
          rawState == 'overdue' || rawState == 'today' || rawState == 'soon'
              ? rawState
              : null;
      final stateText = state != null ? _clipText(text(entry['stateText'], 40), 40) : '';
      final time = _clipText(text(entry['time'], 20), 20);
      final amount = _clipText(text(entry['amount'], 20), 20);
      items.add(_UpNextItem(
        date: date,
        title: title,
        kind: _upnextKind(text(entry['kind'], 30)),
        time: time.isEmpty ? null : time,
        amount: amount.isEmpty ? null : amount,
        source: source,
        state: state,
        stateText: stateText.isEmpty ? null : stateText,
      ));
    }
    if (items.isEmpty) return fallback(raw);

    final heading = _clipText(text(raw['title'], 60), 60);
    final compact = raw['compact'] == true;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      key: const ValueKey('genui_upnext_block'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (heading.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(heading, style: theme.textTheme.titleMedium),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in items)
              SizedBox(
                width: compact ? 156 : 184,
                child: Card(
                  child: Padding(
                    padding: EdgeInsets.all(compact ? 10 : 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      DateFormat.E().format(item.date),
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (item.source != null) ...[
                                      const SizedBox(width: 4),
                                      Icon(
                                        item.source == 'mail'
                                            ? Icons.mail_outline
                                            : Icons.calendar_today_outlined,
                                        size: 12,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ],
                                  ],
                                ),
                                Text(
                                  '${item.date.day}',
                                  style: theme.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            Container(
                              width: compact ? 32 : 38,
                              height: compact ? 32 : 38,
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                _upnextKindIcon(item.kind),
                                size: compact ? 18 : 20,
                                color: scheme.onSecondaryContainer,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          item.title,
                          style: theme.textTheme.titleSmall,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (item.state != null && item.stateText != null) ...[
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: switch (item.state) {
                                'overdue' => scheme.errorContainer,
                                'today' => scheme.primaryContainer,
                                _ => scheme.tertiaryContainer,
                              },
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              item.stateText!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: switch (item.state) {
                                  'overdue' => scheme.onErrorContainer,
                                  'today' => scheme.onPrimaryContainer,
                                  _ => scheme.onTertiaryContainer,
                                },
                              ),
                            ),
                          ),
                        ],
                        if (item.time != null || item.amount != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            item.time ?? item.amount!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (totalValid > 12)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Additional items omitted.'),
          ),
      ],
    );
  }

  Widget weather(Map raw) {
    final temp = _asFiniteDouble(raw['temp']);
    final place = _clipText(first(raw, ['place', 'city']), 80);
    if (temp == null || place.isEmpty) return fallback(raw);
    double? high;
    if (raw.containsKey('high') && raw['high'] != null) {
      high = _asFiniteDouble(raw['high']);
      if (high == null) return fallback(raw);
    }
    double? low;
    if (raw.containsKey('low') && raw['low'] != null) {
      low = _asFiniteDouble(raw['low']);
      if (low == null) return fallback(raw);
    }
    final condition = _clipText(first(raw, ['condition', 'sky']), 40);
    final where = condition.isNotEmpty ? '$condition in $place' : place;
    final rangeParts = <String>[
      if (high != null) 'High ${high.round()}°',
      if (low != null) '${low.round()}° tonight',
    ];
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('genui_weather_block'),
      color: scheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              _weatherIcon(condition),
              size: 28,
              color: scheme.primary,
            ),
            const SizedBox(width: 10),
            Text(
              '${temp.round()}°',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(where, style: theme.textTheme.titleMedium),
                  if (rangeParts.isNotEmpty)
                    Text(
                      rangeParts.join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget timeline(Map raw) {
    final rawGroups = <Map>[];
    var truncated = false;
    if (raw['groups'] is List) {
      final list = raw['groups'] as List;
      if (list.length > maxItems) truncated = true;
      for (final g in list.take(maxItems)) {
        if (g is Map) rawGroups.add(g);
      }
    } else {
      final flat = firstList(raw, ['events', 'items', 'steps', 'stops']);
      if (flat != null) {
        rawGroups.add({'label': '', 'items': flat});
      }
    }
    if (rawGroups.isEmpty) return fallback(raw);

    final groups = <({String label, List<_TimelineStop> items})>[];
    for (final g in rawGroups) {
      final stopList = firstList(g, ['items', 'events', 'stops', 'steps']);
      if (stopList == null) continue;
      final stops = <_TimelineStop>[];
      var validStops = 0;
      for (final entry in stopList.take(maxItems)) {
        if (entry is! Map) continue;
        var stopTitle = _clipText(
          first(entry, ['title', 'name', 'label', 'activity', 'event']),
          80,
        );
        var time = text(entry['time'], 60).trim();
        if (stopTitle.isEmpty && time.length > 12) {
          stopTitle = _clipText(time, 80);
          time = '';
        }
        if (stopTitle.isEmpty) continue;
        validStops++;
        if (stops.length >= 12) break;
        final place = _clipText(first(entry, ['place', 'location']), 60);
        final note = _clipText(
          first(entry, ['note', 'text', 'description', 'detail']),
          160,
        );
        stops.add(_TimelineStop(
          time: time.isEmpty ? null : _clipText(time, 12),
          title: stopTitle,
          place: place.isEmpty ? null : place,
          note: note.isEmpty ? null : note,
          icon: _genuiIcon(text(entry['icon'], 30)),
        ));
      }
      if (validStops > 12) truncated = true;
      if (stops.isEmpty) continue;
      if (groups.length < 14) {
        groups.add((
          label: _clipText(text(g['label'], 50), 50),
          items: stops,
        ));
      } else {
        truncated = true;
        break;
      }
    }
    if (groups.isEmpty) return fallback(raw);

    final title = _clipText(text(raw['title'], 60), 60);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      key: const ValueKey('genui_timeline_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(title, style: theme.textTheme.titleMedium),
              ),
            for (final group in groups) ...[
              if (group.label.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        group.label,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              for (var i = 0; i < group.items.length; i++)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: i == group.items.length - 1 ? 6 : 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(
                          group.items[i].time ?? '',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 3, right: 10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 14,
                              height: 14,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: scheme.primary,
                                  width: 2,
                                ),
                              ),
                              child: group.items[i].icon != null
                                  ? Icon(
                                      group.items[i].icon,
                                      size: 9,
                                      color: scheme.primary,
                                    )
                                  : null,
                            ),
                            if (i < group.items.length - 1)
                              Container(
                                width: 2,
                                height: 22,
                                color: scheme.outlineVariant,
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              group.items[i].title,
                              style: theme.textTheme.titleSmall,
                            ),
                            if (group.items[i].place != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.place_outlined,
                                      size: 13,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 3),
                                    Flexible(
                                      child: Text(
                                        group.items[i].place!,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (group.items[i].note != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  group.items[i].note!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (truncated) const Text('Additional items omitted.'),
          ],
        ),
      ),
    );
  }

  Widget steps(Map raw) {
    final rawItems = firstList(raw, ['items', 'steps']);
    if (rawItems == null) return fallback(raw);
    final items = <({String title, String? body, List<String> changes, String? imageHost})>[];
    var totalValid = 0;
    for (final entry in rawItems.take(maxItems)) {
      if (entry is! Map) continue;
      final stepTitle = _clipText(first(entry, ['title', 'label']), 80);
      if (stepTitle.isEmpty) continue;
      totalValid++;
      if (items.length >= 12) break;
      final body = _clipText(
        first(entry, ['text', 'body', 'description']),
        600,
      );
      final changes = <String>[];
      final holds = entry['holds'];
      if (holds is Map) {
        var heldNodes = 0;
        for (final kv in holds.entries.take(maxItems)) {
          if (heldNodes >= 10) break;
          final nodeName = _clipText(text(kv.key, 24), 24);
          if (nodeName.isEmpty || kv.value is! List) continue;
          final chipTexts = <String>[];
          for (final chip in (kv.value as List).take(10)) {
            final chipText = chip is Map
                ? _clipText(text(chip['text'], 16), 16)
                : _clipText(text(chip, 16), 16);
            if (chipText.isNotEmpty) chipTexts.add(chipText);
          }
          if (chipTexts.isNotEmpty) {
            changes.add('$nodeName: ${chipTexts.join(', ')}');
            heldNodes++;
          }
        }
      }
      final tick = entry['tick'];
      if (tick is int && tick >= 1 && tick <= 20) {
        changes.add('Repeats $tick more ${tick == 1 ? 'time' : 'times'}');
      }
      final imgUrl = _safeHttpsUrl(entry['image']);
      items.add((
        title: stepTitle,
        body: body.isEmpty ? null : body,
        changes: changes,
        imageHost: imgUrl == null ? null : _siteName(imgUrl),
      ));
    }
    if (items.length < 2) return fallback(raw);

    final title = _clipText(text(raw['title'], 80), 80);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      key: const ValueKey('genui_steps_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (title.isNotEmpty)
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleMedium),
                  )
                else
                  const Spacer(),
                Text(
                  '${items.length} steps',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < items.length; i++)
              Padding(
                padding: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '${i + 1}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            items[i].title,
                            style: theme.textTheme.titleSmall,
                          ),
                          if (items[i].body != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: prose(items[i].body),
                            ),
                          if (items[i].imageHost != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: _buildRemoteImagePlaceholder(
                                context,
                                host: items[i].imageHost!,
                              ),
                            ),
                          for (final change in items[i].changes)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                change,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (totalValid > 12)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Additional items omitted.'),
              ),
          ],
        ),
      ),
    );
  }

  Widget layers(Map raw) {
    final rawLayers = firstList(raw, ['layers', 'levels']);
    if (rawLayers == null) return fallback(raw);
    const validTones = {'blue', 'amber', 'green', 'violet', 'accent', 'grey'};
    final items = <({String label, String tone, String? note})>[];
    var totalValid = 0;
    for (final entry in rawLayers.take(maxItems)) {
      if (entry is! Map) continue;
      final label = _clipText(first(entry, ['label', 'title', 'name']), 24);
      if (label.isEmpty) continue;
      totalValid++;
      if (items.length >= 12) break;
      final rawTone = text(entry['tone'], 20).trim().toLowerCase();
      final tone = validTones.contains(rawTone) ? rawTone : 'blue';
      final note = _clipText(
        first(entry, ['note', 'text', 'description']),
        280,
      );
      items.add((label: label, tone: tone, note: note.isEmpty ? null : note));
    }
    if (items.length < 2) return fallback(raw);

    final title = _clipText(text(raw['title'], 80), 80);
    final caption = _clipText(text(raw['caption'], 200), 200);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    (Color bg, Color fg, Color accent) slabColors(String tone) => switch (tone) {
          'amber' => (
              scheme.tertiaryContainer,
              scheme.onTertiaryContainer,
              scheme.tertiary,
            ),
          'green' => (
              scheme.secondaryContainer,
              scheme.onSecondaryContainer,
              scheme.secondary,
            ),
          'grey' => (
              scheme.surfaceContainerHighest,
              scheme.onSurface,
              scheme.outline,
            ),
          'violet' => (
              scheme.primaryContainer,
              scheme.onPrimaryContainer,
              scheme.secondary,
            ),
          _ => (
              scheme.primaryContainer,
              scheme.onPrimaryContainer,
              scheme.primary,
            ),
        };

    return Card(
      key: const ValueKey('genui_layers_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(title, style: theme.textTheme.titleMedium),
              ),
            if (caption.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  caption,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            for (var i = 0; i < items.length; i++) ...[
              () {
                final (bg, fg, accent) = slabColors(items[i].tone);
                return Container(
                  margin: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border(left: BorderSide(color: accent, width: 4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${i + 1}. ${items[i].label}',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (items[i].note != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            items[i].note!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: fg,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              }(),
            ],
            if (totalValid > 12)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Additional items omitted.'),
              ),
          ],
        ),
      ),
    );
  }

  Widget heatmap(Map raw) {
    final rawRows = raw['rows'];
    final rawCols = raw['cols'];
    final rawValues = raw['values'];
    if (rawRows is! List ||
        rawCols is! List ||
        rawValues is! List ||
        rawRows.isEmpty ||
        rawCols.isEmpty ||
        rawValues.isEmpty) {
      return fallback(raw);
    }

    final colEntries = <({int index, String label})>[];
    var colOverflow = rawCols.length > maxItems;
    for (var j = 0; j < rawCols.length && j < maxItems; j++) {
      final label = _clipText(text(rawCols[j], 24), 24);
      if (label.isEmpty) continue;
      if (colEntries.length < 12) {
        colEntries.add((index: j, label: label));
      } else {
        colOverflow = true;
        break;
      }
    }
    if (colEntries.isEmpty) return fallback(raw);

    final keptCols = [for (final c in colEntries) c.label];
    final maxColIndex = colEntries.last.index;
    final rows = <String>[];
    final values = <List<double?>>[];
    var numericCount = 0;
    var rowOverflow = rawRows.length > maxItems;
    for (var i = 0; i < rawRows.length && i < rawValues.length && i < maxItems; i++) {
      final label = _clipText(text(rawRows[i], 24), 24);
      if (label.isEmpty) continue;
      final rowRaw = rawValues[i];
      if (rowRaw is! List || rowRaw.length <= maxColIndex) continue;
      if (rows.length >= 12) {
        rowOverflow = true;
        break;
      }
      final parsedRow = <double?>[];
      for (final col in colEntries) {
        final v = _asFiniteDouble(rowRaw[col.index]);
        if (v != null) numericCount++;
        parsedRow.add(v);
      }
      rows.add(label);
      values.add(parsedRow);
    }
    if (rows.isEmpty || numericCount == 0) return fallback(raw);

    var low = double.infinity;
    var high = double.negativeInfinity;
    var anyNegative = false;
    for (final row in values) {
      for (final v in row) {
        if (v == null) continue;
        if (v < low) low = v;
        if (v > high) high = v;
        if (v < 0) anyNegative = true;
      }
    }
    final rawScale = text(raw['scale'], 20).trim().toLowerCase();
    final diverging = rawScale == 'diverging' ||
        (rawScale != 'sequential' && anyNegative);
    final title = _clipText(text(raw['title'], 80), 80);
    final unit = text(raw['unit'], 12).trim();

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    Color cellBg(double? v) {
      if (v == null) return scheme.surfaceContainerHighest;
      final Color base;
      final double share;
      if (diverging) {
        final biggest = math.max(low.abs(), high.abs());
        base = v < 0 ? scheme.error : scheme.secondary;
        share = biggest == 0 ? 0.0 : (v.abs() / biggest).clamp(0.0, 1.0);
      } else {
        final span = high - low;
        base = scheme.primary;
        share = span == 0 ? 1.0 : ((v - low) / span).clamp(0.0, 1.0);
      }
      final alpha = 0.10 + 0.45 * share;
      return base.withValues(alpha: alpha);
    }

    final truncated = colOverflow || rowOverflow;

    return Card(
      key: const ValueKey('genui_heatmap_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(title, style: theme.textTheme.titleMedium),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Table(
                defaultColumnWidth: const IntrinsicColumnWidth(),
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(
                    children: [
                      const SizedBox(width: 8),
                      for (final col in keptCols)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          child: Text(
                            col,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                  for (var r = 0; r < rows.length; r++)
                    TableRow(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 8, top: 3, bottom: 3),
                          child: Text(
                            rows[r],
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        for (var c = 0; c < keptCols.length; c++)
                          Padding(
                            padding: const EdgeInsets.all(2),
                            child: Container(
                              constraints: const BoxConstraints(minWidth: 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 6,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: cellBg(values[r][c]),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                _formatHeatmapCell(values[r][c], unit),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurface,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            if (truncated)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Additional items omitted.'),
              ),
          ],
        ),
      ),
    );
  }

  Widget flip(Map raw) {
    final rawCards = firstList(raw, ['cards']);
    if (rawCards == null) return fallback(raw);
    final cards = <_FlipCardData>[];
    var totalValid = 0;
    for (final entry in rawCards.take(maxItems)) {
      if (entry is! Map) continue;
      final front = _clipText(first(entry, ['front', 'question']), 140);
      final back = _clipText(first(entry, ['back', 'answer']), 260);
      if (front.isEmpty || back.isEmpty) continue;
      totalValid++;
      if (cards.length < 12) {
        final imgUrl = _safeHttpsUrl(entry['image']);
        cards.add(_FlipCardData(
          front: front,
          back: back,
          imageHost: imgUrl == null ? null : _siteName(imgUrl),
        ));
      } else {
        break;
      }
    }
    if (cards.isEmpty) return fallback(raw);
    final title = _clipText(text(raw['title'], 60), 60);
    return _FlipBlock(
      key: ValueKey('genui_flip_${boardGeneration}_${flipIndex++}'),
      title: title,
      cards: cards,
      omitted: totalValid > 12,
    );
  }

  Widget calendar(Map raw) {
    final date = _parseIsoDate(raw['date'] ?? raw['day']);
    if (date == null) return fallback(raw);

    final rawEvents = raw['events'] ?? raw['items'];
    if (rawEvents != null && rawEvents is! List) return fallback(raw);
    final events = <_CalendarEvent>[];
    var eventsOmitted = false;
    if (rawEvents is List) {
      if (rawEvents.length > maxItems) eventsOmitted = true;
      for (final entry in rawEvents.take(maxItems)) {
        if (entry is! Map) continue;
        final title = _clipText(first(entry, ['title', 'name']), 80);
        final start = _parseHhmm(entry['start'] ?? entry['time']);
        if (title.isEmpty || start == null) continue;
        final end = _parseHhmm(entry['end']);
        final place = _clipText(first(entry, ['place', 'location']), 60);
        events.add(_CalendarEvent(
          title: title,
          start: start,
          end: end,
          place: place.isEmpty ? null : place,
        ));
      }
      events.sort((a, b) => a.start.compareTo(b.start));
      if (events.length > 12) {
        eventsOmitted = true;
        events.removeRange(12, events.length);
      }
    }

    final rawWeek = raw['week'];
    if (rawWeek != null && rawWeek is! List) return fallback(raw);
    final week = <({DateTime date, int count})>[];
    if (rawWeek is List) {
      for (final entry in rawWeek.take(maxItems)) {
        if (week.length >= 7) break;
        if (entry is! Map) continue;
        final wd = _parseIsoDate(entry['date']);
        if (wd == null) continue;
        final rawCount = _asFiniteDouble(entry['count']) ?? 0;
        week.add((date: wd, count: math.max(0, rawCount.round())));
      }
    }

    final title = _clipText(text(raw['title'], 60), 60);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dateKey = _isoDateKey(date);

    return Card(
      key: const ValueKey('genui_calendar_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 72,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        DateFormat.E().format(date),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      Text(
                        '${date.day}',
                        style: theme.textTheme.headlineMedium?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        DateFormat.MMM().format(date),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title.isNotEmpty
                            ? title
                            : DateFormat.yMMMM().format(date),
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      if (events.isEmpty)
                        Text(
                          'Nothing planned',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      else
                        for (final event in events)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: event.end != null ? 84 : 48,
                                  child: Text(
                                    event.end != null
                                        ? '${event.start}–${event.end}'
                                        : event.start,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.primary,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        event.title,
                                        style: theme.textTheme.bodyMedium,
                                      ),
                                      if (event.place != null)
                                        Text(
                                          event.place!,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                    ],
                  ),
                ),
              ],
            ),
            if (week.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  for (final wd in week)
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        decoration: BoxDecoration(
                          color: _isoDateKey(wd.date) == dateKey
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              DateFormat.E().format(wd.date).substring(0, 1),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _isoDateKey(wd.date) == dateKey
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              '${wd.date.day}',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: _isoDateKey(wd.date) == dateKey
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Container(
                              width: 5,
                              height: 5,
                              decoration: BoxDecoration(
                                color: wd.count > 0
                                    ? (_isoDateKey(wd.date) == dateKey
                                        ? scheme.onPrimaryContainer
                                        : scheme.primary)
                                    : Colors.transparent,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (eventsOmitted)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Additional items omitted.'),
              ),
          ],
        ),
      ),
    );
  }

  Widget fallback(Map raw) {
    hasUnsupported = true;
    final kind = text(raw['type'], 80);
    final description = first(raw, ['title', 'label', 'text', 'caption']);
    return Text('Unsupported block${kind.isEmpty ? '' : ': $kind'}${description.isEmpty ? '' : ' — $description'}');
  }

  // --- Static renderers for flow, calculator, simulate, form and include ---

  double? _evalFormula(String formula, Map<String, double> names) {
    // Arithmetic only: numbers (with exponent), names, + - * / ^ ( ).
    // Helpers or unknown names return null (shown as '–'), matching the
    // web renderer's unreadable-formula behaviour.
    const maxNesting = 30;
    final tokens = <String>[];
    var i = 0;
    while (i < formula.length) {
      final c = formula[i];
      if (c == ' ' || c == '\t' || c == '\n') {
        i++;
        continue;
      }
      if ('0123456789.'.contains(c)) {
        var j = i;
        while (j < formula.length && '0123456789.'.contains(formula[j])) { j++; }
        if (j < formula.length && (formula[j] == 'e' || formula[j] == 'E')) {
          var k = j + 1;
          if (k < formula.length && (formula[k] == '+' || formula[k] == '-')) k++;
          if (k < formula.length && '0123456789'.contains(formula[k])) {
            while (k < formula.length && '0123456789'.contains(formula[k])) { k++; }
            j = k;
          }
        }
        tokens.add(formula.substring(i, j));
        i = j;
        continue;
      }
      if (RegExp(r'[A-Za-z_]').hasMatch(c)) {
        var j = i;
        while (j < formula.length && RegExp(r'[A-Za-z0-9_]').hasMatch(formula[j])) { j++; }
        tokens.add(formula.substring(i, j));
        i = j;
        continue;
      }
      if ('+-*/^(),'.contains(c)) {
        tokens.add(c);
        i++;
        continue;
      }
      return null;
    }
    if (tokens.isEmpty) return null;
    var pos = 0;
    String? peek() => pos < tokens.length ? tokens[pos] : null;
    late double? Function(int) expr;
    late double? Function(int) term;
    late double? Function(int) unary;
    late double? Function(int) atom;
    expr = (depth) {
      if (depth > maxNesting) return null;
      var v = term(depth);
      if (v == null) return null;
      while (peek() == '+' || peek() == '-') {
        final op = tokens[pos++];
        final rhs = term(depth);
        if (rhs == null) return null;
        v = op == '+' ? v! + rhs : v! - rhs;
      }
      return v;
    };
    term = (depth) {
      var v = unary(depth);
      if (v == null) return null;
      while (peek() == '*' || peek() == '/') {
        final op = tokens[pos++];
        final rhs = unary(depth);
        if (rhs == null) return null;
        if (op == '/') {
          if (rhs == 0) return null;
          v = v! / rhs;
        } else {
          v = v! * rhs;
        }
      }
      return v;
    };
    unary = (depth) {
      if (depth > maxNesting) return null;
      if (peek() == '+' || peek() == '-') {
        final neg = tokens[pos++] == '-';
        final v = unary(depth + 1);
        return v == null ? null : (neg ? -v : v);
      }
      final base = atom(depth);
      if (base == null) return null;
      if (peek() == '^') {
        pos++;
        final exp = unary(depth + 1);
        if (exp == null) return null;
        try {
          final r = math.pow(base, exp).toDouble();
          return r.isFinite ? r : null;
        } catch (_) {
          return null;
        }
      }
      return base;
    };
    atom = (depth) {
      if (depth > maxNesting || peek() == null) return null;
      final t = tokens[pos++];
      if (t == '(') {
        final v = expr(depth + 1);
        if (v == null || peek() != ')') return null;
        pos++;
        return v;
      }
      if (RegExp(r'^[0-9.]').hasMatch(t)) {
        final v = double.tryParse(t);
        return (v != null && v.isFinite) ? v : null;
      }
      if (RegExp(r'^[A-Za-z_]').hasMatch(t)) return names[t];
      return null;
    };

    final result = expr(0);
    if (result == null || pos != tokens.length || !result.isFinite) return null;
    return result;
  }

  ({String id, String label, double value, double min, double max, String unit})? _sliderSpec(
    Map item,
    List<String> idKeys,
    List<String> labelKeys, {
    required bool doubleMaxFromValue,
  }) {
    final id = first(item, idKeys).trim();
    if (id.isEmpty) return null;
    final given = _asFiniteDouble(item['value']) ?? _asFiniteDouble(item['default']);
    final min = _asFiniteDouble(item['min']) ?? 0.0;
    var max = _asFiniteDouble(item['max']);
    max ??= (doubleMaxFromValue && given != null && given > 0) ? given * 2 : 100.0;
    if (!max.isFinite || !(max > min) || !(max - min).isFinite) return null;
    final rawValue = given ?? min;
    final clamped = rawValue.clamp(min, max).toDouble();
    if (!clamped.isFinite || !(clamped - min).isFinite) return null;
    final label = _clipText(first(item, labelKeys), 40);
    return (
      id: id,
      label: label.isEmpty ? _clipText(id, 40) : label,
      value: clamped,
      min: min,
      max: max,
      unit: text(item['unit'], 20).trim(),
    );
  }

  Widget _disabledSlider(
      ({String id, String label, double value, double min, double max, String unit}) spec) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text(spec.label)),
        Text(_formatChartValue(spec.value, spec.unit),
            style: TextStyle(color: scheme.onSurfaceVariant)),
      ]),
      Slider(value: spec.value, min: spec.min, max: spec.max, onChanged: null),
    ]);
  }

  Widget flow(Map raw) {
    final nodes = raw['nodes'];
    if (nodes is! List || nodes.length < 2 || nodes.length > 10) return fallback(raw);
    final parsed = <({String id, String label, String note, List<({String text, bool accent})> chips})>[];
    for (final n in nodes) {
      if (n is! Map) return fallback(raw);
      final label = _clipText(first(n, ['label']), 40);
      if (label.isEmpty) return fallback(raw);
      final chips = <({String text, bool accent})>[];
      final holds = n['holds'];
      if (holds is List) {
        for (final h in holds.take(10)) {
          final chipText = h is Map
              ? _clipText(text(h['text'], 16), 16)
              : _clipText(text(h, 16), 16);
          if (chipText.isEmpty) continue;
          final isAccent = h is Map &&
              text(h['tone'], 20).trim().toLowerCase() == 'accent';
          chips.add((text: chipText, accent: isAccent));
        }
      }
      parsed.add((
        id: text(n['id'], 24).trim(),
        label: label,
        note: _clipText(text(n['note'], 280), 280),
        chips: chips,
      ));
    }
    final direction = text(raw['direction'], 20).trim().toLowerCase();
    final down = direction == 'down';
    final groups = raw['groups'];
    final groupStartAt = <int, ({String label, int? count})>{};
    if (groups is List) {
      final taken = <int>{};
      for (final g in groups.take(3)) {
        if (g is! Map) continue;
        final groupLabel = _clipText(first(g, ['label']), 40);
        final rawGroupNodes = g['nodes'];
        if (groupLabel.isEmpty || rawGroupNodes is! List || rawGroupNodes.isEmpty) {
          continue;
        }
        final groupIds = rawGroupNodes.take(10).toList();
        if (groupIds.length != rawGroupNodes.length) continue;
        final spots = <int>[];
        var validRun = true;
        for (final rawNodeId in groupIds) {
          if (rawNodeId is! String || rawNodeId.isEmpty) {
            validRun = false;
            break;
          }
          final idx = parsed.indexWhere((p) => p.id.isNotEmpty && p.id == rawNodeId);
          if (idx < 0) {
            validRun = false;
            break;
          }
          spots.add(idx);
        }
        if (!validRun || spots.isEmpty) continue;
        final start = spots.first;
        for (var k = 0; k < spots.length; k++) {
          if (spots[k] != start + k || taken.contains(spots[k])) {
            validRun = false;
            break;
          }
        }
        if (!validRun) continue;
        taken.addAll(spots);
        final rawCount = g['count'];
        final int? count =
            (rawCount is int && rawCount >= 2 && rawCount <= 100) ? rawCount : null;
        groupStartAt[start] = (label: groupLabel, count: count);
      }
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget nodeBox(({String id, String label, String note, List<({String text, bool accent})> chips}) n) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          constraints: const BoxConstraints(minWidth: 80, maxWidth: 220),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(n.label, textAlign: TextAlign.center),
            if (n.chips.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final chip in n.chips)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: chip.accent
                            ? scheme.primaryContainer
                            : scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        chip.text,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: chip.accent
                              ? scheme.onPrimaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ]),
        ),
        if (n.note.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                n.note,
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ]);
    }

    final children = <Widget>[];
    for (var idx = 0; idx < parsed.length; idx++) {
      final group = groupStartAt[idx];
      if (group != null) {
        children.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            'Group: ${group.label}${group.count != null ? ' (repeated ${group.count} times)' : ''}',
            style: theme.textTheme.titleSmall,
          ),
        ));
      }
      children.add(nodeBox(parsed[idx]));
      if (idx < parsed.length - 1) {
        children.add(Icon(
          down ? Icons.arrow_downward : Icons.arrow_forward,
          color: scheme.onSurfaceVariant,
        ));
      }
    }
    final title = _clipText(first(raw, ['title']), 80);
    return Card(
      key: const ValueKey('genui_flow_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(title, style: theme.textTheme.titleMedium),
              ),
            if (down)
              Column(children: children)
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: children),
              ),
          ],
        ),
      ),
    );
  }

  Widget calculator(Map raw) {
    final inputs = firstList(raw, ['inputs', 'sliders']);
    if (inputs == null || inputs.isEmpty || inputs.length > 6) return fallback(raw);
    final specs = <({String id, String label, double value, double min, double max, String unit})>[];
    final values = <String, double>{};
    final seenIds = <String>{};
    for (final item in inputs) {
      if (item is! Map) return fallback(raw);
      final spec = _sliderSpec(
        item,
        ['id', 'name', 'key'],
        ['label', 'title'],
        doubleMaxFromValue: true,
      );
      if (spec == null || !_isValidFormulaId(spec.id) || !seenIds.add(spec.id)) {
        return fallback(raw);
      }
      specs.add(spec);
      values[spec.id] = spec.value;
    }
    final outputs = firstList(raw, ['outputs', 'results']);
    final outputWidgets = <Widget>[];
    if (outputs != null) {
      for (final o in outputs.take(6)) {
        if (o is! Map) continue;
        final label = _clipText(first(o, ['label', 'title']), 40);
        final formula = text(o['formula'] ?? o['expr'] ?? o['value'], 300);
        if (label.isEmpty || formula.isEmpty) continue;
        final result = _evalFormula(formula, values);
        final unit = text(o['unit'], 20).trim();
        outputWidgets.add(Text(
          '$label: ${result == null ? '–' : _formatChartValue(result, unit)}',
        ));
      }
    }
    final title = _clipText(first(raw, ['title']), 80);
    return Card(
      key: const ValueKey('genui_calculator_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(title, style: Theme.of(context).textTheme.titleMedium),
              ),
            for (final spec in specs) _disabledSlider(spec),
            if (outputWidgets.isNotEmpty) ...[
              const SizedBox(height: 8),
              ...outputWidgets,
            ],
          ],
        ),
      ),
    );
  }

  Widget simulate(Map raw) {
    final t = raw['t'];
    if (t is! Map) return fallback(raw);
    final tName = text(t['name'], 40).trim();
    final to = _asFiniteDouble(t['to']);
    final step = _asFiniteDouble(t['step']) ?? 1.0;
    if (!_isValidFormulaId(tName) ||
        to == null ||
        to <= 0 ||
        step <= 0 ||
        to / step > 1000) {
      return fallback(raw);
    }
    final view = raw['view'];
    if (view is! Map) return fallback(raw);
    final piles = firstList(view, ['piles', 'series']);
    if (piles == null || piles.isEmpty || piles.length > 3) return fallback(raw);
    final pileSpecs = <({String name, String formula})>[];
    for (final p in piles) {
      if (p is! Map) return fallback(raw);
      final name = _clipText(first(p, ['name']), 40);
      final formula = text(p['formula'], 300);
      if (name.isEmpty || formula.isEmpty) return fallback(raw);
      pileSpecs.add((name: name, formula: formula));
    }
    final seenNames = <String>{tName};
    final values = <String, double>{};
    if (raw.containsKey('values') && raw['values'] != null) {
      final rawValues = raw['values'];
      if (rawValues is! Map || rawValues.length > 8) return fallback(raw);
      for (final e in rawValues.entries) {
        final v = _asFiniteDouble(e.value);
        if (e.key is! String ||
            !_isValidFormulaId(e.key as String) ||
            v == null ||
            !seenNames.add(e.key as String)) {
          return fallback(raw);
        }
        values[e.key as String] = v;
      }
    }
    final inputWidgets = <Widget>[];
    if (raw.containsKey('inputs') && raw['inputs'] != null) {
      final inputs = raw['inputs'];
      if (inputs is! List || inputs.length > 4) return fallback(raw);
      for (final item in inputs) {
        if (item is! Map) return fallback(raw);
        final spec = _sliderSpec(
          item,
          ['name', 'id'],
          ['label', 'title'],
          doubleMaxFromValue: true,
        );
        if (spec == null || !_isValidFormulaId(spec.id) || !seenNames.add(spec.id)) {
          return fallback(raw);
        }
        inputWidgets.add(_disabledSlider(spec));
        values[spec.id] = spec.value;
      }
    }
    final unit = text(raw['unit'], 12).trim();
    final pileWidgets = <Widget>[];
    for (final p in pileSpecs) {
      final startResult = _evalFormula(p.formula, {...values, tName: 0.0});
      final endResult = _evalFormula(p.formula, {...values, tName: to});
      final startText = startResult == null ? '–' : _formatChartValue(startResult, unit);
      final endText = endResult == null ? '–' : _formatChartValue(endResult, unit);
      pileWidgets.add(Text('${p.name}: $startText → $endText'));
    }
    final title = _clipText(first(raw, ['title']), 80);
    final tUnit = text(t['unit'], 12).trim();
    return Card(
      key: const ValueKey('genui_simulate_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(title, style: Theme.of(context).textTheme.titleMedium),
              ),
            Text('Time: $tName 0 to ${_formatChartNumber(to)}${tUnit.isEmpty ? '' : ' $tUnit'}'),
            ...inputWidgets,
            if (pileWidgets.isNotEmpty) ...[
              const SizedBox(height: 8),
              ...pileWidgets,
            ],
          ],
        ),
      ),
    );
  }

  Widget form(Map raw) {
    final fields = raw['fields'];
    if (fields is! List || fields.isEmpty || fields.length > 12) return fallback(raw);
    const kinds = {'select', 'radio', 'checkbox', 'slider', 'text'};
    final widgets = <Widget>[];
    final seenIds = <String>{};
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    for (final f in fields) {
      if (f is! Map) return fallback(raw);
      final rawId = f['id'];
      if (rawId is! String ||
          !_formFieldIdPattern.hasMatch(rawId) ||
          _formReservedIds.contains(rawId) ||
          !seenIds.add(rawId)) {
        return fallback(raw);
      }
      final kind = text(f['kind'], 20);
      if (!kinds.contains(kind)) return fallback(raw);
      final label = _clipText(first(f, ['label', 'title', 'id']), 100);
      if (kind == 'slider') {
        final spec = _sliderSpec(
          f,
          ['id'],
          ['label', 'title'],
          doubleMaxFromValue: false,
        );
        if (spec == null) return fallback(raw);
        widgets.add(_disabledSlider(spec));
        continue;
      }
      if (kind == 'select' || kind == 'radio' || kind == 'checkbox') {
        final options = f['options'];
        if (options is! List || options.isEmpty) return fallback(raw);
        final parsedOptions = <({String value, String label})>[];
        for (final o in options.take(maxItems)) {
          if (parsedOptions.length >= 12) break;
          final String optValue;
          final String optLabel;
          if (o is Map) {
            optValue = _clipText(first(o, ['value', 'id', 'label']), 80);
            optLabel = _clipText(first(o, ['label', 'name', 'value']), 80);
          } else {
            optValue = optLabel = _clipText(text(o, 80), 80);
          }
          if (optLabel.isEmpty) continue;
          parsedOptions.add((value: optValue.isEmpty ? optLabel : optValue, label: optLabel));
        }
        if (parsedOptions.isEmpty) return fallback(raw);
        String resolveLabel(String v) {
          for (final opt in parsedOptions) {
            if (opt.value == v) return opt.label;
          }
          return v;
        }
        final String chosenDisplay;
        if (kind == 'checkbox') {
          final rawVal = f['value'];
          final selected = <String>[];
          if (rawVal is List) {
            for (final item in rawVal.take(12)) {
              final s = _clipText(text(item, 60), 60);
              if (s.isNotEmpty) selected.add(resolveLabel(s));
            }
          } else if (rawVal != null) {
            final s = _clipText(text(rawVal, 60), 60);
            if (s.isNotEmpty) selected.add(resolveLabel(s));
          }
          chosenDisplay = selected.isEmpty ? '–' : selected.join(', ');
        } else {
          final rawChosen = _clipText(text(f['value'], 60), 60);
          chosenDisplay = rawChosen.isEmpty ? '–' : resolveLabel(rawChosen);
        }
        widgets.add(Text('$label: $chosenDisplay'));
        widgets.add(Text('Options: ${parsedOptions.map((o) => o.label).join(' / ')}'));
        continue;
      }
      final value = _clipText(text(f['value'], 500), 500);
      final placeholder = _clipText(text(f['placeholder'], 60), 60);
      widgets.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: InputDecorator(
          isEmpty: value.isEmpty && placeholder.isEmpty,
          decoration: InputDecoration(
            enabled: false,
            labelText: label,
          ),
          child: Text(
            value.isNotEmpty ? value : placeholder,
            style: value.isNotEmpty
                ? theme.textTheme.bodyMedium
                : theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ));
    }
    final title = _clipText(first(raw, ['title']), 80);
    final submitLabel = _clipText(first(raw, ['submit', 'button']), 24);
    return Card(
      key: const ValueKey('genui_form_block'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(title, style: theme.textTheme.titleMedium),
              ),
            ...widgets,
            const SizedBox(height: 8),
            ElevatedButton(
              onPressed: null,
              child: Text(submitLabel.isEmpty ? 'Send' : submitLabel),
            ),
          ],
        ),
      ),
    );
  }

  Widget include(Map raw, int depth) {
    final rawId = raw['id'];
    if (rawId is! String || !RegExp(r'^[0-9a-f]{8}$').hasMatch(rawId)) {
      return fallback(raw);
    }
    if (loadBoard == null || depth >= maxDepth || ancestors.contains(rawId)) {
      return Text('Embedded board: $rawId');
    }
    return _IncludeBlock(
      key: ValueKey('genui_include_${boardGeneration}_${includeIndex++}_$rawId'),
      id: rawId,
      depth: depth,
      boardGeneration: boardGeneration,
      ancestors: {...ancestors, rawId},
      loadBoard: loadBoard!,
      markdown: markdown,
      send: send,
      onUnsupported: onIncludedUnsupported,
    );
  }
}

const _piePalette = <Color>[
  Color(0xFF4F7CFF),
  Color(0xFFF59E0B),
  Color(0xFF10B981),
  Color(0xFF8B5CF6),
  Color(0xFF06B6D4),
  Color(0xFFEF4444),
  Color(0xFF84CC16),
  Color(0xFFEC4899),
];

const _pieOtherColor = Color(0xFF9E9E9E);

class _PieSlice {
  const _PieSlice({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final double value;
  final Color color;
}

class _PieChartBlock extends StatelessWidget {
  const _PieChartBlock({
    required this.title,
    required this.seriesName,
    required this.unit,
    required this.donut,
    required this.size,
    required this.total,
    required this.slices,
  });

  final String title;
  final String seriesName;
  final String unit;
  final bool donut;
  final double size;
  final double total;
  final List<_PieSlice> slices;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valuesAreShares = unit == '%';
    final showSeriesHeader = seriesName.isNotEmpty && seriesName != title;

    Widget buildLegend() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSeriesHeader)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(seriesName, style: theme.textTheme.bodySmall),
            ),
          for (var i = 0; i < slices.length; i++)
            Padding(
              key: ValueKey('genui_pie_legend_row_$i'),
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: slices[i].color,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      slices[i].label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (valuesAreShares)
                    Text(_formatChartValue(slices[i].value, '%'))
                  else ...[
                    Text(_formatChartValue(slices[i].value, unit)),
                    const SizedBox(width: 8),
                    Text(
                      _formatSharePct(slices[i].value / total),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final effectiveSize = math.min(size, constraints.maxWidth);
                final chartDrawing = SizedBox(
                  width: effectiveSize,
                  height: effectiveSize,
                  child: CustomPaint(
                    painter: _PieChartPainter(
                      slices: slices,
                      total: total,
                      donut: donut,
                    ),
                  ),
                );
                final sideBySide =
                    constraints.maxWidth >= 440 &&
                    constraints.maxWidth >= effectiveSize + 180;
                if (sideBySide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      chartDrawing,
                      const SizedBox(width: 16),
                      Expanded(child: buildLegend()),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(child: chartDrawing),
                    const SizedBox(height: 12),
                    buildLegend(),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _PieChartPainter extends CustomPainter {
  const _PieChartPainter({
    required this.slices,
    required this.total,
    required this.donut,
  });

  // Geometry ratios matching PieChart.tsx (BOX=168, OUTER=80, HOLE=52).
  static const double _outerRatio = 80.0 / 168.0;
  static const double _holeRatio = 52.0 / 168.0;

  final List<_PieSlice> slices;
  final double total;
  final bool donut;

  @override
  void paint(Canvas canvas, Size size) {
    if (slices.isEmpty || total <= 0) return;
    final diameter = math.min(size.width, size.height);
    if (diameter <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = diameter * _outerRatio;
    final innerRadius = donut ? diameter * _holeRatio : 0.0;

    var startAngle = -math.pi / 2;
    const fullTurn = 2 * math.pi;

    for (final slice in slices) {
      final sweep = (slice.value / total) * fullTurn;
      if (sweep <= 0) continue;
      if (donut) {
        final ringWidth = outerRadius - innerRadius;
        final midRadius = innerRadius + ringWidth / 2;
        final paint = Paint()
          ..color = slice.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = ringWidth
          ..strokeCap = StrokeCap.butt;
        if (sweep >= fullTurn - 1e-6) {
          canvas.drawCircle(center, midRadius, paint);
        } else {
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: midRadius),
            startAngle,
            sweep,
            false,
            paint,
          );
        }
      } else {
        final paint = Paint()
          ..color = slice.color
          ..style = PaintingStyle.fill;
        if (sweep >= fullTurn - 1e-6) {
          canvas.drawCircle(center, outerRadius, paint);
        } else {
          canvas.drawArc(
            Rect.fromCircle(center: center, radius: outerRadius),
            startAngle,
            sweep,
            true,
            paint,
          );
        }
      }
      startAngle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _PieChartPainter oldDelegate) {
    if (oldDelegate.donut != donut ||
        oldDelegate.total != total ||
        oldDelegate.slices.length != slices.length) {
      return true;
    }
    for (var i = 0; i < slices.length; i++) {
      if (oldDelegate.slices[i].value != slices[i].value ||
          oldDelegate.slices[i].color != slices[i].color) {
        return true;
      }
    }
    return false;
  }
}

const double _int64AbsBound = 9223372036854775808.0; // 2^63

// --- XY charts: bar, hbar and line (matching chart/chartData.ts, geometry.ts, layout.ts, hbarLayout.ts) ---

class _XYSeries {
  const _XYSeries({
    required this.name,
    required this.data,
    required this.unit,
  });

  final String name;
  final List<double?> data;
  final String unit;
}

class _XYChartSpec {
  const _XYChartSpec({
    required this.kind,
    required this.title,
    required this.x,
    required this.series,
    required this.unit,
    required this.height,
    this.caveat,
    this.source,
    this.xLabel,
    this.yLabel,
    required this.showFigure,
    required this.changeTone,
    required this.stepped,
  });

  final String kind; // 'bar' | 'hbar' | 'line'
  final String title;
  final List<String> x;
  final List<_XYSeries> series;
  final String unit;
  final double height;
  final String? caveat;
  final String? source;
  final String? xLabel;
  final String? yLabel;
  final bool showFigure;
  final bool changeTone;
  final bool stepped;

  String seriesUnit(int k) => series[k].unit.isNotEmpty ? series[k].unit : unit;

  String seriesLabel(int k) {
    final name = series[k].name;
    if (name.isNotEmpty) return name;
    return series.length == 1 ? 'Value' : 'Series ${k + 1}';
  }
}

const _monthPattern =
    r'(jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|june?|july?|aug(ust)?|sep(t(ember)?)?|oct(ober)?|nov(ember)?|dec(ember)?)\.?';
const _yearPattern = r"('?\d{2}|\d{4})";
const _fyPattern = r'(fy\s*)?' + _yearPattern + r'([-/]\d{2,4})?';

final _orderedLabelPatterns = <RegExp>[
  RegExp(r'^-?\d+(\.\d+)?$', caseSensitive: false),
  RegExp('^$_monthPattern' r"(\s*[-'’/]?\s*" '$_yearPattern)?\$', caseSensitive: false),
  RegExp(r'^\d{1,2}\s+' + _monthPattern + r'(,?\s+' + _yearPattern + r')?$', caseSensitive: false),
  RegExp('^$_monthPattern' r'\s+\d{1,2}(,?\s+\d{4})?$', caseSensitive: false),
  RegExp(r'^q[1-4](\s*[-\x27\u2019]?\s*' + _fyPattern + r')?$', caseSensitive: false),
  RegExp('^$_fyPattern' r'\s*-?\s*q[1-4]$', caseSensitive: false),
  RegExp(r'^fy\s*' + _yearPattern + r'([-/]\d{2,4})?$', caseSensitive: false),
  RegExp(r'^\d{4}-\d{2}(-\d{2}([t ].*)?)?$', caseSensitive: false),
  RegExp(r'^\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}$', caseSensitive: false),
  RegExp(r'^(year|yr|month|week|wk|day|hour|hr)s?\s*\d+$', caseSensitive: false),
];

bool _isOrderedLabel(String label) {
  final t = label.trim();
  return _orderedLabelPatterns.any((re) => re.hasMatch(t));
}

String _kindToDrawBar(List<String> x, int seriesCount) {
  if (x.every(_isOrderedLabel)) return 'bar';
  final lieDown = x.any((label) => label.length > 12) ||
      (x.length >= 2 && x.length <= 3) ||
      (seriesCount == 1 && x.length >= 9);
  return lieDown ? 'hbar' : 'bar';
}

String? _clipCaption(Object? value, int maxLen) {
  if (value is! String) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.length <= maxLen) return trimmed;
  return '${trimmed.substring(0, maxLen - 1).trimRight()}…';
}

Color _chartSeriesColor(int index) => _piePalette[index % _piePalette.length];

Color _chartGoodColor() => _piePalette[2]; // emerald green from chart palette
Color _chartWarnColor() => _piePalette[1]; // amber/orange from chart palette

double _approxTextWidth(String s, [double fontSize = 11]) =>
    s.length * fontSize * 0.6;

List<int> _xLabelsShown(int n, double step, double minGap) {
  if (n <= 1 || step <= 0) return const [0];
  final every = math.max(1, (minGap / step).ceil());
  return [for (var i = 0; i < n; i += every) i];
}

({double slot, double bar, double start}) _columnLayout(
  double plotWidth,
  int n,
  int seriesCount,
) {
  final slot = math.min(plotWidth / math.max(n, 1), 96.0);
  final wanted = ((slot * 0.6) / seriesCount).clamp(14.0, 56.0);
  final bar = math.min(wanted, (slot * 0.9) / seriesCount);
  return (slot: slot, bar: bar, start: (plotWidth - slot * n) / 2);
}

({double min, double max}) _scaleFor(List<double> values, bool fromZero) {
  if (values.isEmpty) return (min: 0.0, max: 1.0);
  var lo = values.first;
  var hi = values.first;
  for (final v in values) {
    if (v < lo) lo = v;
    if (v > hi) hi = v;
  }
  if (fromZero) lo = math.min(0.0, lo);
  final span = hi - lo;
  final pad = (span != 0 ? span : (hi.abs() != 0 ? hi.abs() : 1.0)) * 0.08;
  final startsAtZero = fromZero && lo >= 0;
  return (min: startsAtZero ? 0.0 : lo - pad, max: hi + pad);
}

List<double> _niceTicks(double lo, double hi, [int steps = 3]) {
  if (lo == hi) {
    lo -= 1;
    hi += 1;
  }
  final raw = (hi - lo) / steps;
  final power = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  var factor = 10.0;
  for (final f in const [1.0, 2.0, 2.5, 5.0]) {
    if (raw / power <= f) {
      factor = f;
      break;
    }
  }
  final step = power * factor;
  final start = (lo / step).floor();
  final end = (hi / step).ceil();
  return [
    for (var k = start; k <= end; k++)
      double.parse((k * step).toStringAsFixed(10)),
  ];
}

({double? first, int last}) _seriesEnds(List<double?> data) {
  double? first;
  for (final v in data) {
    if (v != null) {
      first = v;
      break;
    }
  }
  var last = data.length - 1;
  while (last >= 0 && data[last] == null) {
    last--;
  }
  return (first: first, last: last);
}

double? _changePct(List<double?> data) {
  final values = [for (final v in data) ?v];
  if (values.length < 2 || values.first == 0) return null;
  return ((values.last - values.first) / values.first.abs()) * 100;
}

List<({int from, List<Offset> pts})> _lineRuns(List<Offset?> pts) {
  final runs = <({int from, List<Offset> pts})>[];
  List<Offset>? current;
  for (var i = 0; i < pts.length; i++) {
    final p = pts[i];
    if (p == null) {
      current = null;
      continue;
    }
    if (current == null) {
      current = <Offset>[];
      runs.add((from: i, pts: current));
    }
    current.add(p);
  }
  return runs;
}

List<double> _spreadLabels(List<double> ys, {double gap = 14, double bottom = double.infinity}) {
  if (ys.isEmpty) return const [];
  final order = [for (var i = 0; i < ys.length; i++) i]
    ..sort((a, b) => ys[a].compareTo(ys[b]));
  final placed = [for (final i in order) ys[i]];
  for (var k = 1; k < placed.length; k++) {
    if (placed[k] < placed[k - 1] + gap) {
      placed[k] = placed[k - 1] + gap;
    }
  }
  if (placed.last > bottom) {
    placed[placed.length - 1] = bottom;
    for (var k = placed.length - 2; k >= 0; k--) {
      if (placed[k] > placed[k + 1] - gap) {
        placed[k] = placed[k + 1] - gap;
      }
    }
  }
  final out = List<double>.filled(ys.length, 0);
  for (var k = 0; k < order.length; k++) {
    out[order[k]] = placed[k];
  }
  return out;
}

Path _buildLinePath(List<Offset> pts, {required bool stepped}) {
  final path = Path();
  if (pts.isEmpty) return path;
  path.moveTo(pts.first.dx, pts.first.dy);
  if (stepped) {
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i - 1].dy);
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    return path;
  }
  if (pts.length > 12) {
    for (var i = 0; i < pts.length - 1; i++) {
      final p0 = i > 0 ? pts[i - 1] : pts[i];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = i + 2 < pts.length ? pts[i + 2] : p2;
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
        p2.dx,
        p2.dy,
      );
    }
    return path;
  }
  for (var i = 1; i < pts.length; i++) {
    path.lineTo(pts[i].dx, pts[i].dy);
  }
  return path;
}

Path _buildBarPath(double x, double width, double base, double end, {double radius = 4}) {
  final height = (base - end).abs();
  final r = math.min(radius, math.min(width / 2, height));
  final toward = end < base ? 1.0 : -1.0;
  final x2 = x + width;
  return Path()
    ..moveTo(x, base)
    ..lineTo(x, end + toward * r)
    ..quadraticBezierTo(x, end, x + r, end)
    ..lineTo(x2 - r, end)
    ..quadraticBezierTo(x2, end, x2, end + toward * r)
    ..lineTo(x2, base)
    ..close();
}

void _drawDashedLine(
  Canvas canvas,
  Offset p1,
  Offset p2,
  Paint paint, {
  double dash = 3,
  double gap = 3,
}) {
  final dx = p2.dx - p1.dx;
  final dy = p2.dy - p1.dy;
  final distance = math.sqrt(dx * dx + dy * dy);
  if (distance <= 0) return;
  final ux = dx / distance;
  final uy = dy / distance;
  var pos = 0.0;
  while (pos < distance) {
    final end = math.min(pos + dash, distance);
    canvas.drawLine(
      Offset(p1.dx + ux * pos, p1.dy + uy * pos),
      Offset(p1.dx + ux * end, p1.dy + uy * end),
      paint,
    );
    pos += dash + gap;
  }
}

Widget _buildChartLegend(_XYChartSpec spec) {
  return Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        for (var k = 0; k < spec.series.length; k++)
          Row(
            key: ValueKey('genui_chart_legend_$k'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _chartSeriesColor(k),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(spec.seriesLabel(k), style: const TextStyle(fontSize: 12)),
            ],
          ),
      ],
    ),
  );
}

Widget _buildChartFooter(_XYChartSpec spec, ThemeData theme) {
  final captionStyle = theme.textTheme.bodySmall;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (spec.series.length > 1) _buildChartLegend(spec),
      if (spec.caveat != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(spec.caveat!, style: captionStyle),
        ),
      if (spec.source != null)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            spec.source!,
            textAlign: TextAlign.right,
            style: captionStyle,
          ),
        ),
    ],
  );
}

Widget _buildChartHeadline(
  _XYChartSpec spec,
  ThemeData theme, {
  double? changePct,
}) {
  final lastIdx = _seriesEnds(spec.series.first.data).last;
  final firstValue = lastIdx >= 0 ? spec.series.first.data[lastIdx] : null;
  final firstUnit = spec.seriesUnit(0);
  final bigText = firstValue == null ? '–' : _formatChartValue(firstValue, firstUnit);
  final others = spec.series.length > 1 ? spec.series.sublist(1) : const <_XYSeries>[];

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              spec.title,
              style: theme.textTheme.titleMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (spec.showFigure && changePct != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: (changePct >= 0 ? _chartGoodColor() : _chartWarnColor())
                    .withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '${changePct >= 0 ? '▲' : '▼'} ${changePct.abs().toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: changePct >= 0 ? _chartGoodColor() : _chartWarnColor(),
                ),
              ),
            ),
          ],
        ],
      ),
      if (spec.showFigure) ...[
        const SizedBox(height: 2),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 2,
          children: [
            Text(
              bigText,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (lastIdx >= 0)
              for (var k = 0; k < others.length; k++)
                if (others[k].data[lastIdx] != null)
                  Text(
                    '${others[k].name.isNotEmpty ? '${others[k].name} ' : ''}'
                    '${_formatChartValue(others[k].data[lastIdx]!, spec.seriesUnit(k + 1))}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
          ],
        ),
      ],
    ],
  );
}

class _BarChartBlock extends StatefulWidget {
  const _BarChartBlock({required this.spec});

  final _XYChartSpec spec;

  @override
  State<_BarChartBlock> createState() => _BarChartBlockState();
}

class _BarChartBlockState extends State<_BarChartBlock> {
  // Currently tapped x-axis index (null when no tooltip card is shown).
  int? _selected;

  @override
  void didUpdateWidget(covariant _BarChartBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spec != widget.spec) _selected = null;
  }

  /// Tap-to-value picking for bar charts: finds the column slot containing
  /// the tap (within plot bounds). Tapping the same column again dismisses the
  /// card; tapping another column moves it; tapping outside clears it.
  void _handleTap(Offset localPos, _BarChartLayout layout) {
    final n = widget.spec.x.length;
    if (n == 0 ||
        localPos.dy < layout.top - 12 ||
        localPos.dy > layout.base + 12 ||
        localPos.dx < layout.left - layout.slot * 0.5 ||
        localPos.dx > layout.right + layout.slot * 0.5) {
      if (_selected != null) setState(() => _selected = null);
      return;
    }
    var best = 0;
    var bestDist = (layout.xAt(0) - localPos.dx).abs();
    for (var i = 1; i < n; i++) {
      final d = (layout.xAt(i) - localPos.dx).abs();
      if (d < bestDist) {
        best = i;
        bestDist = d;
      }
    }
    if (bestDist > layout.slot * 0.6) {
      if (_selected != null) setState(() => _selected = null);
      return;
    }
    setState(() => _selected = _selected == best ? null : best);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final xRoom = spec.xLabel != null ? 16.0 : 0.0;
    final yRoom = spec.yLabel != null ? 14.0 : 0.0;
    final totalHeight = spec.height + xRoom + yRoom;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildChartHeadline(spec, theme),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = math.max(120.0, constraints.maxWidth);
                final size = Size(width, totalHeight);
                final layout = _computeBarLayout(spec, size);
                final tip = _selected != null && _selected! < spec.x.length
                    ? _buildBarTip(spec, _selected!, layout)
                    : null;
                return TapRegion(
                  onTapOutside: (_) {
                    if (_selected != null) setState(() => _selected = null);
                  },
                  child: Semantics(
                    label: '${spec.title}, bar chart',
                    child: SizedBox(
                      width: width,
                      height: totalHeight,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (details) =>
                                _handleTap(details.localPosition, layout),
                            child: CustomPaint(
                              key: const ValueKey('genui_bar_chart_canvas'),
                              size: size,
                              painter: _BarChartPainter(
                                spec: spec,
                                layout: layout,
                                selectedIndex: _selected,
                                axisColor: scheme.onSurfaceVariant,
                                ruleColor: scheme.outlineVariant,
                                valueColor: scheme.onSurface,
                                gapColor: scheme.surfaceContainerHighest,
                              ),
                            ),
                          ),
                          if (tip != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomSingleChildLayout(
                                  delegate: _ChartTipLayoutDelegate(
                                    anchorX: tip.x,
                                    anchorY: tip.y,
                                  ),
                                  child: _ChartTipCard(tip: tip),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
            _buildChartFooter(spec, theme),
          ],
        ),
      ),
    );
  }
}

class _BarChartLayout {
  const _BarChartLayout({
    required this.left,
    required this.right,
    required this.top,
    required this.base,
    required this.slot,
    required this.bar,
    required this.start,
    required this.zero,
    required this.scaleMin,
    required this.scaleMax,
    required this.showValueLabels,
  });

  final double left;
  final double right;
  final double top;
  final double base;
  final double slot;
  final double bar;
  final double start;
  final double zero;
  final double scaleMin;
  final double scaleMax;
  final bool showValueLabels;

  double xAt(int i) => left + start + slot * (i + 0.5);

  double yAt(double v) {
    final span = scaleMax - scaleMin;
    return top + (base - top) * (1 - (v - scaleMin) / (span == 0 ? 1 : span));
  }
}

_BarChartLayout _computeBarLayout(_XYChartSpec spec, Size size) {
  final n = spec.x.length;
  final values = <double>[
    for (final s in spec.series)
      for (final v in s.data)
        ?v,
  ];
  final scale = _scaleFor(values, true);
  final xRoom = spec.xLabel != null ? 16.0 : 0.0;
  final yRoom = spec.yLabel != null ? 14.0 : 0.0;
  const left = 4.0;
  final right = size.width - 4.0;
  final plotWidth = math.max(1.0, right - left);
  final base = size.height - 26.0 - xRoom;
  final perSlot = spec.series.length;
  final columns = _columnLayout(plotWidth, n, perSlot);

  final showValueLabels = n * perSlot <= 12 &&
      spec.series.asMap().entries.every((entry) {
        final k = entry.key;
        final unit = spec.seriesUnit(k);
        return entry.value.data.every((v) =>
            v == null ||
            _approxTextWidth(_formatChartValue(v, unit), 11.5) <=
                columns.slot / perSlot);
      });
  final top = 10.0 + (showValueLabels ? 16.0 : 0.0) + yRoom;
  final span = scale.max - scale.min;
  final zero =
      top + (base - top) * (1 - (0 - scale.min) / (span == 0 ? 1 : span));

  return _BarChartLayout(
    left: left,
    right: right,
    top: top,
    base: base,
    slot: columns.slot,
    bar: columns.bar,
    start: columns.start,
    zero: zero,
    scaleMin: scale.min,
    scaleMax: scale.max,
    showValueLabels: showValueLabels,
  );
}

class _BarChartPainter extends CustomPainter {
  const _BarChartPainter({
    required this.spec,
    required this.layout,
    required this.selectedIndex,
    required this.axisColor,
    required this.ruleColor,
    required this.valueColor,
    required this.gapColor,
  });

  final _XYChartSpec spec;
  final _BarChartLayout layout;
  final int? selectedIndex;
  final Color axisColor;
  final Color ruleColor;
  final Color valueColor;
  final Color gapColor;

  @override
  void paint(Canvas canvas, Size size) {
    final n = spec.x.length;
    if (n == 0 || spec.series.isEmpty) return;

    final left = layout.left;
    final right = layout.right;
    final base = layout.base;
    final zero = layout.zero;
    final perSlot = spec.series.length;

    // Axis titles
    final axisStyle = TextStyle(fontSize: 11, color: axisColor);
    if (spec.yLabel != null) {
      _paintText(canvas, spec.yLabel!, Offset(left, 2), axisStyle);
    }
    if (spec.xLabel != null) {
      _paintText(canvas, spec.xLabel!, Offset(left, size.height - 14), axisStyle);
    }

    // X labels
    var longest = 0.0;
    for (final label in spec.x) {
      final w = _approxTextWidth(label, 11);
      if (w > longest) longest = w;
    }
    final shownX = _xLabelsShown(n, layout.slot, longest + 8);
    for (final i in shownX) {
      _paintTextCentered(
        canvas,
        spec.x[i],
        Offset(layout.xAt(i), base + 10),
        axisStyle,
      );
    }

    // Bars and gap ticks
    final valueStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      color: valueColor,
    );
    final gapPaint = Paint()..color = gapColor;
    for (var k = 0; k < perSlot; k++) {
      final s = spec.series[k];
      final baseColor = _chartSeriesColor(k);
      final unit = spec.seriesUnit(k);
      for (var i = 0; i < n; i++) {
        final v = s.data[i];
        final isDimmed = selectedIndex != null && selectedIndex != i;
        final barPaint = Paint()
          ..color = isDimmed ? baseColor.withValues(alpha: 0.35) : baseColor;
        final x = layout.xAt(i) - (layout.bar * perSlot) / 2 + k * layout.bar;
        final width = perSlot > 1 ? layout.bar - 2.0 : layout.bar;
        if (v == null) {
          final w = math.min(4.0, width);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x + (width - w) / 2, zero - 4, w, 8),
              const Radius.circular(1),
            ),
            gapPaint,
          );
          continue;
        }
        final end = layout.yAt(v);
        canvas.drawPath(_buildBarPath(x, width, zero, end), barPaint);
        if (layout.showValueLabels) {
          final labelY = v < 0 ? end + 4 : end - 16;
          _paintTextCentered(
            canvas,
            _formatChartValue(v, unit),
            Offset(x + width / 2, labelY),
            valueStyle,
          );
        }
      }
    }

    // Baseline at zero
    final rulePaint = Paint()
      ..color = ruleColor
      ..strokeWidth = 1;
    canvas.drawLine(Offset(left, zero), Offset(right, zero), rulePaint);
  }

  @override
  bool shouldRepaint(covariant _BarChartPainter oldDelegate) =>
      oldDelegate.spec != spec ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.ruleColor != ruleColor ||
      oldDelegate.valueColor != valueColor ||
      oldDelegate.gapColor != gapColor;
}

class _HBarChartBlock extends StatelessWidget {
  const _HBarChartBlock({required this.spec});

  final _XYChartSpec spec;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final values = <double>[
      for (final s in spec.series)
        for (final v in s.data)
          ?v,
    ];
    var lo = 0.0;
    var hi = 0.0;
    for (final v in values) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final span = (hi - lo) == 0 ? 1.0 : (hi - lo);
    final zeroAt = -lo / span;
    final single = spec.series.length == 1;
    final signed = lo < 0;

    Color colorOf(int k, double v) {
      if (!single || !signed) return _chartSeriesColor(k);
      return v >= 0 ? _chartGoodColor() : _chartWarnColor();
    }

    final valueStyle = DefaultTextStyle.of(context).style.merge(
      TextStyle(
        fontSize: single ? 13 : 12,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final textScaler = MediaQuery.textScalerOf(context);
    var valueColumnWidth = 0.0;
    for (var i = 0; i < spec.x.length; i++) {
      for (var k = 0; k < spec.series.length; k++) {
        final v = spec.series[k].data[i];
        final textValue =
            v == null ? '–' : _formatChartValue(v, spec.seriesUnit(k));
        final tp = TextPainter(
          text: TextSpan(text: textValue, style: valueStyle),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        if (tp.width > valueColumnWidth) valueColumnWidth = tp.width;
        tp.dispose();
      }
    }
    valueColumnWidth = valueColumnWidth.ceilToDouble();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(spec.title, style: theme.textTheme.titleMedium),
            if (!single) _buildChartLegend(spec),
            const SizedBox(height: 10),
            Semantics(
              label: '${spec.title}, horizontal bar chart',
              child: Column(
                key: const ValueKey('genui_hbar_chart'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < spec.x.length; i++)
                    Padding(
                      key: ValueKey('genui_hbar_row_$i'),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Flexible(
                            flex: 2,
                            fit: FlexFit.tight,
                            child: Text(
                              spec.x[i],
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 4,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var k = 0; k < spec.series.length; k++)
                                  Padding(
                                    padding: EdgeInsets.only(top: k == 0 ? 0 : 4),
                                    child: LayoutBuilder(
                                      builder: (context, constraints) {
                                        final v = spec.series[k].data[i];
                                        final trackWidth = constraints.maxWidth;
                                        final barHeight = single ? 14.0 : 12.0;
                                        return SizedBox(
                                          width: trackWidth,
                                          height: barHeight,
                                          child: Stack(
                                            clipBehavior: Clip.none,
                                            children: [
                                              if (signed)
                                                Positioned(
                                                  left: zeroAt * trackWidth,
                                                  top: -4,
                                                  bottom: -4,
                                                  child: Container(
                                                    width: 1,
                                                    color: scheme.outlineVariant,
                                                  ),
                                                ),
                                              if (v != null)
                                                () {
                                                  final fraction = math.max(
                                                    v.abs() / span,
                                                    0.015,
                                                  );
                                                  final barWidth =
                                                      math.min(trackWidth, fraction * trackWidth);
                                                  final left = v < 0
                                                      ? (zeroAt * trackWidth - barWidth)
                                                          .clamp(0.0, trackWidth)
                                                      : (zeroAt * trackWidth)
                                                          .clamp(0.0, trackWidth);
                                                  return Positioned(
                                                    left: left,
                                                    top: 0,
                                                    bottom: 0,
                                                    width: barWidth,
                                                    child: Container(
                                                      key: ValueKey('genui_hbar_fill_${i}_$k'),
                                                      decoration: BoxDecoration(
                                                        color: colorOf(k, v),
                                                        borderRadius:
                                                            BorderRadius.circular(3),
                                                      ),
                                                    ),
                                                  );
                                                }(),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: valueColumnWidth,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var k = 0; k < spec.series.length; k++)
                                  Padding(
                                    padding: EdgeInsets.only(top: k == 0 ? 0 : 4),
                                    child: () {
                                      final v = spec.series[k].data[i];
                                      final textValue = v == null
                                          ? '–'
                                          : _formatChartValue(v, spec.seriesUnit(k));
                                      final toneColor = single && signed && v != null
                                          ? colorOf(k, v)
                                          : scheme.onSurface;
                                      return Text(
                                        textValue,
                                        maxLines: 1,
                                        style: valueStyle.copyWith(color: toneColor),
                                      );
                                    }(),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (spec.xLabel != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(spec.xLabel!, style: theme.textTheme.bodySmall),
              ),
            if (spec.caveat != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(spec.caveat!, style: theme.textTheme.bodySmall),
              ),
            if (spec.source != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  spec.source!,
                  textAlign: TextAlign.right,
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LineChartBlock extends StatefulWidget {
  const _LineChartBlock({required this.spec});

  final _XYChartSpec spec;

  @override
  State<_LineChartBlock> createState() => _LineChartBlockState();
}

class _LineChartBlockState extends State<_LineChartBlock> {
  // Currently tapped x-axis index (null when no tooltip card is shown).
  int? _selected;

  @override
  void didUpdateWidget(covariant _LineChartBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.spec != widget.spec) _selected = null;
  }

  /// Tap-to-value picking for line charts: picks the x index nearest the tap
  /// inside the plot band (with a small touch slop). Tapping the same index
  /// again dismisses the card; tapping another moves it; tapping outside
  /// clears it.
  void _handleTap(Offset localPos, _LineChartLayout layout) {
    final n = widget.spec.x.length;
    if (n == 0 ||
        layout.endTexts.isEmpty ||
        localPos.dy < layout.top - 16 ||
        localPos.dy > layout.base + 16 ||
        localPos.dx < layout.left - 16 ||
        localPos.dx > layout.right + 16) {
      if (_selected != null) setState(() => _selected = null);
      return;
    }
    var best = 0;
    var bestDist = (layout.xAt(0) - localPos.dx).abs();
    for (var i = 1; i < n; i++) {
      final d = (layout.xAt(i) - localPos.dx).abs();
      if (d < bestDist) {
        best = i;
        bestDist = d;
      }
    }
    setState(() => _selected = _selected == best ? null : best);
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final pct = _changePct(spec.series.first.data);
    final xRoom = spec.xLabel != null ? 16.0 : 0.0;
    final yRoom = spec.yLabel != null ? 14.0 : 0.0;
    final totalHeight = spec.height + xRoom + yRoom;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildChartHeadline(spec, theme, changePct: pct),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = math.max(120.0, constraints.maxWidth);
                final size = Size(width, totalHeight);
                final layout = _computeLineLayout(spec, size);
                final tip = _selected != null &&
                        _selected! < spec.x.length &&
                        layout != null
                    ? _buildLineTip(spec, _selected!, layout)
                    : null;
                return TapRegion(
                  onTapOutside: (_) {
                    if (_selected != null) setState(() => _selected = null);
                  },
                  child: Semantics(
                    label: '${spec.title}, line chart',
                    child: SizedBox(
                      width: width,
                      height: totalHeight,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: layout == null
                                ? null
                                : (details) => _handleTap(
                                      details.localPosition,
                                      layout,
                                    ),
                            child: CustomPaint(
                              key: const ValueKey('genui_line_chart_canvas'),
                              size: size,
                              painter: _LineChartPainter(
                                spec: spec,
                                layout: layout,
                                selectedIndex: _selected,
                                axisColor: scheme.onSurfaceVariant,
                                ruleColor: scheme.outlineVariant,
                                inkColor: scheme.onSurface,
                                surfaceColor: scheme.surface,
                              ),
                            ),
                          ),
                          if (tip != null)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomSingleChildLayout(
                                  delegate: _ChartTipLayoutDelegate(
                                    anchorX: tip.x,
                                    anchorY: tip.y,
                                  ),
                                  child: _ChartTipCard(tip: tip),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
            _buildChartFooter(spec, theme),
          ],
        ),
      ),
    );
  }
}

class _LineChartLayout {
  const _LineChartLayout({
    required this.n,
    required this.one,
    required this.left,
    required this.right,
    required this.top,
    required this.base,
    required this.plotWidth,
    required this.scaleMin,
    required this.scaleMax,
    required this.ticks,
    required this.endTexts,
  });

  final int n;
  final bool one;
  final double left;
  final double right;
  final double top;
  final double base;
  final double plotWidth;
  final double scaleMin;
  final double scaleMax;
  final List<double> ticks;
  final List<({int series, int at, double value, String text})> endTexts;

  double xAt(int i) =>
      left + (n == 1 ? plotWidth / 2 : (plotWidth * i) / (n - 1));

  double yAt(double v) {
    final span = scaleMax - scaleMin;
    return top + (base - top) * (1 - (v - scaleMin) / (span == 0 ? 1 : span));
  }
}

_LineChartLayout? _computeLineLayout(_XYChartSpec spec, Size size) {
  final n = spec.x.length;
  if (n == 0 || spec.series.isEmpty) return null;

  final allValues = <double>[
    for (final s in spec.series)
      for (final v in s.data)
        ?v,
  ];
  if (allValues.isEmpty) return null;

  final one = spec.series.length == 1;
  final ticks = !one
      ? _niceTicks(allValues.reduce(math.min), allValues.reduce(math.max))
      : const <double>[];
  final tickRoom = ticks.isNotEmpty
      ? 8.0 +
          ticks
              .map((t) => _approxTextWidth(_formatChartValue(t, spec.unit), 11))
              .reduce(math.max)
      : 0.0;

  final endTexts = <({int series, int at, double value, String text})>[];
  for (var k = 0; k < spec.series.length; k++) {
    final at = _seriesEnds(spec.series[k].data).last;
    if (at < 0) continue;
    final value = spec.series[k].data[at]!;
    final rawName = spec.seriesLabel(k);
    final label = one
        ? _formatChartValue(value, spec.seriesUnit(k))
        : (rawName.length > 16 ? '${rawName.substring(0, 15)}…' : rawName);
    endTexts.add((series: k, at: at, value: value, text: label));
  }
  final endRoom = endTexts.isNotEmpty
      ? math.min(
          110.0,
          14.0 +
              endTexts
                  .map((e) => _approxTextWidth(e.text, 11.5))
                  .reduce(math.max),
        )
      : 8.0;

  final xRoom = spec.xLabel != null ? 16.0 : 0.0;
  final yRoom = spec.yLabel != null ? 14.0 : 0.0;
  final left = 8.0 + tickRoom;
  final right = math.max(left + 1.0, size.width - endRoom);
  final plotWidth = right - left;
  final top = 10.0 + yRoom;
  final base = math.max(top + 1.0, size.height - 26.0 - xRoom);

  final scale = ticks.isNotEmpty
      ? (min: ticks.first, max: ticks.last)
      : _scaleFor(allValues, false);

  return _LineChartLayout(
    n: n,
    one: one,
    left: left,
    right: right,
    top: top,
    base: base,
    plotWidth: plotWidth,
    scaleMin: scale.min,
    scaleMax: scale.max,
    ticks: ticks,
    endTexts: endTexts,
  );
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.spec,
    required this.layout,
    required this.selectedIndex,
    required this.axisColor,
    required this.ruleColor,
    required this.inkColor,
    required this.surfaceColor,
  });

  final _XYChartSpec spec;
  final _LineChartLayout? layout;
  final int? selectedIndex;
  final Color axisColor;
  final Color ruleColor;
  final Color inkColor;
  final Color surfaceColor;

  @override
  void paint(Canvas canvas, Size size) {
    final l = layout;
    if (l == null) return;
    final n = l.n;
    final one = l.one;
    final left = l.left;
    final right = l.right;
    final top = l.top;
    final base = l.base;
    final plotWidth = l.plotWidth;
    final ticks = l.ticks;
    final endTexts = l.endTexts;
    double yAt(double v) => l.yAt(v);
    double xAt(int i) => l.xAt(i);

    final axisStyle = TextStyle(fontSize: 11, color: axisColor);
    final rulePaint = Paint()
      ..color = ruleColor
      ..strokeWidth = 1;

    // Axis titles
    if (spec.yLabel != null) {
      _paintText(canvas, spec.yLabel!, Offset(left, top - 16), axisStyle);
    }
    if (spec.xLabel != null) {
      _paintText(canvas, spec.xLabel!, Offset(left, size.height - 14), axisStyle);
    }

    // Gridlines or baseline rule
    if (ticks.isNotEmpty) {
      for (final t in ticks) {
        final y = yAt(t);
        canvas.drawLine(Offset(left, y), Offset(right, y), rulePaint);
        _paintTextRight(
          canvas,
          _formatChartValue(t, spec.unit),
          Offset(left - 8, y - 6),
          axisStyle,
        );
      }
    } else {
      canvas.drawLine(Offset(left, base), Offset(right, base), rulePaint);
    }

    // Dashed zero line when multi-series crosses zero
    final zeroY = yAt(0);
    if (!one && zeroY > top && zeroY < base) {
      _drawDashedLine(canvas, Offset(left, zeroY), Offset(right, zeroY), rulePaint);
    }

    // X labels
    var longest = 0.0;
    for (final label in spec.x) {
      final w = _approxTextWidth(label, 11);
      if (w > longest) longest = w;
    }
    final step = n > 1 ? plotWidth / (n - 1) : 0.0;
    final shownX = _xLabelsShown(n, step, math.max(80.0, longest + 12));
    for (final i in shownX) {
      final x = xAt(i);
      if (i == 0 && n > 1) {
        _paintText(canvas, spec.x[i], Offset(x, base + 10), axisStyle);
      } else if (i == n - 1 && n > 1) {
        _paintTextRight(canvas, spec.x[i], Offset(x, base + 10), axisStyle);
      } else {
        _paintTextCentered(canvas, spec.x[i], Offset(x, base + 10), axisStyle);
      }
    }

    // Change line start mark
    final startValue =
        spec.changeTone ? _seriesEnds(spec.series.first.data).first : null;
    if (startValue != null) {
      final sy = yAt(startValue);
      _drawDashedLine(canvas, Offset(left, sy), Offset(right, sy), rulePaint);
      _paintText(
        canvas,
        'Start ${_formatChartValue(startValue, spec.seriesUnit(0))}',
        Offset(left + 2, sy - 14 >= top ? sy - 14 : sy + 4),
        axisStyle,
      );
    }

    // Series lines and isolated dots
    for (var k = 0; k < spec.series.length; k++) {
      final s = spec.series[k];
      final slots = <Offset?>[
        for (var i = 0; i < n; i++)
          s.data[i] == null ? null : Offset(xAt(i), yAt(s.data[i]!)),
      ];
      final runs = _lineRuns(slots);
      if (runs.isEmpty) continue;
      final end = _seriesEnds(s.data).last;
      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = one ? 2.25 : 1.75
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final dotPaint = Paint()..style = PaintingStyle.fill;
      if (startValue != null) {
        final sy = yAt(startValue);
        final stop = ((sy - top) / (base - top == 0 ? 1 : base - top)).clamp(0.0, 1.0);
        strokePaint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_chartGoodColor(), _chartWarnColor()],
          stops: [stop, stop],
        ).createShader(Rect.fromLTRB(left, top, right, base));
      } else {
        strokePaint.color = _chartSeriesColor(k);
        dotPaint.color = _chartSeriesColor(k);
      }

      for (final run in runs) {
        if (run.pts.length > 1) {
          canvas.drawPath(
            _buildLinePath(run.pts, stepped: spec.stepped),
            strokePaint,
          );
        } else if (run.from != end) {
          final p = run.pts.first;
          if (startValue != null) {
            final v = s.data[run.from]!;
            dotPaint.color = v >= startValue ? _chartGoodColor() : _chartWarnColor();
          }
          canvas.drawCircle(p, 2.5, dotPaint);
        }
      }
    }

    // End dots and spread end labels
    final dotYs = [for (final e in endTexts) yAt(e.value)];
    final textYs = _spreadLabels(dotYs, gap: 14, bottom: base);
    final haloPaint = Paint()..color = surfaceColor;
    for (var j = 0; j < endTexts.length; j++) {
      final e = endTexts[j];
      final dotColor = startValue != null
          ? (e.value >= startValue ? _chartGoodColor() : _chartWarnColor())
          : _chartSeriesColor(e.series);
      final labelColor = one ? inkColor : _chartSeriesColor(e.series);
      final cx = xAt(e.at);
      final cy = dotYs[j];
      canvas.drawCircle(Offset(cx, cy), 5.0, haloPaint);
      canvas.drawCircle(Offset(cx, cy), 3.5, Paint()..color = dotColor);
      _paintText(
        canvas,
        e.text,
        Offset(cx + 8, textYs[j] - 6),
        TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: labelColor,
        ),
      );
    }

    // Crosshair and active dots for the tapped point (tap-to-value card).
    final sel = selectedIndex;
    if (sel != null && sel >= 0 && sel < n) {
      final sx = xAt(sel);
      canvas.drawLine(Offset(sx, top), Offset(sx, base), rulePaint);
      for (var k = 0; k < spec.series.length; k++) {
        final v = spec.series[k].data[sel];
        if (v == null) continue;
        final sy = yAt(v);
        final dotColor = startValue != null
            ? (v >= startValue ? _chartGoodColor() : _chartWarnColor())
            : _chartSeriesColor(k);
        canvas.drawCircle(Offset(sx, sy), 5.5, haloPaint);
        canvas.drawCircle(Offset(sx, sy), 3.8, Paint()..color = dotColor);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) =>
      oldDelegate.spec != spec ||
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.axisColor != axisColor ||
      oldDelegate.ruleColor != ruleColor ||
      oldDelegate.inkColor != inkColor ||
      oldDelegate.surfaceColor != surfaceColor;
}

// ---------------------------------------------------------------------------
// Chart tap-to-value tooltip card (ported from web ChartTip.tsx + xyTip).
//
// Desktop tracks pointer hover and picks the nearest x label; on mobile a
// tap picks the nearest bar slot or line point, toggles the card off when the
// same index is tapped again, and dismisses when tapping outside the plot.
// Series swatches reuse `_piePalette` via `_chartSeriesColor`.
// ---------------------------------------------------------------------------

class _ChartTipRow {
  const _ChartTipRow({
    required this.color,
    required this.name,
    required this.value,
  });

  final Color color;
  final String name;
  final String value;
}

class _ChartTipData {
  const _ChartTipData({
    required this.x,
    required this.y,
    required this.title,
    required this.rows,
    this.note,
  });

  final double x;
  final double y;
  final String title;
  final List<_ChartTipRow> rows;
  final String? note;
}

_ChartTipData _buildBarTip(_XYChartSpec spec, int index, _BarChartLayout layout) {
  final rows = <_ChartTipRow>[];
  double? topY;
  for (var k = 0; k < spec.series.length; k++) {
    final v = spec.series[k].data[index];
    if (v == null) continue;
    rows.add(_ChartTipRow(
      color: _chartSeriesColor(k),
      name: spec.seriesLabel(k),
      value: _formatChartValue(v, spec.seriesUnit(k)),
    ));
    final y = layout.yAt(v);
    if (topY == null || y < topY) topY = y;
  }
  return _ChartTipData(
    x: layout.xAt(index),
    y: topY ?? layout.zero,
    title: spec.x[index],
    rows: rows,
    note: rows.isEmpty ? 'no data' : null,
  );
}

_ChartTipData _buildLineTip(_XYChartSpec spec, int index, _LineChartLayout layout) {
  final rows = <_ChartTipRow>[];
  double? topY;
  for (var k = 0; k < spec.series.length; k++) {
    final v = spec.series[k].data[index];
    if (v == null) continue;
    rows.add(_ChartTipRow(
      color: _chartSeriesColor(k),
      name: spec.seriesLabel(k),
      value: _formatChartValue(v, spec.seriesUnit(k)),
    ));
    final y = layout.yAt(v);
    if (topY == null || y < topY) topY = y;
  }
  String? note;
  if (rows.isEmpty) {
    note = 'no data';
  } else if (spec.series.length == 1) {
    final data = spec.series.first.data;
    final startIdx = data.indexWhere((d) => d != null);
    final v = data[index];
    if (startIdx >= 0 && v != null && index > startIdx) {
      final first = data[startIdx]!;
      if (first != 0) {
        final pct = ((v - first) / first.abs()) * 100;
        final arrow = pct >= 0 ? '▲' : '▼';
        note = '$arrow ${pct.abs().toStringAsFixed(1)}% since start';
      }
    }
  }
  return _ChartTipData(
    x: layout.xAt(index),
    y: topY ?? layout.base,
    title: spec.x[index],
    rows: rows,
    note: note,
  );
}

/// Positions the tooltip card 12px right of and above the anchor point,
/// flipping left when it would exit the right edge and below when it would
/// clip above the top edge (matching `tipPlace` in `ChartTip.tsx`).
class _ChartTipLayoutDelegate extends SingleChildLayoutDelegate {
  const _ChartTipLayoutDelegate({
    required this.anchorX,
    required this.anchorY,
  });

  final double anchorX;
  final double anchorY;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const gap = 12.0;
    var left = anchorX + gap;
    if (left + childSize.width > size.width - 2) {
      left = math.max(2.0, anchorX - gap - childSize.width);
    }
    left = left.clamp(2.0, math.max(2.0, size.width - childSize.width - 2.0));
    var top = anchorY - childSize.height - gap;
    if (top < -8.0) {
      top = anchorY + 14.0;
    }
    if (top + childSize.height > size.height) {
      top = math.max(0.0, size.height - childSize.height);
    }
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _ChartTipLayoutDelegate oldDelegate) =>
      oldDelegate.anchorX != anchorX || oldDelegate.anchorY != anchorY;
}

class _ChartTipCard extends StatelessWidget {
  const _ChartTipCard({required this.tip});

  final _ChartTipData tip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mutedStyle = TextStyle(
      fontSize: 11.5,
      height: 1.35,
      color: scheme.onSurfaceVariant,
    );
    return Container(
      key: const ValueKey('genui_chart_tip'),
      constraints: const BoxConstraints(minWidth: 120, maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.14),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tip.title,
            style: mutedStyle,
            overflow: TextOverflow.ellipsis,
          ),
          for (final row in tip.rows) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: row.color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    row.name,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: scheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  row.value,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
          if (tip.note != null) ...[
            const SizedBox(height: 4),
            Text(tip.note!, style: mutedStyle),
          ],
        ],
      ),
    );
  }
}

void _paintText(Canvas canvas, String text, Offset offset, TextStyle style) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, offset);
}

void _paintTextCentered(Canvas canvas, String text, Offset centerTop, TextStyle style) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, Offset(centerTop.dx - tp.width / 2, centerTop.dy));
}

void _paintTextRight(Canvas canvas, String text, Offset rightTop, TextStyle style) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  tp.paint(canvas, Offset(rightTop.dx - tp.width, rightTop.dy));
}

String _formatChartNumber(double value) {
  if (!value.isFinite) return value.toString();
  if (value.abs() >= _int64AbsBound) {
    final exp = value.toStringAsExponential(2);
    final eIndex = exp.indexOf('e');
    var mantissa = exp.substring(0, eIndex);
    while (mantissa.contains('.') &&
        (mantissa.endsWith('0') || mantissa.endsWith('.'))) {
      mantissa = mantissa.substring(0, mantissa.length - 1);
    }
    return '$mantissa${exp.substring(eIndex)}';
  }
  final normalized = value == 0 ? 0 : value;
  final format = NumberFormat.decimalPattern()
    ..minimumFractionDigits = 0
    ..maximumFractionDigits = 2;
  return format.format(
    normalized == normalized.truncateToDouble() ? normalized.toInt() : normalized,
  );
}

String _formatChartValue(double value, String unit) {
  final number = _formatChartNumber(value);
  if (unit.isEmpty) return number;
  if (unit == '%') return '$number%';
  if (unit == r'$' || unit == '€' || unit == '£' || unit == '¥' || unit == '₹') {
    return '$unit$number';
  }
  return '$number $unit';
}

String _formatSharePct(double share) {
  final pct = share * 100;
  if (pct < 10) {
    final s = pct.toStringAsFixed(1);
    return '${s.endsWith('.0') ? s.substring(0, s.length - 2) : s}%';
  }
  return '${pct.round()}%';
}

const _currencySymbols = <String>{
  r'$',
  '€',
  '£',
  '¥',
  '₹',
  '₩',
};

const _currencyCodes = <String>{
  'USD',
  'EUR',
  'GBP',
  'JPY',
  'INR',
  'CNY',
  'KRW',
  'CAD',
  'AUD',
  'CHF',
  'NZD',
  'SEK',
  'NOK',
  'DKK',
  'PLN',
  'BRL',
  'MXN',
  'SGD',
  'HKD',
};

int _tableFractionDigits(num value) {
  final abs = value.abs();
  return abs >= 1000 ? 0 : abs >= 100 ? 1 : 2;
}

String _formatTableNumber(num value, {String? locale}) {
  final format = NumberFormat.decimalPattern(locale)
    ..minimumFractionDigits = 0
    ..maximumFractionDigits = _tableFractionDigits(value);
  return format.format(value);
}

// The web reference (`formatAmount`) recognizes currency symbols plus scale
// suffixes (e.g. `₹Cr`, `$M`) with `abs >= 1000 ? 0 : scale ? 1 : 2`
// decimals. Scale-unit suffixes are not yet handled here; ISO currency codes
// (USD, EUR, …) are an intentional Dart-side extension.
String _formatTableCurrency(num value, String unit, {String? locale}) {
  final digits = value.abs() >= 1000 ? 0 : 2;
  final NumberFormat format;
  if (_currencySymbols.contains(unit)) {
    format = NumberFormat.currency(
      locale: locale,
      symbol: unit,
      decimalDigits: digits,
    );
  } else {
    final upper = unit.toUpperCase();
    if (!_currencyCodes.contains(upper)) {
      return _formatTableNumber(value, locale: locale);
    }
    format = NumberFormat.simpleCurrency(
      locale: locale,
      name: upper,
      decimalDigits: digits,
    );
  }
  return format.format(value);
}

String _formatTablePercent(num value, {String? locale}) {
  final format = NumberFormat.percentPattern(locale)
    ..minimumFractionDigits = 1
    ..maximumFractionDigits = 1;
  return format.format(value / 100);
}

String _formatTableCell(
  Object? rawCell,
  _TableColumn col,
  String Function(Object?) fallbackText, {
  String? locale,
}) {
  final rawValue = rawCell is Map ? rawCell['value'] ?? rawCell['number'] : rawCell;
  if (rawValue is num && rawValue.isFinite) {
    switch (col.kind) {
      case 'currency':
        return _formatTableCurrency(rawValue, col.unit, locale: locale);
      case 'percent':
        return _formatTablePercent(rawValue, locale: locale);
      case 'number':
      case 'bar':
        return _formatTableNumber(rawValue, locale: locale);
    }
  }
  if (col.kind == 'date') {
    if (rawCell is Map) {
      final rawLabel = rawCell['text'] ?? rawCell['label'];
      if (rawLabel != null) {
        final explicit = fallbackText(rawLabel);
        if (explicit.trim().isNotEmpty) return explicit;
      }
    }
    final formatted = _formatTableDate(rawValue);
    if (formatted != null) return formatted;
  }
  return fallbackText(rawCell);
}

String? _formatTableDate(Object? value) {
  if (value is String) {
    final dt = DateTime.tryParse(value.trim());
    if (dt != null) return DateFormat.yMMMd().format(dt);
    return null;
  }
  final ms = _parseDateMs(value);
  if (ms != null) {
    return DateFormat.yMMMd().format(DateTime.fromMillisecondsSinceEpoch(ms));
  }
  return null;
}

const _tableTones = <String>{'accent', 'good', 'warn', 'neutral'};
const _tableAligns = <String>{'left', 'right', 'center'};
const _aggregateOps = <String>{'sum', 'avg', 'min', 'max', 'count'};

String? _parseTableTone(Object? value) {
  if (value is! String) return null;
  final s = value.trim().toLowerCase();
  return _tableTones.contains(s) ? s : null;
}

String? _parseTableAlign(Object? value) {
  if (value is! String) return null;
  final s = value.trim().toLowerCase();
  return _tableAligns.contains(s) ? s : null;
}

double? _parsePositiveMax(Object? value) {
  if (value is num && value.isFinite && value > 0) return value.toDouble();
  return null;
}

String? _safeHttpUrl(Object? value) {
  if (value is! String) return null;
  final s = value.trim();
  if (s.isEmpty || s.length > 500) return null;
  if (RegExp(r'[\x00-\x1f\x7f\s<>]').hasMatch(s)) return null;
  final uri = Uri.tryParse(s);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return s;
}

Future<void> _openSafeTableLink(String url) async {
  final safe = _safeHttpUrl(url);
  if (safe == null) return;
  final uri = Uri.tryParse(safe);
  if (uri == null) return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    // Keep table interaction inert when no browser handler is available.
  }
}

const _sourceBlockKinds = <String>{'web', 'file', 'tool', 'derived'};
final _sourceAccessedDate = RegExp(r'^(\d{4}-\d{2}-\d{2})');

class _SourceBlockItem {
  const _SourceBlockItem({
    required this.label,
    this.url,
    this.kind,
    this.accessed,
    this.note,
  });

  final String label;
  final String? url;
  final String? kind;
  final String? accessed;
  final String? note;
}

Widget _buildSourceItemRow(
  _SourceBlockItem item,
  int index,
  TextStyle? captionStyle,
  ColorScheme scheme,
) {
  final labelStyle = item.url != null
      ? captionStyle?.copyWith(
          decoration: TextDecoration.underline,
          decorationColor: scheme.onSurfaceVariant,
        )
      : captionStyle;
  final labelWidget = item.url != null
      ? InkWell(
          onTap: () => _openSafeTableLink(item.url!),
          child: Text(item.label, style: labelStyle),
        )
      : Text(item.label, style: labelStyle);

  Color? kindBg;
  Color? kindFg;
  switch (item.kind) {
    case 'web':
      kindBg = scheme.primaryContainer;
      kindFg = scheme.onPrimaryContainer;
    case 'tool':
      kindBg = scheme.tertiaryContainer;
      kindFg = scheme.onTertiaryContainer;
    case 'derived':
      kindBg = scheme.secondaryContainer;
      kindFg = scheme.onSecondaryContainer;
    case 'file':
      kindBg = scheme.surfaceContainerHighest;
      kindFg = scheme.onSurfaceVariant;
  }

  return Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 5,
          runSpacing: 2,
          children: [
            Text(
              '${index + 1}',
              style: captionStyle?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            labelWidget,
            if (item.kind != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: kindBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  item.kind!,
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.4,
                    color: kindFg,
                  ),
                ),
              ),
            if (item.accessed != null)
              Text('accessed ${item.accessed}', style: captionStyle),
          ],
        ),
        if (item.note != null)
          Padding(
            padding: const EdgeInsets.only(left: 14, top: 1),
            child: Text(
              item.note!,
              style: captionStyle?.copyWith(color: scheme.onSurface),
            ),
          ),
      ],
    ),
  );
}

class _TableSource {
  const _TableSource({required this.label, this.url});

  final String label;
  final String? url;
}

List<_TableSource> _readTableSources(Object? raw) {
  if (raw is! List) return const [];
  final sources = <_TableSource>[];
  for (final item in raw) {
    if (sources.length >= 4) break;
    String label = '';
    String? url;
    if (item is Map) {
      for (final key in const ['label', 'name', 'title']) {
        final v = item[key];
        if (v is String && v.trim().isNotEmpty) {
          label = v.trim();
          break;
        }
      }
      url = _safeHttpUrl(item['url']);
    } else if (item is String && item.trim().isNotEmpty) {
      label = item.trim();
    }
    if (label.isEmpty) continue;
    if (label.length > 40) label = label.substring(0, 40);
    sources.add(_TableSource(label: label, url: url));
  }
  return sources;
}

String _normalizeColumnId(Object? key) {
  if (key is! String) return '';
  return key.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '-').toLowerCase();
}

Object? _lookupStructuredCell(Object? row, _TableColumn col, int index) {
  if (row is List) return index < row.length ? row[index] : '';
  if (row is! Map) return '';
  final container = row['cells'] is Map ? row['cells'] as Map : row;
  if (col.id != null && container.containsKey(col.id) && container[col.id] != null) {
    return container[col.id];
  }
  if (container.containsKey(col.label) && container[col.label] != null) {
    return container[col.label];
  }
  final normalizedTarget = _normalizeColumnId(col.id);
  if (normalizedTarget.isNotEmpty) {
    for (final entry in container.entries) {
      if (entry.value != null && _normalizeColumnId(entry.key) == normalizedTarget) {
        return entry.value;
      }
    }
  }
  return null;
}

class _TableAggregate {
  const _TableAggregate({
    required this.columnId,
    required this.op,
    required this.label,
  });

  final Object? columnId;
  final String op;
  final String label;
}

List<_TableAggregate> _readTableAggregates(Object? raw, List<_TableColumn> columns) {
  if (raw is! List || columns.isEmpty) return const [];
  final out = <_TableAggregate>[];
  for (var i = 0; i < raw.length && out.length < 4; i++) {
    final item = raw[i];
    final map = item is Map ? item : null;
    final rawCol = map?['column'] ?? map?['id'];
    _TableColumn? col;
    if (rawCol is String && rawCol.trim().isNotEmpty) {
      final wanted = rawCol.trim();
      for (final c in columns) {
        if (c.id == wanted || _normalizeColumnId(c.id) == _normalizeColumnId(wanted)) {
          col = c;
          break;
        }
      }
    }
    col ??= i < columns.length ? columns[i] : null;
    if (col == null) continue;
    final rawOp = map?['op'] is String ? (map!['op'] as String).trim().toLowerCase() : '';
    final op = _aggregateOps.contains(rawOp) ? rawOp : 'sum';
    var label = '';
    if (map?['label'] is String && (map!['label'] as String).trim().isNotEmpty) {
      label = (map['label'] as String).trim();
    } else if (col.label.isNotEmpty) {
      label = col.label;
    } else {
      label = op;
    }
    if (label.length > 20) label = label.substring(0, 20);
    out.add(_TableAggregate(columnId: col.id, op: op, label: label));
  }
  return out;
}

String _aggregateOpLabel(String op) {
  switch (op) {
    case 'sum':
      return 'Total';
    case 'avg':
      return 'Average';
    case 'min':
      return 'Lowest';
    case 'max':
      return 'Highest';
    case 'count':
      return 'Count';
    default:
      return op;
  }
}

double? _computeAggregate(List<_TableRow> rows, int columnIndex, String op) {
  if (op == 'count') {
    // Count non-empty cells in the column (not just numeric cells) so text
    // columns report the row count instead of 0.
    var count = 0;
    for (final row in rows) {
      if (columnIndex >= row.cells.length) continue;
      final cell = row.cells[columnIndex];
      final trimmed = cell.display.trim();
      if (cell.numericValue != null ||
          cell.sources.isNotEmpty ||
          (trimmed.isNotEmpty && trimmed != '–')) {
        count++;
      }
    }
    return count.toDouble();
  }
  final values = <double>[
    for (final row in rows)
      if (columnIndex < row.cells.length &&
          row.cells[columnIndex].numericValue != null)
        row.cells[columnIndex].numericValue!,
  ];
  if (values.isEmpty) return null;
  switch (op) {
    case 'sum':
      return values.fold<double>(0.0, (a, b) => a + b);
    case 'avg':
      return values.fold<double>(0.0, (a, b) => a + b) / values.length;
    case 'min':
      return values.reduce(math.min);
    case 'max':
      return values.reduce(math.max);
    default:
      return null;
  }
}

class _TableColumn {
  const _TableColumn({
    required this.id,
    required this.label,
    required this.kind,
    required this.unit,
    this.align,
    this.tone,
    this.max,
  });

  final Object? id;
  final String label;
  final String kind;
  final String unit;
  final String? align;
  final String? tone;
  final double? max;

  bool get numeric =>
      align == 'right' ||
      (align == null &&
          (kind == 'number' || kind == 'currency' || kind == 'percent'));
}

class _TableCellData {
  const _TableCellData({
    required this.display,
    required this.sortKey,
    this.numericValue,
    this.url,
    this.tone,
    this.sources = const [],
  });

  final String display;
  final _CellSortKey sortKey;
  final double? numericValue;
  final String? url;
  final String? tone;
  final List<_TableSource> sources;
}

class _TableRow {
  const _TableRow({required this.cells});

  final List<_TableCellData> cells;
}

class _CellSortKey {
  const _CellSortKey({
    this.numeric,
    this.timestampMs,
    required this.text,
    required this.isBlank,
  });

  final double? numeric;
  final int? timestampMs;
  final String text;
  final bool isBlank;
}

_CellSortKey _parseSortKey(Object? rawCell, String display, String colKind) {
  final rawValue = rawCell is Map ? rawCell['value'] : rawCell;
  final rawKind = rawCell is Map && rawCell['kind'] is String
      ? (rawCell['kind'] as String).trim().toLowerCase()
      : colKind;
  final trimmedDisplay = display.trim();
  final isBlank = rawCell == null ||
      (rawValue == null && (trimmedDisplay.isEmpty || trimmedDisplay == '–'));
  if (isBlank) {
    return const _CellSortKey(text: '', isBlank: true);
  }

  final fallbackText =
      (rawValue is String && rawValue.trim().isNotEmpty ? rawValue : display)
          .trim()
          .toLowerCase();

  if (rawKind == 'date') {
    final ts = _parseDateMs(rawValue) ?? _parseDateMs(trimmedDisplay);
    if (ts != null) {
      return _CellSortKey(timestampMs: ts, text: fallbackText, isBlank: false);
    }
  } else if (rawValue is String &&
      RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(rawValue.trim())) {
    final ts = _parseDateMs(rawValue);
    if (ts != null) {
      return _CellSortKey(timestampMs: ts, text: fallbackText, isBlank: false);
    }
  }

  if (rawValue is num && rawValue.isFinite) {
    return _CellSortKey(
      numeric: rawValue.toDouble(),
      text: fallbackText,
      isBlank: false,
    );
  }

  final isNumericKind =
      rawKind == 'number' || rawKind == 'currency' || rawKind == 'percent';
  if (isNumericKind) {
    final parsed = (rawValue is String ? _parseNumeric(rawValue) : null) ??
        _parseNumeric(trimmedDisplay);
    if (parsed != null) {
      return _CellSortKey(numeric: parsed, text: fallbackText, isBlank: false);
    }
  } else if (rawValue is String) {
    final parsed = double.tryParse(rawValue.trim());
    if (parsed != null && parsed.isFinite) {
      return _CellSortKey(numeric: parsed, text: fallbackText, isBlank: false);
    }
  }

  return _CellSortKey(text: fallbackText, isBlank: false);
}

int? _parseDateMs(Object? value) {
  if (value is num && value.isFinite) return value.toInt();
  if (value is String) {
    final dt = DateTime.tryParse(value.trim());
    if (dt != null) return dt.millisecondsSinceEpoch;
  }
  return null;
}

double? _parseNumeric(String raw) {
  final cleaned = raw.trim().replaceAll(',', '').replaceAll('−', '-');
  if (cleaned.isEmpty) return null;
  final stripped = cleaned.replaceAll(RegExp(r'[\$€£¥₹%\s]'), '');
  final direct = double.tryParse(stripped);
  if (direct != null && direct.isFinite) return direct;
  final match = RegExp(
    r'^([-+]?)[^\d\-+]{0,4}([-+]?\d+(?:\.\d+)?)\s*(?:%|[a-zA-Z]{0,4})?$',
  ).firstMatch(cleaned);
  if (match == null) return null;
  final parsed = double.tryParse(match.group(2)!);
  if (parsed == null || !parsed.isFinite) return null;
  return match.group(1) == '-' ? -parsed : parsed;
}

int _compareSortKeys(_CellSortKey a, _CellSortKey b, bool ascending) {
  if (a.isBlank && b.isBlank) return 0;
  if (a.isBlank) return 1;
  if (b.isBlank) return -1;
  final int cmp;
  if (a.timestampMs != null && b.timestampMs != null) {
    cmp = a.timestampMs!.compareTo(b.timestampMs!);
  } else if (a.numeric != null && b.numeric != null) {
    cmp = a.numeric!.compareTo(b.numeric!);
  } else {
    cmp = a.text.compareTo(b.text);
  }
  return ascending ? cmp : -cmp;
}

class _SortableTable extends StatefulWidget {
  const _SortableTable({
    super.key,
    required this.title,
    required this.columns,
    required this.rows,
    this.aggregates = const [],
    required this.omitted,
  });

  final String title;
  final List<_TableColumn> columns;
  final List<_TableRow> rows;
  final List<_TableAggregate> aggregates;
  final bool omitted;

  @override
  State<_SortableTable> createState() => _SortableTableState();
}

bool _tableColumnsEqual(List<_TableColumn> a, List<_TableColumn> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].id != b[i].id ||
        a[i].label != b[i].label ||
        a[i].kind != b[i].kind ||
        a[i].unit != b[i].unit ||
        a[i].align != b[i].align ||
        a[i].tone != b[i].tone ||
        a[i].max != b[i].max) {
      return false;
    }
  }
  return true;
}

class _SortableTableState extends State<_SortableTable> {
  int? _sortColumnIndex;
  bool _sortAscending = true;

  @override
  void didUpdateWidget(covariant _SortableTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title ||
        !_tableColumnsEqual(oldWidget.columns, widget.columns)) {
      _sortColumnIndex = null;
      _sortAscending = true;
    }
  }

  /// Three-state cycle per column, mirroring the webapp's `nextSort`: a first tap
  /// sorts the column ascending, a second tap on it sorts descending, and a third
  /// tap clears the sort back to the order as written. Tapping a different column
  /// starts that column over at ascending.
  void _onSort(int columnIndex, bool ascending) {
    setState(() {
      if (columnIndex != _sortColumnIndex) {
        _sortColumnIndex = columnIndex;
        _sortAscending = true;
      } else if (_sortAscending) {
        _sortAscending = false;
      } else {
        _sortColumnIndex = null;
      }
    });
  }

  List<_TableRow> get _sortedRows {
    final col = _sortColumnIndex;
    if (col == null || col >= widget.columns.length) return widget.rows;
    final indexed = [
      for (var i = 0; i < widget.rows.length; i++) (i, widget.rows[i]),
    ];
    indexed.sort((a, b) {
      final cmp = _compareSortKeys(
        a.$2.cells[col].sortKey,
        b.$2.cells[col].sortKey,
        _sortAscending,
      );
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    return [for (final entry in indexed) entry.$2];
  }

  double _barColumnMax(int colIndex) {
    final explicit = widget.columns[colIndex].max;
    if (explicit != null && explicit > 0) return explicit;
    var best = 1.0;
    for (final row in widget.rows) {
      final v = row.cells[colIndex].numericValue;
      if (v != null && v > best) best = v;
    }
    return best;
  }

  Widget _buildCellWidget(
    BuildContext context,
    _TableColumn col,
    _TableCellData cell,
    int colIndex,
    int rowIndex,
  ) {
    final scheme = Theme.of(context).colorScheme;
    switch (col.kind) {
      case 'bar':
        final value = cell.numericValue;
        if (value == null) return Text(cell.display);
        final maxVal = _barColumnMax(colIndex);
        final ratio = (value / maxVal).clamp(0.0, 1.0);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 6,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                key: ValueKey('genui_table_bar_fill_${rowIndex}_$colIndex'),
                widthFactor: ratio,
                child: Container(
                  height: 6,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              cell.display,
              style: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        );
      case 'badge':
        final tone = cell.tone ?? col.tone ?? 'plain';
        final Color bg;
        final Color fg;
        switch (tone) {
          case 'accent':
            bg = scheme.primary.withValues(alpha: 0.14);
            fg = scheme.primary;
            break;
          case 'good':
            bg = _chartGoodColor().withValues(alpha: 0.14);
            fg = _chartGoodColor();
            break;
          case 'warn':
            bg = _chartWarnColor().withValues(alpha: 0.14);
            fg = _chartWarnColor();
            break;
          default:
            bg = scheme.surfaceContainerHighest;
            fg = scheme.onSurfaceVariant;
            break;
        }
        return Container(
          key: ValueKey('genui_table_badge_${rowIndex}_$colIndex'),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            cell.display,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        );
      case 'link':
        final url = cell.url;
        if (url == null) return Text(cell.display);
        return InkWell(
          key: ValueKey('genui_table_link_${rowIndex}_$colIndex'),
          onTap: () => _openSafeTableLink(url),
          child: Text(
            cell.display,
            style: TextStyle(
              color: scheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: scheme.primary,
            ),
          ),
        );
      case 'sources':
        if (cell.sources.isEmpty) {
          return Text(
            '–',
            style: TextStyle(color: scheme.onSurfaceVariant),
          );
        }
        return Wrap(
          key: ValueKey('genui_table_sources_${rowIndex}_$colIndex'),
          spacing: 8,
          runSpacing: 3,
          children: [
            for (final source in cell.sources)
              if (source.url != null)
                InkWell(
                  onTap: () => _openSafeTableLink(source.url!),
                  child: Text(
                    source.label,
                    style: TextStyle(
                      color: scheme.primary,
                      decoration: TextDecoration.underline,
                      decorationColor: scheme.primary,
                    ),
                  ),
                )
              else
                Text(source.label),
          ],
        );
      default:
        return Text(cell.display);
    }
  }

  DataRow _buildFooterRow(BuildContext context, List<_TableRow> rows) {
    final scheme = Theme.of(context).colorScheme;
    final locale = Localizations.localeOf(context).toString();
    return DataRow(
      color: WidgetStatePropertyAll(
        scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      ),
      cells: [
        for (var ci = 0; ci < widget.columns.length; ci++)
          () {
            final col = widget.columns[ci];
            _TableAggregate? agg;
            for (final item in widget.aggregates) {
              if (item.columnId == col.id) {
                agg = item;
                break;
              }
            }
            if (agg == null) {
              return const DataCell(SizedBox.shrink());
            }
            final value = _computeAggregate(rows, ci, agg.op);
            final label = ci == 0 ? agg.label : _aggregateOpLabel(agg.op);
            final formatted = value == null
                ? '–'
                : _formatTableNumber(value, locale: locale);
            return DataCell(
              Text.rich(
                key: ValueKey('genui_table_footer_cell_$ci'),
                TextSpan(
                  children: [
                    TextSpan(
                      text: label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w400,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    TextSpan(
                      text: ' $formatted',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _sortedRows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.title.isNotEmpty)
          Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            sortColumnIndex: _sortColumnIndex,
            sortAscending: _sortAscending,
            columns: [
              for (final col in widget.columns)
                DataColumn(
                  label: Text(col.label),
                  numeric: col.numeric,
                  onSort: _onSort,
                ),
            ],
            rows: [
              for (var ri = 0; ri < rows.length; ri++)
                DataRow(
                  cells: [
                    for (var ci = 0; ci < rows[ri].cells.length; ci++)
                      DataCell(
                        _buildCellWidget(
                          context,
                          widget.columns[ci],
                          rows[ri].cells[ci],
                          ci,
                          ri,
                        ),
                      ),
                  ],
                ),
              if (widget.aggregates.isNotEmpty) _buildFooterRow(context, rows),
            ],
          ),
        ),
        if (widget.omitted) const Text('Additional table data omitted.'),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Helpers & widgets for additional GenUI block types
// ---------------------------------------------------------------------------

String _clipText(String value, int limit) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '';
  return trimmed.length > limit ? '${trimmed.substring(0, limit)}…' : trimmed;
}

double? _asFiniteDouble(Object? value) {
  if (value is num && value.isFinite) return value.toDouble();
  return null;
}

String? _safeHttpsUrl(Object? value) {
  if (value is! String) return null;
  final s = value.trim();
  if (s.isEmpty || s.length > 500) return null;
  if (RegExp(r'[\x00-\x1f\x7f\s<>]').hasMatch(s)) return null;
  final uri = Uri.tryParse(s);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return s;
}

String _siteName(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  if (host.isEmpty) return url;
  return host.replaceFirst(RegExp(r'^www\.'), '');
}

Widget _buildRemoteImagePlaceholder(
  BuildContext context, {
  Key? key,
  required String host,
  String caption = '',
  String source = '',
}) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  return Card(
    key: key,
    color: scheme.surfaceContainerLow,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.image_outlined,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (caption.isNotEmpty)
                  Text(
                    caption,
                    style: theme.textTheme.titleSmall,
                  ),
                Text(
                  host,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  'External image unavailable offline',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (source.isNotEmpty)
                  Text(
                    source,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

String? _parseBadgeTone(Object? value) {
  if (value is! String) return null;
  switch (value.trim().toLowerCase()) {
    case 'good':
    case 'success':
    case 'positive':
    case 'ok':
      return 'good';
    case 'warn':
    case 'warning':
    case 'bad':
    case 'negative':
    case 'danger':
      return 'warn';
    default:
      return null;
  }
}

String _formatBarAmount(double? value, double max, String unit) {
  if (value == null) return 'no data';
  if (max == 100 && unit.isEmpty) return '${_formatChartNumber(value)}%';
  if (unit.isNotEmpty &&
      (unit == r'$' || unit == '€' || unit == '£' || unit == '¥' || unit == '₹')) {
    return '${_formatChartValue(value, unit)} / ${_formatChartValue(max, unit)}';
  }
  final pair = '${_formatChartNumber(value)} / ${_formatChartNumber(max)}';
  if (unit == '%') return '$pair%';
  return unit.isEmpty ? pair : '$pair $unit';
}

const _checklistStateAliases = <String, String>{
  'pending': 'pending',
  'todo': 'pending',
  'to do': 'pending',
  'active': 'active',
  'in progress': 'active',
  'doing': 'active',
  'done': 'done',
  'complete': 'done',
  'completed': 'done',
  'blocked': 'blocked',
  'skipped': 'skipped',
};

class _ChecklistItem {
  const _ChecklistItem({
    required this.text,
    required this.state,
    this.group,
    this.owner,
    this.note,
    this.sourceIds = const [],
  });

  final String text;
  final String state;
  final String? group;
  final String? owner;
  final String? note;
  final List<String> sourceIds;
}

_ChecklistItem? _parseChecklistItem(Object? entry, String? groupLabel) {
  if (entry is String) {
    final label = _clipText(entry, 160);
    if (label.isEmpty) return null;
    return _ChecklistItem(text: label, state: 'pending', group: groupLabel);
  }
  if (entry is! Map) return null;
  var label = '';
  for (final k in const ['text', 'title', 'label', 'name']) {
    final raw = entry[k];
    if (raw is String || raw is num) {
      final candidate = _clipText(raw.toString(), 160);
      if (candidate.isNotEmpty) {
        label = candidate;
        break;
      }
    }
  }
  if (label.isEmpty) return null;

  var group = groupLabel;
  for (final k in const ['group', 'section', 'category']) {
    final raw = entry[k];
    if (raw is String && raw.trim().isNotEmpty) {
      group = _clipText(raw, 60);
      break;
    }
  }

  String state = 'pending';
  final rawState = entry['state'];
  if (rawState is String) {
    state = _checklistStateAliases[rawState.trim().toLowerCase()] ?? 'pending';
  }
  if (entry['done'] == true || entry['checked'] == true) {
    state = 'done';
  }

  final rawOwner = entry['owner'];
  final owner = rawOwner is String && rawOwner.trim().isNotEmpty
      ? _clipText(rawOwner, 40)
      : null;
  final rawNote = entry['note'];
  final note = rawNote is String && rawNote.trim().isNotEmpty
      ? _clipText(rawNote, 120)
      : null;
  final rawSources = entry['sourceIds'] ?? entry['sources'];
  final sourceIds = <String>[];
  if (rawSources is List) {
    for (final s in rawSources) {
      if (sourceIds.length >= 4) break;
      if (s is String && s.trim().isNotEmpty) {
        sourceIds.add(_clipText(s, 40));
      }
    }
  }

  return _ChecklistItem(
    text: label,
    state: state,
    group: group,
    owner: owner,
    note: note,
    sourceIds: sourceIds,
  );
}

String _checklistCountText(int done, int total, int blocked, int skipped) {
  final head = done == total ? 'All done' : '$done of $total done';
  final beside = <String>[
    if (blocked > 0) '$blocked blocked',
    if (skipped > 0) '$skipped skipped',
  ];
  return beside.isEmpty ? head : '$head, ${beside.join(', ')}';
}

String? _parseProgressShape(Object? value) {
  if (value is! String) return null;
  switch (value.trim().toLowerCase()) {
    case 'line':
    case 'bar':
      return 'line';
    case 'circle':
    case 'ring':
      return 'circle';
    case 'dashboard':
    case 'gauge':
      return 'dashboard';
    default:
      return null;
  }
}

String? _parseProgressTone(Object? value) {
  if (value is! String) return null;
  switch (value.trim().toLowerCase()) {
    case 'good':
    case 'success':
    case 'positive':
    case 'ok':
      return 'good';
    case 'warn':
    case 'warning':
    case 'caution':
      return 'warn';
    case 'bad':
    case 'danger':
    case 'negative':
    case 'error':
      return 'bad';
    default:
      return null;
  }
}

class _ProgressThreshold {
  const _ProgressThreshold({required this.at, this.label, this.tone});

  final double at;
  final String? label;
  final String? tone;
}

class _ProgressStep {
  const _ProgressStep({required this.label, required this.at});

  final String label;
  final double at;
}

class _ProgressSegment {
  const _ProgressSegment({required this.value, this.label, required this.tone});

  final double value;
  final String? label;
  final String tone;
}

double _progressPlace(double? at, double? goal) {
  if (at == null || goal == null || goal <= 0) return 0;
  return (at / goal).clamp(0.0, 1.0);
}

double _progressTrackShare(
  double? value,
  double? goal,
  List<_ProgressStep> steps,
) {
  if (value == null || goal == null || goal <= 0) return 0;
  if (steps.length < 2) return (value / goal).clamp(0.0, 1.0);
  if (value <= steps.first.at) return 0;
  for (var k = 1; k < steps.length; k++) {
    if (value < steps[k].at) {
      final span = steps[k].at - steps[k - 1].at;
      if (span <= 0) return (k - 1) / (steps.length - 1);
      return ((k - 1) + (value - steps[k - 1].at) / span) / (steps.length - 1);
    }
  }
  return 1;
}

String _progressZoneTone(
  double? value,
  List<_ProgressThreshold> thresholds,
  String fallbackTone,
  double goal,
) {
  if (value == null) return fallbackTone;
  final toned = thresholds.where((t) => t.tone != null).toList();
  if (toned.isEmpty) return fallbackTone;
  var from = 0.0;
  String? last;
  for (final mark in toned) {
    final to = math.min(mark.at, goal);
    if (to <= from) continue;
    if (value <= to) return mark.tone!;
    from = to;
    last = mark.tone;
  }
  return last ?? fallbackTone;
}

String _formatProgressAmount(double? value, double? goal, String unit) {
  final left = value == null ? 'no data' : _formatChartValue(value, unit);
  if (goal == null) {
    return value == null ? 'no data / no data' : '$left / no data';
  }
  final plainGoal = _formatChartNumber(goal);
  final joinedGoal = _formatChartValue(goal, unit);
  if (unit.isEmpty ||
      (joinedGoal != plainGoal && joinedGoal != '$plainGoal $unit')) {
    return '$left / $joinedGoal';
  }
  final leftText = value == null ? 'no data' : _formatChartNumber(value);
  return '$leftText / $plainGoal $unit';
}

class _ProgressRingPainter extends CustomPainter {
  const _ProgressRingPainter({
    required this.dashboard,
    required this.share,
    required this.trackColor,
    required this.fillColor,
    required this.markColor,
    required this.marks,
    required this.segments,
  });

  final bool dashboard;
  final double share;
  final Color trackColor;
  final Color fillColor;
  final Color markColor;
  final List<double> marks;
  final List<({double share, Color color})> segments;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = 10.0;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - stroke) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final startAngle = dashboard ? (135 * math.pi / 180) : (-math.pi / 2);
    final totalSweep = dashboard ? (270 * math.pi / 180) : (2 * math.pi);

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, startAngle, totalSweep, false, trackPaint);

    if (segments.isNotEmpty) {
      var offset = 0.0;
      for (final seg in segments) {
        final next = (offset + seg.share).clamp(0.0, 1.0);
        final segSweep = (next - offset) * totalSweep;
        if (segSweep > 0) {
          final paint = Paint()
            ..color = seg.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..strokeCap = StrokeCap.butt;
          canvas.drawArc(
            rect,
            startAngle + offset * totalSweep,
            segSweep,
            false,
            paint,
          );
        }
        offset = next;
      }
    } else if (share > 0) {
      final fillPaint = Paint()
        ..color = fillColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, startAngle, totalSweep * share, false, fillPaint);
    }

    final markPaint = Paint()
      ..color = markColor
      ..strokeWidth = 2;
    for (final m in marks) {
      final angle = startAngle + totalSweep * m.clamp(0.0, 1.0);
      final p1 = Offset(
        center.dx + (radius - stroke / 2 - 2) * math.cos(angle),
        center.dy + (radius - stroke / 2 - 2) * math.sin(angle),
      );
      final p2 = Offset(
        center.dx + (radius + stroke / 2 + 2) * math.cos(angle),
        center.dy + (radius + stroke / 2 + 2) * math.sin(angle),
      );
      canvas.drawLine(p1, p2, markPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ProgressRingPainter oldDelegate) {
    if (dashboard != oldDelegate.dashboard ||
        share != oldDelegate.share ||
        trackColor != oldDelegate.trackColor ||
        fillColor != oldDelegate.fillColor ||
        markColor != oldDelegate.markColor ||
        marks.length != oldDelegate.marks.length ||
        segments.length != oldDelegate.segments.length) {
      return true;
    }
    for (var i = 0; i < marks.length; i++) {
      if (marks[i] != oldDelegate.marks[i]) return true;
    }
    for (var i = 0; i < segments.length; i++) {
      if (segments[i].share != oldDelegate.segments[i].share ||
          segments[i].color != oldDelegate.segments[i].color) {
        return true;
      }
    }
    return false;
  }
}

IconData? _genuiIcon(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'star':
      return Icons.star_outline;
    case 'flame':
      return Icons.local_fire_department_outlined;
    case 'pin':
      return Icons.place_outlined;
    case 'cal':
    case 'calendar':
      return Icons.calendar_today_outlined;
    case 'mail':
      return Icons.mail_outline;
    case 'check':
      return Icons.check_circle_outline;
    case 'globe':
      return Icons.language;
    case 'trophy':
      return Icons.emoji_events_outlined;
    case 'spark':
      return Icons.auto_awesome_outlined;
    case 'compass':
      return Icons.explore_outlined;
    case 'clock':
      return Icons.schedule;
    case 'food':
    case 'meal':
      return Icons.restaurant_outlined;
    case 'travel':
    case 'flight':
      return Icons.flight_outlined;
    default:
      return null;
  }
}

class _UpNextItem {
  const _UpNextItem({
    required this.date,
    required this.title,
    required this.kind,
    this.time,
    this.amount,
    this.source,
    this.state,
    this.stateText,
  });

  final DateTime date;
  final String title;
  final String kind;
  final String? time;
  final String? amount;
  final String? source;
  final String? state;
  final String? stateText;
}

const _upnextKindAliases = <String, String>{
  'flight': 'travel',
  'trip': 'travel',
  'train': 'travel',
  'appointment': 'medical',
  'dentist': 'medical',
  'doctor': 'medical',
  'order': 'delivery',
  'package': 'delivery',
  'parcel': 'delivery',
  'shopping': 'delivery',
  'payment': 'bill',
  'invoice': 'bill',
  'dinner': 'meal',
  'lunch': 'meal',
  'brunch': 'meal',
  'gym': 'fitness',
  'workout': 'fitness',
  'run': 'fitness',
  'wedding': 'celebration',
  'party': 'celebration',
  'concert': 'show',
  'event': 'show',
  'class': 'school',
};

String _upnextKind(String raw) {
  final word = raw.trim().toLowerCase();
  if (word.isEmpty) return 'general';
  return _upnextKindAliases[word] ?? word;
}

IconData _upnextKindIcon(String kind) {
  switch (kind) {
    case 'birthday':
      return Icons.cake_outlined;
    case 'bill':
      return Icons.receipt_long_outlined;
    case 'travel':
      return Icons.flight_outlined;
    case 'medical':
      return Icons.medical_services_outlined;
    case 'delivery':
      return Icons.local_shipping_outlined;
    case 'meal':
      return Icons.restaurant_outlined;
    case 'fitness':
      return Icons.fitness_center_outlined;
    case 'celebration':
      return Icons.celebration_outlined;
    case 'show':
      return Icons.confirmation_number_outlined;
    case 'school':
      return Icons.school_outlined;
    default:
      return Icons.event_outlined;
  }
}

IconData _weatherIcon(String condition) {
  final lower = condition.toLowerCase();
  if (lower.contains('storm') || lower.contains('thunder')) {
    return Icons.thunderstorm_outlined;
  }
  if (lower.contains('rain') || lower.contains('shower') || lower.contains('drizzle')) {
    return Icons.grain;
  }
  if (lower.contains('snow') || lower.contains('sleet')) {
    return Icons.ac_unit;
  }
  if (lower.contains('sun') || lower.contains('clear')) {
    return Icons.wb_sunny_outlined;
  }
  if (lower.contains('fog') || lower.contains('mist') || lower.contains('haze')) {
    return Icons.blur_on;
  }
  return Icons.wb_cloudy_outlined;
}

class _TimelineStop {
  const _TimelineStop({
    required this.title,
    this.time,
    this.place,
    this.note,
    this.icon,
  });

  final String title;
  final String? time;
  final String? place;
  final String? note;
  final IconData? icon;
}

String _formatHeatmapCell(double? value, String unit) {
  if (value == null) return '–';
  return _formatChartValue(value, unit);
}

DateTime? _parseIsoDate(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  if (trimmed.length != 10) return null;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(trimmed);
  if (match == null) return null;
  final y = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  final d = int.parse(match.group(3)!);
  final dt = DateTime(y, m, d);
  if (dt.year != y || dt.month != m || dt.day != d) return null;
  return dt;
}

String _isoDateKey(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

String? _parseHhmm(Object? value) {
  if (value is! String) return null;
  final s = value.trim();
  if (s.isEmpty || s.length > 40) return null;
  final match = RegExp(r'(?:T|^)(\d{1,2}):(\d{2})').firstMatch(s);
  if (match == null) return null;
  final h = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  if (h < 0 || h > 23 || m < 0 || m > 59) return null;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

class _CalendarEvent {
  const _CalendarEvent({
    required this.title,
    required this.start,
    this.end,
    this.place,
  });

  final String title;
  final String start;
  final String? end;
  final String? place;
}

class _FlipCardData {
  const _FlipCardData({required this.front, required this.back, this.imageHost});

  final String front;
  final String back;
  final String? imageHost;
}

class _FlipBlock extends StatefulWidget {
  const _FlipBlock({
    super.key,
    required this.title,
    required this.cards,
    required this.omitted,
  });

  final String title;
  final List<_FlipCardData> cards;
  final bool omitted;

  @override
  State<_FlipBlock> createState() => _FlipBlockState();
}

class _FlipBlockState extends State<_FlipBlock> {
  final Set<int> _flipped = <int>{};

  void _toggle(int index) {
    setState(() {
      if (!_flipped.remove(index)) {
        _flipped.add(index);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      key: const ValueKey('genui_flip_block'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(widget.title, style: theme.textTheme.titleMedium),
          ),
        for (var i = 0; i < widget.cards.length; i++)
          () {
            final card = widget.cards[i];
            final turned = _flipped.contains(i);
            final bg = turned ? scheme.primaryContainer : scheme.surfaceContainerLow;
            final fg = turned ? scheme.onPrimaryContainer : scheme.onSurface;
            final muted = turned ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
            return Padding(
              padding: EdgeInsets.only(
                bottom: i == widget.cards.length - 1 ? 0 : 8,
              ),
              child: Card(
                color: bg,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('genui_flip_card_$i'),
                  onTap: () => _toggle(i),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          turned
                              ? 'Answer'
                              : '${i + 1} of ${widget.cards.length}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: muted,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          turned ? card.back : card.front,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: fg,
                            fontWeight:
                                turned ? FontWeight.w500 : FontWeight.w600,
                          ),
                        ),
                        if (turned && card.imageHost != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: _buildRemoteImagePlaceholder(
                              context,
                              host: card.imageHost!,
                            ),
                          ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Text(
                              turned ? 'Tap to flip back' : 'Tap to flip',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: muted,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.refresh, size: 14, color: muted),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }(),
        if (widget.omitted)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Additional items omitted.'),
          ),
      ],
    );
  }
}

final _formulaIdPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,23}$');
const _formulaHelpers = <String>{
  'min',
  'max',
  'round',
  'abs',
  'if',
  'emi',
  'sip',
  'pct',
  'prepay_years',
  'prepay_interest',
  'balance',
  'principal_paid',
  'interest_paid',
  'sip_value',
};

bool _isValidFormulaId(String id) =>
    _formulaIdPattern.hasMatch(id) && !_formulaHelpers.contains(id);

final _formFieldIdPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_-]{0,39}$');
const _formReservedIds = <String>{'__proto__', 'constructor', 'prototype'};

class _IncludeBlock extends StatefulWidget {
  const _IncludeBlock({
    super.key,
    required this.id,
    required this.depth,
    required this.boardGeneration,
    required this.ancestors,
    required this.loadBoard,
    required this.markdown,
    required this.send,
    required this.onUnsupported,
  });

  final String id;
  final int depth;
  final int boardGeneration;
  final Set<String> ancestors;
  final Future<Map<String, dynamic>> Function(String) loadBoard;
  final Widget Function(String) markdown;
  final Future<void> Function(String)? send;
  final VoidCallback? onUnsupported;

  @override
  State<_IncludeBlock> createState() => _IncludeBlockState();
}

class _IncludeBlockState extends State<_IncludeBlock> {
  late Future<Map<String, dynamic>> _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _future = Future.sync(() => widget.loadBoard(widget.id));
  }

  @override
  void didUpdateWidget(covariant _IncludeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.loadBoard != widget.loadBoard) {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _future,
      builder: (builderContext, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError || snapshot.data?['blocks'] is! List) {
          return Text('Embedded board: ${widget.id}');
        }
        final childRenderer = _BoardRenderer(
          builderContext,
          widget.markdown,
          widget.send,
          boardGeneration: widget.boardGeneration,
          loadBoard: widget.loadBoard,
          ancestors: widget.ancestors,
          onIncludedUnsupported: widget.onUnsupported,
        );
        final content = childRenderer.blocks(snapshot.data!['blocks'], widget.depth + 1);
        if (childRenderer.hasUnsupported) {
          widget.onUnsupported?.call();
        }
        return Column(
          key: ValueKey('genui_include_block_${widget.id}'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: content,
        );
      },
    );
  }
}
