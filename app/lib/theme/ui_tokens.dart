import 'package:material_ui/material_ui.dart';

// Centralized dark-room workstation design tokens:
// - 4 tonal surface tiers + subtle semantic tints (eliminating ad-hoc hex sprawl);
// - WCAG AA (>= 4.5:1) verified text and CTA contrast pairs;
// - 5-step typography scale (>= 12px) with default tabular figures so dynamic metrics never jitter;
// - Flush-left compact slider aligning thumb/track directly to panel left/right alignment rails.
abstract final class UiTokens {
  static const List<String> fontFallback = [
    'Segoe UI',
    'Microsoft YaHei UI',
    'PingFang SC',
    'Noto Sans CJK SC',
  ];

  static const List<FontFeature> tabularFigures = [FontFeature.tabularFigures()];

  // 4-tier dark-room surface hierarchy
  static const Color bgCanvas = Color(0xFF080A0D);
  static const Color bgWorkspace = Color(0xFF0E1116);
  static const Color bgPanel = Color(0xFF141820);
  static const Color bgElevated = Color(0xFF1C222D);

  // Subtle semantic container fills (borderless tonal separation)
  static const Color bgAccentSubtle = Color(0xFF132A3A);
  static const Color bgWarnSubtle = Color(0xFF261E12);
  static const Color bgDangerSubtle = Color(0xFF2A1619);
  static const Color bgScrim = Color(0xDB080A0D);

  // Disciplined border palette
  static const Color borderSubtle = Color(0xFF262C38);
  static const Color borderActive = Color(0xFF38BDF8);
  static const Color borderWarn = Color(0xFF6B4F1D);
  static const Color borderDanger = Color(0xFFB91C1C);

  // WCAG AA+ verified foregrounds on dark surfaces
  static const Color textPrimary = Color(0xFFE2E8F0);
  static const Color textSecondary = Color(0xFFB8C2D0);
  static const Color textMuted = Color(0xFF94A3B8);
  static const Color accent = Color(0xFF38BDF8);
  static const Color accentBright = Color(0xFF7DD3FC);
  static const Color primaryCtaBg = Color(0xFF38BDF8);
  static const Color primaryCtaFg = Color(0xFF06131F); // 8.86:1 contrast ratio
  static const Color success = Color(0xFF4ADE80);
  static const Color warning = Color(0xFFFCD34D);
  static const Color danger = Color(0xFFFCA5A5);
  static const Color dangerStrong = Color(0xFFDC2626);

  // 5-step type scale (strictly >= 12px, integer steps only)
  static const double fsXs = 12.0;
  static const double fsSm = 13.0;
  static const double fsMd = 14.0;
  static const double fsLg = 16.0;
  static const double fsXl = 18.0;

  // 3-step corner radius scale
  static const double rSm = 4.0;
  static const double rMd = 6.0;
  static const double rLg = 10.0;

  // Minimum ergonomic desktop hit-target size (>= 24px WCAG 2.2 AA floor)
  static const Size compactButtonMinSize = Size(32, 28);

  static TextStyle monoStyle({
    double fontSize = fsXs,
    FontWeight fontWeight = FontWeight.w600,
    Color color = textPrimary,
  }) =>
      TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        fontFamily: 'Consolas',
        fontFamilyFallback: fontFallback,
        fontFeatures: tabularFigures,
        color: color,
      );

  static ThemeData buildDarkTheme() {
    const scheme = ColorScheme.dark(
      primary: accent,
      onPrimary: primaryCtaFg,
      primaryContainer: bgAccentSubtle,
      onPrimaryContainer: textPrimary,
      secondary: accentBright,
      onSecondary: primaryCtaFg,
      secondaryContainer: bgElevated,
      onSecondaryContainer: textPrimary,
      surface: bgPanel,
      onSurface: textPrimary,
      onSurfaceVariant: textSecondary,
      outline: borderSubtle,
      outlineVariant: borderSubtle,
      error: danger,
      onError: primaryCtaFg,
    );

    const baseTabular = TextStyle(
      fontFamily: 'Segoe UI',
      fontFamilyFallback: fontFallback,
      fontFeatures: tabularFigures,
    );
    final baseTextTheme = ThemeData.dark(useMaterial3: true)
        .textTheme
        .apply(
          fontFamily: 'Segoe UI',
          fontFamilyFallback: fontFallback,
          bodyColor: textPrimary,
          displayColor: textPrimary,
        )
        .copyWith(
          titleLarge: baseTabular.copyWith(fontSize: fsXl, fontWeight: FontWeight.w700, color: textPrimary),
          titleMedium: baseTabular.copyWith(fontSize: fsLg, fontWeight: FontWeight.w700, color: textPrimary),
          titleSmall: baseTabular.copyWith(fontSize: fsMd, fontWeight: FontWeight.w700, color: textPrimary),
          bodyLarge: baseTabular.copyWith(fontSize: fsMd, color: textPrimary),
          bodyMedium: baseTabular.copyWith(fontSize: fsSm, color: textPrimary),
          bodySmall: baseTabular.copyWith(fontSize: fsXs, color: textSecondary),
          labelLarge: baseTabular.copyWith(fontSize: fsSm, fontWeight: FontWeight.w600, color: textPrimary),
          labelMedium: baseTabular.copyWith(fontSize: fsXs, fontWeight: FontWeight.w600, color: textSecondary),
          labelSmall: baseTabular.copyWith(fontSize: fsXs, color: textMuted),
        );

    final compactShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(rMd),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: bgWorkspace,
      fontFamilyFallback: fontFallback,
      textTheme: baseTextTheme,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryCtaBg,
          foregroundColor: primaryCtaFg,
          disabledBackgroundColor: bgElevated,
          disabledForegroundColor: textMuted,
          minimumSize: compactButtonMinSize,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          shape: compactShape,
          textStyle: baseTabular.copyWith(fontSize: fsSm, fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: textPrimary,
          side: const BorderSide(color: borderSubtle),
          minimumSize: compactButtonMinSize,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          shape: compactShape,
          textStyle: baseTabular.copyWith(fontSize: fsXs, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accentBright,
          minimumSize: compactButtonMinSize,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          shape: compactShape,
          textStyle: baseTabular.copyWith(fontSize: fsXs, fontWeight: FontWeight.w600),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          visualDensity: VisualDensity.compact,
          minimumSize: const WidgetStatePropertyAll(Size(36, 28)),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
          shape: WidgetStatePropertyAll(compactShape),
          side: const WidgetStatePropertyAll(BorderSide(color: borderSubtle)),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return bgAccentSubtle;
            return bgPanel;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return accentBright;
            return textSecondary;
          }),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: bgPanel,
        selectedColor: bgAccentSubtle,
        disabledColor: bgWorkspace,
        side: const BorderSide(color: borderSubtle),
        shape: compactShape,
        labelStyle: const TextStyle(
          fontSize: fsXs,
          fontFamily: 'Segoe UI',
          fontFamilyFallback: fontFallback,
          color: textSecondary,
          fontFeatures: tabularFigures,
        ),
        secondaryLabelStyle: const TextStyle(
          fontSize: fsXs,
          fontFamily: 'Segoe UI',
          fontFamilyFallback: fontFallback,
          color: accentBright,
          fontWeight: FontWeight.w600,
          fontFeatures: tabularFigures,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 3.0,
        overlayShape: SliderComponentShape.noOverlay,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.0),
        trackShape: const FlushSliderTrackShape(),
        activeTrackColor: accent,
        inactiveTrackColor: bgElevated,
        thumbColor: accentBright,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: bgPanel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(rLg),
          side: const BorderSide(color: borderSubtle),
        ),
      ),
    );
  }
}

// Removes default 24px horizontal overlay inset so slider tracks and thumbs align flush
// with sibling labels, switches, and dropdowns inside narrow inspector columns.
class FlushSliderTrackShape extends RoundedRectSliderTrackShape {
  const FlushSliderTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final trackHeight = sliderTheme.trackHeight ?? 3.0;
    const thumbPad = 6.0;
    final trackLeft = offset.dx + thumbPad;
    final trackTop = offset.dy + (parentBox.size.height - trackHeight) * 0.5;
    final trackWidth = (parentBox.size.width - thumbPad * 2).clamp(1.0, double.infinity);
    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, trackHeight);
  }
}

// Paints a continuous color gradient along the slider rail (e.g. Cool->Warm WB Temperature,
// Green->Magenta Tint) so color direction is communicated visually instead of wordy text.
class GradientSliderTrackShape extends FlushSliderTrackShape {
  const GradientSliderTrackShape(this.colors);

  final List<Color> colors;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(rect.height));
    final paint = Paint()
      ..shader = LinearGradient(colors: colors).createShader(rect);
    context.canvas.drawRRect(rrect, paint);
  }
}

class CompactParamSlider extends StatelessWidget {
  const CompactParamSlider({
    super.key,
    this.sliderKey,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.trackGradientColors,
    this.onDoubleTapReset,
    required this.onChanged,
  });

  final Key? sliderKey;
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final List<Color>? trackGradientColors;
  final VoidCallback? onDoubleTapReset;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    Widget slider = Slider(
      key: sliderKey,
      min: min,
      max: max,
      divisions: divisions,
      value: value.clamp(min, max),
      onChanged: onChanged,
    );
    if (trackGradientColors != null && trackGradientColors!.length >= 2) {
      slider = SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 4.0,
          trackShape: GradientSliderTrackShape(trackGradientColors!),
        ),
        child: slider,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Column(
        children: [
          ExcludeSemantics(
            child: GestureDetector(
              onDoubleTap: onDoubleTapReset,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: UiTokens.fsXs,
                        color: UiTokens.textSecondary,
                        fontFeatures: UiTokens.tabularFigures,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    valueText,
                    style: const TextStyle(
                      fontSize: UiTokens.fsXs,
                      fontWeight: FontWeight.w600,
                      color: UiTokens.textPrimary,
                      fontFeatures: UiTokens.tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Semantics(
            label: label,
            value: valueText,
            child: SizedBox(height: 22, child: slider),
          ),
        ],
      ),
    );
  }
}
