import 'package:material_ui/material_ui.dart';

/// Five stars for an iTunes rating (0-100, 20 per star, 10 = half star).
/// A computed rating (inherited from the album rating) is drawn muted, as iTunes does.
class StarRating extends StatelessWidget {
  const StarRating({super.key, required this.value, this.computed = false, this.size = 14, this.onChanged});

  final int value;
  final bool computed;
  final double size;

  /// Called with the new rating when a star is clicked. Clicking the current
  /// rating clears it. Null makes the stars read-only.
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = computed ? scheme.outline : scheme.primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 5; i++)
          _star(i, color, scheme.outlineVariant),
      ],
    );
  }

  Widget _star(int i, Color on, Color off) {
    final full = value >= (i + 1) * 20;
    final half = !full && value >= i * 20 + 10;
    final icon = Icon(
      full ? Icons.star_rounded : (half ? Icons.star_half_rounded : Icons.star_outline_rounded),
      size: size,
      color: full || half ? on : off,
    );
    final cb = onChanged;
    if (cb == null) return icon;
    final target = (i + 1) * 20;
    return InkWell(
      borderRadius: BorderRadius.circular(size),
      onTap: () => cb(value == target && !computed ? 0 : target),
      child: Padding(padding: const EdgeInsets.all(2), child: icon),
    );
  }
}
