import 'package:flutter/material.dart';

/// Renders the markdown the assistant writes: headings, bullet and numbered
/// lists, **bold**, *italic* and `code`.
class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown(this.text, {super.key, this.color = const Color(0xFF1F2937)});

  final String text;
  final Color color;

  static final _heading = RegExp(r'^#{1,6}\s+(.*)$');
  static final _bullet = RegExp(r'^[•\-*]\s+(.*)$');
  static final _numbered = RegExp(r'^(\d{1,2})[.)]\s+(.*)$');
  // A line that is only bold text is used as a heading.
  static final _boldLine = RegExp(r'^\*\*([^*]+)\*\*:?$');
  static final _inline = RegExp(
      r'\*\*(.+?)\*\*|`([^`]+)`|\*([^*\s][^*]*)\*|(?<![A-Za-z0-9])_([^_]+)_(?![A-Za-z0-9])');

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(color: color, fontSize: 14, height: 1.5);
    final blocks = <Widget>[];
    var gap = false;

    void add(Widget block, {double top = 3}) {
      blocks.add(Padding(
        padding: EdgeInsets.only(
            top: blocks.isEmpty ? 0 : (gap ? 10 : top)),
        child: block,
      ));
      gap = false;
    }

    Widget rich(String value, [TextStyle? style]) => Text.rich(
          TextSpan(children: _spans(value)),
          style: style ?? base,
        );

    Widget item(String marker, String value) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 20, child: Text(marker, style: base)),
            Expanded(child: rich(value)),
          ],
        );

    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) {
        gap = true;
        continue;
      }
      final heading =
          _heading.firstMatch(line) ?? _boldLine.firstMatch(line);
      final bullet = _bullet.firstMatch(line);
      final numbered = _numbered.firstMatch(line);
      if (heading != null) {
        add(
          rich(heading.group(1)!,
              base.copyWith(fontSize: 15, fontWeight: FontWeight.w700)),
          top: 10,
        );
      } else if (bullet != null) {
        add(item('•', bullet.group(1)!));
      } else if (numbered != null) {
        add(item('${numbered.group(1)}.', numbered.group(2)!));
      } else {
        add(rich(line));
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: blocks,
    );
  }

  List<InlineSpan> _spans(String value) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _inline.allMatches(value)) {
      if (m.start > last) {
        spans.add(TextSpan(text: value.substring(last, m.start)));
      }
      if (m.group(1) != null) {
        spans.add(TextSpan(
            text: m.group(1),
            style: const TextStyle(fontWeight: FontWeight.w700)));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(
            text: m.group(2),
            style: const TextStyle(fontFamily: 'monospace')));
      } else {
        spans.add(TextSpan(
            text: m.group(3) ?? m.group(4),
            style: const TextStyle(fontStyle: FontStyle.italic)));
      }
      last = m.end;
    }
    if (last < value.length) {
      spans.add(TextSpan(text: value.substring(last)));
    }
    return spans;
  }
}
