// ═══════════════════════════════════════════════════════════════════════════
// Privacy Policy / Terms of Service screen.
// Shows the version PUBLISHED from the dashboard (Legal & Compliance →
// Policies) in the student's app language — English when that language isn't
// published — and the built-in text (config/legal_config.dart) until the first
// publish or when it has never been readable on this phone.
// Text format from the dashboard: "## " heading, "- " bullet,
// "- a | b | c" table row, other lines are paragraphs.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../constants/colors.dart';
import '../../providers/translation_provider.dart';
import '../../providers/tr_ext.dart';
import '../../services/legal_policy_service.dart';

class PublishedPolicyScreen extends ConsumerStatefulWidget {
  final String doc; // 'privacy' | 'terms'
  final String title;
  final String fallbackBody;
  final String fallbackUrl;
  const PublishedPolicyScreen({
    super.key,
    required this.doc,
    required this.title,
    required this.fallbackBody,
    required this.fallbackUrl,
  });

  @override
  ConsumerState<PublishedPolicyScreen> createState() =>
      _PublishedPolicyScreenState();
}

class _PublishedPolicyScreenState extends ConsumerState<PublishedPolicyScreen> {
  static const _rtl = {'ur', 'ks', 'sd'};
  String? _lang;
  Future<PublishedPolicy?>? _future;

  Future<PublishedPolicy?> _load(String lang) {
    if (_lang != lang || _future == null) {
      _lang = lang;
      _future = LegalPolicyService.load(widget.doc, lang);
    }
    return _future!;
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final lang = ref.watch(translationProvider).langCode;
    return FutureBuilder<PublishedPolicy?>(
      future: _load(lang),
      builder: (context, snap) {
        final loading = snap.connectionState != ConnectionState.done;
        final pub = snap.data;
        // External page: the official link set on the dashboard, else the
        // published web page in this language, else the built-in link.
        final url = pub == null
            ? widget.fallbackUrl
            : (pub.externalUrl.isNotEmpty
                ? pub.externalUrl
                : '${widget.fallbackUrl}?lang=${pub.lang}');
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            iconTheme: IconThemeData(color: onSurface),
            title: Text(widget.title,
                style: TextStyle(
                    fontFamily: 'Baloo2',
                    fontWeight: FontWeight.w800,
                    color: onSurface)),
            actions: [
              IconButton(
                tooltip: context.tr(
                    ref, 'legal_open_official_page', 'Open official page'),
                icon: Icon(Icons.open_in_new, color: onSurface),
                onPressed: () => _open(url),
              ),
            ],
          ),
          body: SafeArea(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(MitraSpacing.lg),
                    child: pub == null
                        ? _para(widget.fallbackBody, onSurface)
                        : Directionality(
                            textDirection: _rtl.contains(pub.lang)
                                ? TextDirection.rtl
                                : TextDirection.ltr,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  context.trp(ref, 'legal_version_line',
                                      'Version {v}', {'v': '${pub.version}'}),
                                  style: TextStyle(
                                      fontFamily: 'Mukta',
                                      fontSize: 12,
                                      color: onSurface.withValues(alpha: 0.6)),
                                ),
                                const SizedBox(height: 8),
                                ..._blocks(pub.text, onSurface),
                              ],
                            ),
                          ),
                  ),
          ),
        );
      },
    );
  }

  Widget _para(String text, Color onSurface) => Text(
        text,
        style: TextStyle(
            fontFamily: 'Mukta',
            fontSize: 14,
            height: 1.5,
            color: onSurface.withValues(alpha: 0.85)),
      );

  List<Widget> _blocks(String text, Color onSurface) {
    final out = <Widget>[];
    final lines = text.replaceAll('\r', '').split('\n');
    final bullet = RegExp(r'^\s*-\s+');
    final heading = RegExp(r'^\s*##\s+');
    var i = 0;
    while (i < lines.length) {
      final line = lines[i];
      if (line.trim().isEmpty) {
        i++;
        continue;
      }
      if (heading.hasMatch(line)) {
        out.add(Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 6),
          child: Text(line.replaceFirst(heading, '').trim(),
              style: TextStyle(
                  fontFamily: 'Baloo2',
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: onSurface)),
        ));
        i++;
        continue;
      }
      if (bullet.hasMatch(line)) {
        final items = <String>[];
        while (i < lines.length && bullet.hasMatch(lines[i])) {
          items.add(lines[i].replaceFirst(bullet, ''));
          i++;
        }
        final isTable =
            items.length > 1 && items.every((x) => x.contains(' | '));
        if (isTable) {
          out.add(_table(items, onSurface));
        } else {
          for (final x in items) {
            out.add(Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _para('•  ', onSurface),
                  Expanded(child: _para(x, onSurface)),
                ],
              ),
            ));
          }
        }
        continue;
      }
      final para = <String>[];
      while (i < lines.length &&
          lines[i].trim().isNotEmpty &&
          !heading.hasMatch(lines[i]) &&
          !bullet.hasMatch(lines[i])) {
        para.add(lines[i].trim());
        i++;
      }
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _para(para.join('\n'), onSurface),
      ));
    }
    return out;
  }

  Widget _table(List<String> rows, Color onSurface) {
    final border = onSurface.withValues(alpha: 0.2);
    final cells = rows.map((r) => r.split(' | ').map((c) => c.trim()).toList());
    final width = cells.map((c) => c.length).reduce((a, b) => a > b ? a : b);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          border: TableBorder.all(color: border),
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: [
            for (final (r, row) in cells.indexed)
              TableRow(children: [
                for (var c = 0; c < width; c++)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Text(c < row.length ? row[c] : '',
                          style: TextStyle(
                              fontFamily: 'Mukta',
                              fontSize: 13,
                              fontWeight:
                                  r == 0 ? FontWeight.w700 : FontWeight.w400,
                              color: onSurface.withValues(alpha: 0.85))),
                    ),
                  ),
              ]),
          ],
        ),
      ),
    );
  }
}
