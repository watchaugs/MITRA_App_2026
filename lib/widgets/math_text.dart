// ═══════════════════════════════════════════════════════════════════════════
// MathText — quiz text with maths & chemistry, drawn by the app itself.
//
// Mirrors the dashboard's public/js/math-text.js line for line, so the
// dashboard preview matches the phone:
//   • Real characters show as they are: H₂O  x²  10⁻³  Fe³⁺  √2  ∛27  ½  π  45°
//   • Between $ … $ a small LaTeX subset is laid out:
//       $\frac{a+b}{2}$  $\sqrt{x+1}$  $\sqrt[3]{x}$  $x^{n+1}$  $a_{12}$
//       $\text{speed} = \frac{\text{distance}}{\text{time}}$
//       \times \div \pm \le \ge \ne \approx \pi \theta \Delta \to … (mathSymbols)
//     Anything else is shown as typed. "\$" is a plain dollar sign.
// No fonts, assets or packages are added, so this ships in a Shorebird patch.
// Text with no "$" goes straight to a plain Text (no extra cost).
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:math' as math;
import 'package:flutter/material.dart';

/// \command → character inside $ … $ (same table as the dashboard).
const Map<String, String> mathSymbols = {
  'times': '×',
  'div': '÷',
  'pm': '±',
  'mp': '∓',
  'cdot': '·',
  'le': '≤',
  'leq': '≤',
  'ge': '≥',
  'geq': '≥',
  'ne': '≠',
  'neq': '≠',
  'approx': '≈',
  'equiv': '≡',
  'infty': '∞',
  'pi': 'π',
  'theta': 'θ',
  'alpha': 'α',
  'beta': 'β',
  'gamma': 'γ',
  'delta': 'δ',
  'Delta': 'Δ',
  'lambda': 'λ',
  'mu': 'μ',
  'sigma': 'σ',
  'Sigma': 'Σ',
  'omega': 'ω',
  'Omega': 'Ω',
  'phi': 'φ',
  'rho': 'ρ',
  'angle': '∠',
  'degree': '°',
  'circ': '°',
  'to': '→',
  'rightarrow': '→',
  'leftarrow': '←',
  'rightleftharpoons': '⇌',
  'therefore': '∴',
  'because': '∵',
  'propto': '∝',
  'perp': '⊥',
  'parallel': '∥',
  'triangle': '△',
  'percent': '%',
};

const Map<String, String> _sup = {
  '0': '⁰',
  '1': '¹',
  '2': '²',
  '3': '³',
  '4': '⁴',
  '5': '⁵',
  '6': '⁶',
  '7': '⁷',
  '8': '⁸',
  '9': '⁹',
  '+': '⁺',
  '-': '⁻',
  '−': '⁻',
  '=': '⁼',
  '(': '⁽',
  ')': '⁾',
  'n': 'ⁿ',
  'i': 'ⁱ',
};
const Map<String, String> _sub = {
  '0': '₀',
  '1': '₁',
  '2': '₂',
  '3': '₃',
  '4': '₄',
  '5': '₅',
  '6': '₆',
  '7': '₇',
  '8': '₈',
  '9': '₉',
  '+': '₊',
  '-': '₋',
  '−': '₋',
  '=': '₌',
  '(': '₍',
  ')': '₎',
  'a': 'ₐ',
  'e': 'ₑ',
  'o': 'ₒ',
  'x': 'ₓ',
  'h': 'ₕ',
  'k': 'ₖ',
  'l': 'ₗ',
  'm': 'ₘ',
  'n': 'ₙ',
  'p': 'ₚ',
  's': 'ₛ',
  't': 'ₜ',
};

String? _mapAll(String s, Map<String, String> m) {
  final b = StringBuffer();
  for (final ch in s.runes.map(String.fromCharCode)) {
    final v = m[ch];
    if (v == null) return null;
    b.write(v);
  }
  return b.toString();
}

// ── $ … $ segments ─────────────────────────────────────────────────────────
class _Seg {
  final bool math;
  final String s;
  const _Seg(this.math, this.s);
}

List<_Seg> _segments(String t) {
  final out = <_Seg>[];
  final buf = StringBuffer();
  var i = 0;
  while (i < t.length) {
    if (t[i] == r'\' && i + 1 < t.length && t[i + 1] == r'$') {
      buf.write(r'$');
      i += 2;
      continue;
    }
    if (t[i] == r'$') {
      var j = i + 1;
      while (j < t.length && !(t[j] == r'$' && t[j - 1] != r'\')) {
        j++;
      }
      if (j < t.length && j > i + 1) {
        if (buf.isNotEmpty) {
          out.add(_Seg(false, buf.toString()));
          buf.clear();
        }
        out.add(_Seg(true, t.substring(i + 1, j)));
        i = j + 1;
        continue;
      }
    }
    buf.write(t[i]);
    i++;
  }
  if (buf.isNotEmpty) out.add(_Seg(false, buf.toString()));
  return out;
}

// ── the LaTeX subset ───────────────────────────────────────────────────────
abstract class _N {}

class _T extends _N {
  String v;
  _T(this.v);
}

class _Sup extends _N {
  final List<_N> b;
  final bool up;
  _Sup(this.b, this.up);
}

class _Frac extends _N {
  final List<_N> n, d;
  _Frac(this.n, this.d);
}

class _Sqrt extends _N {
  final List<_N>? i;
  final List<_N> b;
  _Sqrt(this.i, this.b);
}

class _Err extends _N {
  final String v;
  _Err(this.v);
}

class _Parser {
  final String s;
  int p = 0;
  _Parser(this.s);

  static final _letter = RegExp(r'[A-Za-z]');
  bool _isLetter(int i) => i < s.length && _letter.hasMatch(s[i]);
  bool _at(String c) => p < s.length && s[p] == c;

  void _pushText(List<_N> arr, String v) {
    if (v.isEmpty) return;
    if (arr.isNotEmpty && arr.last is _T) {
      (arr.last as _T).v += v;
    } else {
      arr.add(_T(v));
    }
  }

  void _add(List<_N> out, _N n) {
    if (n is _T) {
      _pushText(out, n.v);
    } else {
      out.add(n);
    }
  }

  _N _command() {
    if (p >= s.length) return _T(r'\');
    if (!_isLetter(p)) {
      final c = s[p++];
      if (c == ',' || c == ';' || c == ' ' || c == '!') return _T(' ');
      return _T(c); // \{ \} \$ \% \\ …
    }
    final nb = StringBuffer();
    while (_isLetter(p)) {
      nb.write(s[p++]);
    }
    final name = nb.toString();
    if (name == 'frac') {
      final n = _atom();
      final d = _atom();
      return _Frac(n, d);
    }
    if (name == 'sqrt') {
      List<_N>? idx;
      if (_at('[')) {
        p++;
        idx = _seq(']');
        if (_at(']')) p++;
      }
      return _Sqrt(idx, _atom());
    }
    if (name == 'text' || name == 'mathrm' || name == 'mbox') {
      if (!_at('{')) return _T('');
      var depth = 0;
      final v = StringBuffer();
      p++;
      while (p < s.length && !(s[p] == '}' && depth == 0)) {
        if (s[p] == '{') depth++;
        if (s[p] == '}') depth--;
        v.write(s[p++]);
      }
      if (_at('}')) p++;
      return _T(v.toString());
    }
    if (name == 'left' || name == 'right') return _T('');
    final sym = mathSymbols[name];
    if (sym != null) return _T(sym);
    return _Err('\\$name');
  }

  List<_N> _atom() {
    while (_at(' ')) {
      p++;
    }
    if (p >= s.length) return [];
    if (_at('{')) {
      p++;
      final b = _seq('}');
      if (_at('}')) p++;
      return b;
    }
    if (_at(r'\')) {
      p++;
      return [_command()];
    }
    return [_T(s[p++])];
  }

  List<_N> _seq(String? end) {
    final out = <_N>[];
    while (p < s.length && s[p] != end) {
      final c = s[p];
      if (c == '{') {
        p++;
        final g = _seq('}');
        if (_at('}')) p++;
        for (final n in g) {
          _add(out, n);
        }
        continue;
      }
      if (c == '^' || c == '_') {
        p++;
        out.add(_Sup(_atom(), c == '^'));
        continue;
      }
      if (c == r'\') {
        p++;
        _add(out, _command());
        continue;
      }
      if (c == '}') {
        p++;
        continue;
      }
      _pushText(out, c);
      p++;
    }
    return out;
  }

  List<_N> parse() => _seq(null);
}

// ── plain text (screen readers, captions in labels) ────────────────────────
String _plainNodes(List<_N> nodes) {
  final b = StringBuffer();
  for (final n in nodes) {
    if (n is _T) {
      b.write(n.v);
    } else if (n is _Err) {
      b.write(n.v);
    } else if (n is _Sup) {
      final v = _plainNodes(n.b);
      b.write(_mapAll(v, n.up ? _sup : _sub) ?? '${n.up ? '^' : '_'}($v)');
    } else if (n is _Frac) {
      b.write('(${_plainNodes(n.n)})/(${_plainNodes(n.d)})');
    } else if (n is _Sqrt) {
      final i = n.i == null ? '' : _plainNodes(n.i!);
      final root = i == '3'
          ? '∛'
          : i.isNotEmpty
              ? '${_mapAll(i, _sup) ?? i}√'
              : '√';
      b.write('$root(${_plainNodes(n.b)})');
    }
  }
  return b.toString();
}

/// [text] with every $ … $ flattened to one line of characters
/// ($\frac{a}{b}$ → (a)/(b), $x^{2}$ → x²). Use where a widget can't be drawn.
String mathPlain(String text) {
  if (!text.contains(r'$')) return text;
  return _segments(text)
      .map((s) => s.math ? _plainNodes(_Parser(s.s).parse()) : s.s)
      .join();
}

// ── drawing ─────────────────────────────────────────────────────────────────
bool _hasLayout(List<_N> nodes) =>
    nodes.any((n) => n is _Frac || n is _Sqrt || n is _Sup || n is _Err);

class _Painter {
  final TextStyle base; // resolved style of the whole text
  final Color color;
  _Painter(this.base) : color = base.color ?? Colors.black;

  double _fs(TextStyle st) => st.fontSize ?? 14;

  // Inner text of a laid-out piece. The surrounding Text already scales
  // WidgetSpans with the app's text size, so no second scaling here.
  Widget _rich(List<_N> nodes, TextStyle st,
          {TextAlign align = TextAlign.start}) =>
      Text.rich(TextSpan(children: _spans(nodes, st)),
          style: st,
          textAlign: align,
          softWrap: false,
          textScaler: TextScaler.noScaling);

  List<InlineSpan> _spans(List<_N> nodes, TextStyle st) =>
      [for (final n in nodes) _span(n, st)];

  InlineSpan _span(_N n, TextStyle st) {
    final fs = _fs(st);
    final line = math.max(1.0, fs * 0.07);
    if (n is _T) return TextSpan(text: n.v);
    if (n is _Err) return TextSpan(text: n.v);
    if (n is _Sup) {
      // Digits, signs, n: the real ² ₂ characters (best line spacing).
      final u = _hasLayout(n.b)
          ? null
          : _mapAll(_plainNodes(n.b), n.up ? _sup : _sub);
      if (u != null) return TextSpan(text: u);
      return WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: Transform.translate(
          offset: Offset(0, n.up ? -fs * 0.38 : fs * 0.22),
          child: _rich(n.b, st.copyWith(fontSize: fs * 0.7)),
        ),
      );
    }
    if (n is _Frac) {
      final small = st.copyWith(fontSize: fs * 0.82, height: 1.15);
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(
          padding:
              EdgeInsets.symmetric(horizontal: fs * 0.12, vertical: fs * 0.08),
          child: IntrinsicWidth(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _rich(n.n, small, align: TextAlign.center),
                Container(height: line, color: color),
                _rich(n.d, small, align: TextAlign.center),
              ],
            ),
          ),
        ),
      );
    }
    if (n is _Sqrt) {
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (n.i != null)
              Padding(
                padding: EdgeInsets.only(right: fs * 0.02),
                child: _rich(n.i!, st.copyWith(fontSize: fs * 0.55)),
              ),
            Text('√',
                style: st.copyWith(height: 1.1),
                textScaler: TextScaler.noScaling),
            Container(
              margin: EdgeInsets.only(top: fs * 0.14),
              padding: EdgeInsets.symmetric(horizontal: fs * 0.08),
              decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: color, width: line))),
              child: _rich(n.b, st.copyWith(height: 1.15)),
            ),
          ],
        ),
      );
    }
    return const TextSpan();
  }
}

/// Drop-in for [Text] for quiz questions, options and explanations.
class MathText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  const MathText(this.text,
      {super.key, this.style, this.textAlign, this.maxLines, this.overflow});

  @override
  Widget build(BuildContext context) {
    if (!text.contains(r'$')) {
      return Text(text,
          style: style,
          textAlign: textAlign,
          maxLines: maxLines,
          overflow: overflow);
    }
    final segs = _segments(text);
    if (!segs.any((s) => s.math)) {
      // Only escaped "\$" dollars: plain text.
      return Text(segs.map((s) => s.s).join(),
          style: style,
          textAlign: textAlign,
          maxLines: maxLines,
          overflow: overflow);
    }
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final painter = _Painter(resolved);
    return Text.rich(
      TextSpan(children: [
        for (final s in segs)
          if (s.math)
            TextSpan(children: painter._spans(_Parser(s.s).parse(), resolved))
          else
            TextSpan(text: s.s),
      ]),
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: overflow,
      semanticsLabel: mathPlain(text),
    );
  }
}
