import 'package:flutter/material.dart';

import '../constants/colors.dart';

/// One choice in a [ChoiceTiles] row.
class ChoiceTileItem {
  /// The value saved (e.g. 'Female').
  final String value;
  final String emoji;

  /// Already translated.
  final String label;

  const ChoiceTileItem({
    required this.value,
    required this.emoji,
    required this.label,
  });
}

/// A row of big tap tiles (replaces a dropdown). The chosen tile glows and
/// bounces.
class ChoiceTiles extends StatelessWidget {
  final List<ChoiceTileItem> items;
  final String selected;
  final ValueChanged<String> onSelect;
  final Color textColor;
  final bool enabled;

  const ChoiceTiles({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelect,
    this.textColor = Colors.white,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: _ChoiceTile(
              item: items[i],
              selected: items[i].value == selected,
              textColor: textColor,
              onTap: enabled ? () => onSelect(items[i].value) : null,
            ),
          ),
        ],
      ],
    );
  }
}

class _ChoiceTile extends StatefulWidget {
  final ChoiceTileItem item;
  final bool selected;
  final Color textColor;
  final VoidCallback? onTap;

  const _ChoiceTile({
    required this.item,
    required this.selected,
    required this.textColor,
    required this.onTap,
  });

  @override
  State<_ChoiceTile> createState() => _ChoiceTileState();
}

class _ChoiceTileState extends State<_ChoiceTile>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bounce = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 420));

  // Pop up, dip, settle: a short bounce when the tile becomes the choice.
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 1.12)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 40),
    TweenSequenceItem(
        tween: Tween(begin: 1.12, end: 0.96)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 30),
    TweenSequenceItem(
        tween: Tween(begin: 0.96, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 30),
  ]).animate(_bounce);

  @override
  void didUpdateWidget(covariant _ChoiceTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _bounce.forward(from: 0);
  }

  @override
  void dispose() {
    _bounce.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sel = widget.selected;
    final c = widget.textColor;
    return Semantics(
      button: true,
      selected: sel,
      label: widget.item.label,
      excludeSemantics: true,
      child: ScaleTransition(
        scale: _scale,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            height: 108,
            decoration: BoxDecoration(
              color: sel
                  ? MitraColors.saffron.withValues(alpha: 0.18)
                  : c.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: sel ? MitraColors.saffron : c.withValues(alpha: 0.18),
                width: sel ? 2 : 1.5,
              ),
              // Glow around the chosen tile.
              boxShadow: sel
                  ? [
                      BoxShadow(
                        color: MitraColors.saffron.withValues(alpha: 0.55),
                        blurRadius: 18,
                        spreadRadius: 1,
                      ),
                    ]
                  : const [],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedScale(
                  scale: sel ? 1.15 : 1.0,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOutBack,
                  child: Text(widget.item.emoji,
                      style: const TextStyle(fontSize: 38)),
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      widget.item.label,
                      maxLines: 1,
                      style: TextStyle(
                        fontFamily: 'Mukta',
                        fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                        fontSize: 15,
                        color: c,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
