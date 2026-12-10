import 'package:flutter/material.dart';

/// The B2 design's colors ("Stage v2" board), as one theme extension so
/// every widget reads the same names the design uses.
///
/// Sources have their own colors (source 1 = VK, 2 and 3 for later sources);
/// violet is the library's own accent.
@immutable
class OwnColors extends ThemeExtension<OwnColors> {
  const OwnColors({
    required this.bg,
    required this.surface,
    required this.raised,
    required this.line,
    required this.text,
    required this.dim,
    required this.dim2,
    required this.hover,
    required this.accent,
    required this.accentStrong,
    required this.accentBg,
    required this.onAccent,
    required this.source1,
    required this.source2,
    required this.source3,
    required this.source4,
    required this.source5,
    required this.source6,
    required this.shadow,
    required this.isDark,
  });

  static const dark = OwnColors(
    bg: Color(0xFF0F1115),
    surface: Color(0xFF161920),
    raised: Color(0xFF1D212A),
    line: Color(0xFF262B36),
    text: Color(0xFFECEEF3),
    dim: Color(0xFFA2A8B6),
    dim2: Color(0xFF868D9C),
    hover: Color(0xFF1B1F28),
    accent: Color(0xFFA594FF),
    accentStrong: Color(0xFFBCAFFF),
    accentBg: Color(0xFF221D3D),
    onAccent: Color(0xFF0F1115),
    source1: Color(0xFF5B9BFF),
    source2: Color(0xFFFF8A5C),
    source3: Color(0xFF43C98F),
    source4: Color(0xFFF2C14E),
    source5: Color(0xFFE56BB5),
    source6: Color(0xFF4FD0E0),
    shadow: Color(0x80000000),
    isDark: true,
  );

  static const light = OwnColors(
    bg: Color(0xFFF4F5F8),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFFFFFFF),
    line: Color(0xFFE0E4EB),
    text: Color(0xFF151821),
    dim: Color(0xFF525A69),
    dim2: Color(0xFF646B7A),
    hover: Color(0xFFECEFF4),
    accent: Color(0xFF5B45D6),
    accentStrong: Color(0xFF4632B8),
    accentBg: Color(0xFFECE9FD),
    onAccent: Color(0xFFFFFFFF),
    source1: Color(0xFF2A68D8),
    source2: Color(0xFFC94F22),
    source3: Color(0xFF16875A),
    source4: Color(0xFF9A7000),
    source5: Color(0xFFB83B8A),
    source6: Color(0xFF0F7F93),
    shadow: Color(0x29151821),
    isDark: false,
  );

  final Color bg;
  final Color surface;
  final Color raised;
  final Color line;
  final Color text;
  final Color dim;
  final Color dim2;
  final Color hover;
  final Color accent;
  final Color accentStrong;
  final Color accentBg;
  final Color onAccent;

  /// Source colors: 1 is VK; 2 and 3 are for sources added later.
  final Color source1;
  final Color source2;
  final Color source3;
  final Color source4;
  final Color source5;
  final Color source6;

  /// The color of slot [slot], from 1; see `SourceInfo.color`.
  Color sourceColor(int slot) => switch ((slot - 1) % 6) {
    0 => source1,
    1 => source2,
    2 => source3,
    3 => source4,
    4 => source5,
    _ => source6,
  };
  final Color shadow;
  final bool isDark;

  /// The accent for text on the current row: the stronger one in dark.
  Color get currentText => isDark ? accentStrong : accent;

  /// The colors of the current theme; outside the app's theme (widget
  /// tests) the built-in set matching its brightness.
  static OwnColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<OwnColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  OwnColors copyWith() => this;

  @override
  OwnColors lerp(OwnColors? other, double t) =>
      t < 0.5 || other == null ? this : other;
}

/// The app's font. A `textStyle` given to a button or a theme replaces the
/// label style instead of adding to it, so it must name this family too, or
/// that text falls back to the system font.
const appFontFamily = 'Golos Text';

/// The app's theme for [colors]: Golos Text, the design's colors, and
/// Material widgets (sliders, menus, tooltips) dressed to match.
ThemeData buildTheme(OwnColors colors) {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: colors.accent,
        brightness: colors.isDark ? Brightness.dark : Brightness.light,
      ).copyWith(
        primary: colors.accent,
        onPrimary: colors.onAccent,
        secondary: colors.accent,
        surface: colors.surface,
        onSurface: colors.text,
        outline: colors.line,
        outlineVariant: colors.line,
        error: colors.isDark
            ? const Color(0xFFFF7A7A)
            : const Color(0xFFC62828),
      );
  final base = ThemeData(
    colorScheme: scheme,
    fontFamily: appFontFamily,
    scaffoldBackgroundColor: colors.bg,
    extensions: [colors],
    visualDensity: VisualDensity.standard,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: colors.text,
      displayColor: colors.text,
    ),
    dividerColor: colors.line,
    iconTheme: IconThemeData(color: colors.dim, size: 20),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(
        color: colors.text,
        borderRadius: BorderRadius.circular(6),
      ),
      textStyle: TextStyle(
        fontFamily: appFontFamily,
        color: colors.bg,
        fontSize: 12,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.raised,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.line),
      ),
      textStyle: TextStyle(
        fontFamily: appFontFamily,
        color: colors.text,
        fontSize: 14,
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 6,
      activeTrackColor: colors.accent,
      inactiveTrackColor: colors.line,
      // The saved part of a song on the seek bar.
      secondaryActiveTrackColor: colors.accent.withValues(alpha: 0.35),
      thumbColor: colors.text,
      overlayColor: colors.accent.withValues(alpha: 0.12),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      trackShape: const RoundedRectSliderTrackShape(),
      showValueIndicator: ShowValueIndicator.onDrag,
      valueIndicatorColor: colors.text,
      valueIndicatorTextStyle: TextStyle(
        fontFamily: appFontFamily,
        color: colors.bg,
        fontSize: 12,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: colors.text,
      // The app's font: a style given here replaces the theme's text font.
      contentTextStyle: TextStyle(
        fontFamily: appFontFamily,
        color: colors.bg,
        fontSize: 14,
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

/// The phone's new layout's colors (plan 17 B3, Design 2): Material 3's
/// baseline violet scheme, dark (as drawn in the mock-ups) and light, with
/// the surface tones listed explicitly so the screens use tones in place of
/// outlines. The PC's [buildTheme] and the phone's Classic layout do not use
/// it.
ColorScheme phoneColorScheme({required bool dark}) => dark
    ? const ColorScheme(
        brightness: Brightness.dark,
        primary: Color(0xFFD0BCFF),
        onPrimary: Color(0xFF381E72),
        primaryContainer: Color(0xFF4F378B),
        onPrimaryContainer: Color(0xFFEADDFF),
        secondary: Color(0xFFCCC2DC),
        onSecondary: Color(0xFF332D41),
        secondaryContainer: Color(0xFF4A4458),
        onSecondaryContainer: Color(0xFFE8DEF8),
        tertiary: Color(0xFFEFB8C8),
        onTertiary: Color(0xFF492532),
        tertiaryContainer: Color(0xFF633B48),
        onTertiaryContainer: Color(0xFFFFD8E4),
        error: Color(0xFFF2B8B5),
        onError: Color(0xFF601410),
        errorContainer: Color(0xFF8C1D18),
        onErrorContainer: Color(0xFFF9DEDC),
        surface: Color(0xFF141218),
        onSurface: Color(0xFFE6E0E9),
        onSurfaceVariant: Color(0xFFCAC4D0),
        surfaceDim: Color(0xFF141218),
        surfaceBright: Color(0xFF3B383E),
        surfaceContainerLowest: Color(0xFF0F0D13),
        surfaceContainerLow: Color(0xFF1D1B20),
        surfaceContainer: Color(0xFF211F26),
        surfaceContainerHigh: Color(0xFF2B2930),
        surfaceContainerHighest: Color(0xFF36343B),
        outline: Color(0xFF938F99),
        outlineVariant: Color(0xFF49454F),
        inverseSurface: Color(0xFFE6E0E9),
        onInverseSurface: Color(0xFF322F35),
        inversePrimary: Color(0xFF6750A4),
        shadow: Color(0xFF000000),
        scrim: Color(0xFF000000),
        surfaceTint: Color(0xFFD0BCFF),
      )
    : const ColorScheme(
        brightness: Brightness.light,
        primary: Color(0xFF6750A4),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFFEADDFF),
        onPrimaryContainer: Color(0xFF4F378B),
        secondary: Color(0xFF625B71),
        onSecondary: Color(0xFFFFFFFF),
        secondaryContainer: Color(0xFFE8DEF8),
        onSecondaryContainer: Color(0xFF4A4458),
        tertiary: Color(0xFF7D5260),
        onTertiary: Color(0xFFFFFFFF),
        tertiaryContainer: Color(0xFFFFD8E4),
        onTertiaryContainer: Color(0xFF633B48),
        error: Color(0xFFB3261E),
        onError: Color(0xFFFFFFFF),
        errorContainer: Color(0xFFF9DEDC),
        onErrorContainer: Color(0xFF8C1D18),
        surface: Color(0xFFFEF7FF),
        onSurface: Color(0xFF1D1B20),
        onSurfaceVariant: Color(0xFF49454F),
        surfaceDim: Color(0xFFDED8E1),
        surfaceBright: Color(0xFFFEF7FF),
        surfaceContainerLowest: Color(0xFFFFFFFF),
        surfaceContainerLow: Color(0xFFF7F2FA),
        surfaceContainer: Color(0xFFF3EDF7),
        surfaceContainerHigh: Color(0xFFECE6F0),
        surfaceContainerHighest: Color(0xFFE6E0E9),
        outline: Color(0xFF79747E),
        outlineVariant: Color(0xFFCAC4D0),
        inverseSurface: Color(0xFF322F35),
        onInverseSurface: Color(0xFFF5EFF7),
        inversePrimary: Color(0xFFD0BCFF),
        shadow: Color(0xFF000000),
        scrim: Color(0xFF000000),
        surfaceTint: Color(0xFF6750A4),
      );

/// The app's own color names filled from the phone's [scheme], so the
/// places shared with the PC (rows, pages, the player) take the new tones
/// without changes of their own. Source colors stay the app's.
OwnColors phoneOwnColors(ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  final sources = dark ? OwnColors.dark : OwnColors.light;
  return OwnColors(
    bg: scheme.surface,
    surface: scheme.surfaceContainer,
    raised: scheme.surfaceContainerHigh,
    line: scheme.outlineVariant,
    text: scheme.onSurface,
    dim: scheme.onSurfaceVariant,
    dim2: scheme.outline,
    hover: scheme.surfaceContainerHigh,
    accent: scheme.primary,
    // The strong accent for the current row's text: lighter in dark,
    // darker in light, as on the PC.
    accentStrong: scheme.onPrimaryContainer,
    accentBg: scheme.secondaryContainer,
    onAccent: scheme.onPrimary,
    source1: sources.source1,
    source2: sources.source2,
    source3: sources.source3,
    source4: sources.source4,
    source5: sources.source5,
    source6: sources.source6,
    shadow: sources.shadow,
    isDark: dark,
  );
}

/// The theme of the phone's new layout (plan 17 B3): the app's theme on
/// [phoneOwnColors], with Material 3's explicit [phoneColorScheme] in place
/// of one made from a seed, and menus, sheets and dialogs on tones without
/// outlines.
ThemeData buildPhoneTheme({required bool dark}) {
  final scheme = phoneColorScheme(dark: dark);
  final base = buildTheme(phoneOwnColors(scheme));
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 24),
    popupMenuTheme: base.popupMenuTheme.copyWith(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: scheme.onSurfaceVariant,
      dragHandleSize: const Size(32, 4),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    ),
  );
}

/// A stand-in tile for a song without a cover: two initials on a color
/// derived from [name] (album, else artist), as in the design.
({Color bg, Color fg, String initials}) standInTile(
  String name, {
  required bool dark,
}) {
  var hash = 0;
  for (final unit in name.codeUnits) {
    hash = (hash * 31 + unit) % 360;
  }
  final initials = name
      .split(RegExp(r'\s+'))
      .where(
        (w) => w.isNotEmpty && RegExp(r'[\p{L}]', unicode: true).hasMatch(w[0]),
      )
      .take(2)
      .map((w) => w[0].toUpperCase())
      .join();
  final hue = hash.toDouble();
  return dark
      ? (
          bg: HSLColor.fromAHSL(1, hue, 0.30, 0.24).toColor(),
          fg: HSLColor.fromAHSL(1, hue, 0.55, 0.80).toColor(),
          initials: initials,
        )
      : (
          bg: HSLColor.fromAHSL(1, hue, 0.45, 0.86).toColor(),
          fg: HSLColor.fromAHSL(1, hue, 0.45, 0.26).toColor(),
          initials: initials,
        );
}
