/// Небольшой показ Markdown для ответов агента: заголовки, списки, код,
/// таблицы, жирный, ссылки. Картинки из сети не загружаются.
library;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/palette.dart';
import '../widgets/glass.dart';

class AgentMarkdown extends StatefulWidget {
  const AgentMarkdown(this.text, {super.key, this.muted = false, required this.onLink});
  final String text;
  final bool muted;
  final void Function(String url) onLink;

  @override
  State<AgentMarkdown> createState() => _AgentMarkdownState();
}

class _AgentMarkdownState extends State<AgentMarkdown> {
  final _taps = <TapGestureRecognizer>[];

  void _drop() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  static final _inline = RegExp(
    r'`([^`\n]+)`|\*\*(.+?)\*\*|__(.+?)__|(?<![\w*])\*([^*\n]+)\*(?!\w)|\[([^\]\n]+)\]\((\S+?)\)|(https?://[^\s<>)\]]+)',
  );

  List<InlineSpan> _spans(String s, TextStyle st, GlassPalette p) {
    final out = <InlineSpan>[];
    var at = 0;
    for (final m in _inline.allMatches(s)) {
      if (m.start > at) out.add(TextSpan(text: s.substring(at, m.start)));
      at = m.end;
      if (m[1] != null) {
        out.add(
          TextSpan(
            text: m[1],
            style: TextStyle(fontFamily: kMonoFont, fontFamilyFallback: kMonoFallback, backgroundColor: p.glassFill),
          ),
        );
      } else if (m[2] != null || m[3] != null) {
        out.add(
          TextSpan(
            children: _spans(m[2] ?? m[3]!, st, p),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      } else if (m[4] != null) {
        out.add(TextSpan(text: m[4], style: const TextStyle(fontStyle: FontStyle.italic)));
      } else {
        final url = m[6] ?? m[7]!;
        final web = url.startsWith('http://') || url.startsWith('https://');
        TapGestureRecognizer? tap;
        if (web) _taps.add(tap = TapGestureRecognizer()..onTap = () => widget.onLink(url));
        out.add(
          TextSpan(
            text: m[5] ?? url,
            recognizer: tap,
            style: web ? TextStyle(color: p.accent, decoration: TextDecoration.underline) : null,
          ),
        );
      }
    }
    if (at < s.length) out.add(TextSpan(text: s.substring(at)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    _drop();
    final p = GlassScope.paletteOf(context);
    final st = TextStyle(fontSize: 14, height: 1.4, color: widget.muted ? p.textMuted : p.text);
    final out = <Widget>[];
    final para = <String>[];
    void text(String s, {TextStyle? style, double left = 0, String? mark, double top = 4}) {
      final w = Text.rich(TextSpan(children: _spans(s, st, p)), style: style ?? st);
      out.add(
        Padding(
          padding: EdgeInsets.only(left: left, top: out.isEmpty ? 0 : top),
          child: mark == null
              ? w
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$mark ', style: st),
                    Expanded(child: w),
                  ],
                ),
        ),
      );
    }

    void flush() {
      if (para.isEmpty) return;
      text(para.join('\n'), top: 8);
      para.clear();
    }

    void code(String s) => out.add(
      Padding(
        padding: EdgeInsets.only(top: out.isEmpty ? 0 : 8),
        child: AgentCode(s),
      ),
    );

    final lines = widget.text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final t = l.trimLeft();
      if (t.startsWith('```')) {
        flush();
        final body = <String>[];
        for (i++; i < lines.length && !lines[i].trimLeft().startsWith('```'); i++) {
          body.add(lines[i]);
        }
        code(body.join('\n'));
        continue;
      }
      if (t.startsWith('|') && t.trimRight().endsWith('|')) {
        flush();
        final rows = <String>[];
        for (; i < lines.length && lines[i].trimLeft().startsWith('|'); i++) {
          rows.add(lines[i].trim());
        }
        i--;
        code(rows.join('\n'));
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)').firstMatch(t);
      final li = RegExp(r'^([-*+]|\d+[.)])\s+(.*)').firstMatch(t);
      if (t.isEmpty) {
        flush();
      } else if (h != null) {
        flush();
        text(
          h[2]!,
          top: 10,
          style: st.copyWith(fontSize: h[1]!.length <= 2 ? 16 : 14.5, fontWeight: FontWeight.w800),
        );
      } else if (li != null) {
        flush();
        text(li[2]!, left: (l.length - t.length).clamp(0, 12) * 4.0, mark: li[1]!.length > 1 ? li[1] : '•');
      } else {
        para.add(l);
      }
    }
    flush();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: out);
  }
}

/// Моноширинный блок: код, вывод команды.
class AgentCode extends StatelessWidget {
  const AgentCode(this.text, {super.key, this.maxHeight = 240});
  final String text;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: p.glassFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.glassBorder),
      ),
      child: SingleChildScrollView(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(
            text,
            style: TextStyle(
              fontFamily: kMonoFont,
              fontFamilyFallback: kMonoFallback,
              fontSize: 12,
              height: 1.35,
              color: p.text,
            ),
          ),
        ),
      ),
    );
  }
}
