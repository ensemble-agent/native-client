import 'package:flutter/material.dart';

class EnsembleTokens extends ThemeExtension<EnsembleTokens> {
  const EnsembleTokens({
    required this.bg,
    required this.sidebar,
    required this.surface,
    required this.surfaceHover,
    required this.popover,
    required this.border,
    required this.text,
    required this.textSecondary,
    required this.textMuted,
    required this.codeBg,
    required this.codeHeader,
    required this.isDark,
  });

  final Color bg;
  final Color sidebar;
  final Color surface;
  final Color surfaceHover;
  final Color popover;
  final Color border;
  final Color text;
  final Color textSecondary;
  final Color textMuted;
  final Color codeBg;
  final Color codeHeader;
  final bool isDark;

  static const Color ink = Color(0xFF090D16);
  static const Color night = Color(0xFF111827);
  static const Color mint = Color(0xFF10B981);
  static const Color cyan = Color(0xFF06B6D4);
  static const Color indigo = Color(0xFF6366F1);

  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [mint, cyan, indigo],
  );

  static const light = EnsembleTokens(
    bg: Color(0xFFFFFFFF),
    sidebar: Color(0xFFF9F9F9),
    surface: Color(0xFFF4F4F4),
    surfaceHover: Color(0xFFECECEC),
    popover: Color(0xFFFFFFFF),
    border: Color(0x14000000),
    text: Color(0xFF0D0D0D),
    textSecondary: Color(0xFF5D5D5D),
    textMuted: Color(0xFF8F8F8F),
    codeBg: Color(0xFFF9F9F9),
    codeHeader: Color(0xFFEFEFEF),
    isDark: false,
  );

  static const dark = EnsembleTokens(
    bg: Color(0xFF212121),
    sidebar: Color(0xFF171717),
    surface: Color(0xFF2F2F2F),
    surfaceHover: Color(0xFF3A3A3A),
    popover: Color(0xFF2F2F2F),
    border: Color(0x17FFFFFF),
    text: Color(0xFFECECEC),
    textSecondary: Color(0xFFB4B4B4),
    textMuted: Color(0xFF8E8E8E),
    codeBg: Color(0xFF0D0D0D),
    codeHeader: Color(0xFF1E1E1E),
    isDark: true,
  );

  @override
  EnsembleTokens copyWith({
    Color? bg,
    Color? sidebar,
    Color? surface,
    Color? surfaceHover,
    Color? popover,
    Color? border,
    Color? text,
    Color? textSecondary,
    Color? textMuted,
    Color? codeBg,
    Color? codeHeader,
    bool? isDark,
  }) {
    return EnsembleTokens(
      bg: bg ?? this.bg,
      sidebar: sidebar ?? this.sidebar,
      surface: surface ?? this.surface,
      surfaceHover: surfaceHover ?? this.surfaceHover,
      popover: popover ?? this.popover,
      border: border ?? this.border,
      text: text ?? this.text,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      codeBg: codeBg ?? this.codeBg,
      codeHeader: codeHeader ?? this.codeHeader,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  EnsembleTokens lerp(ThemeExtension<EnsembleTokens>? other, double t) {
    if (other is! EnsembleTokens) return this;
    return EnsembleTokens(
      bg: Color.lerp(bg, other.bg, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceHover: Color.lerp(surfaceHover, other.surfaceHover, t)!,
      popover: Color.lerp(popover, other.popover, t)!,
      border: Color.lerp(border, other.border, t)!,
      text: Color.lerp(text, other.text, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      codeBg: Color.lerp(codeBg, other.codeBg, t)!,
      codeHeader: Color.lerp(codeHeader, other.codeHeader, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is EnsembleTokens &&
        other.bg == bg &&
        other.sidebar == sidebar &&
        other.surface == surface &&
        other.surfaceHover == surfaceHover &&
        other.popover == popover &&
        other.border == border &&
        other.text == text &&
        other.textSecondary == textSecondary &&
        other.textMuted == textMuted &&
        other.codeBg == codeBg &&
        other.codeHeader == codeHeader &&
        other.isDark == isDark;
  }

  @override
  int get hashCode => Object.hash(
        bg,
        sidebar,
        surface,
        surfaceHover,
        popover,
        border,
        text,
        textSecondary,
        textMuted,
        codeBg,
        codeHeader,
        isDark,
      );
}

extension EnsembleThemeBuildContext on BuildContext {
  EnsembleTokens get tokens =>
      Theme.of(this).extension<EnsembleTokens>() ?? EnsembleTokens.dark;
}

class EnsembleSprings {
  static const SpringDescription ui =
      SpringDescription(mass: 1.0, stiffness: 400.0, damping: 34.0);
  static const SpringDescription pill =
      SpringDescription(mass: 1.0, stiffness: 480.0, damping: 34.0);
  static const SpringDescription drawer =
      SpringDescription(mass: 1.0, stiffness: 400.0, damping: 38.0);
  static const SpringDescription sheet =
      SpringDescription(mass: 1.0, stiffness: 450.0, damping: 34.0);
  static const Curve appleEase = Cubic(0.22, 1.0, 0.36, 1.0);
}

class _EnsembleIconOverlayColor implements WidgetStateProperty<Color?> {
  const _EnsembleIconOverlayColor(this.tokens);

  final EnsembleTokens tokens;

  @override
  Color? resolve(Set<WidgetState> states) {
    if (states.contains(WidgetState.hovered)) {
      return tokens.surfaceHover.withValues(alpha: tokens.isDark ? 0.8 : 0.9);
    }
    if (states.contains(WidgetState.pressed)) {
      return tokens.surfaceHover;
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _EnsembleIconOverlayColor && other.tokens == tokens;

  @override
  int get hashCode => tokens.hashCode;
}

class _EnsembleScrollbarColor implements WidgetStateProperty<Color?> {
  const _EnsembleScrollbarColor(this.tokens);

  final EnsembleTokens tokens;

  @override
  Color? resolve(Set<WidgetState> states) {
    if (states.contains(WidgetState.dragged)) {
      return tokens.textMuted.withValues(alpha: tokens.isDark ? 0.72 : 0.65);
    }
    if (states.contains(WidgetState.hovered)) {
      return tokens.textMuted.withValues(alpha: tokens.isDark ? 0.56 : 0.50);
    }
    return tokens.textMuted.withValues(alpha: tokens.isDark ? 0.34 : 0.30);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _EnsembleScrollbarColor && other.tokens == tokens;

  @override
  int get hashCode => tokens.hashCode;
}

final ThemeData _cachedLightTheme = _createEnsembleTheme(dark: false);
final ThemeData _cachedDarkTheme = _createEnsembleTheme(dark: true);

ThemeData buildEnsembleTheme({required bool dark}) =>
    dark ? _cachedDarkTheme : _cachedLightTheme;

ThemeData _createEnsembleTheme({required bool dark}) {
  final t = dark ? EnsembleTokens.dark : EnsembleTokens.light;
  final base = dark ? ThemeData.dark(useMaterial3: true) : ThemeData.light(useMaterial3: true);
  return base.copyWith(
    brightness: dark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: t.bg,
    colorScheme: (dark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
      surface: t.surface,
      primary: t.text,
      onPrimary: t.bg,
      secondary: EnsembleTokens.cyan,
      outline: t.border,
    ),
    textTheme: base.textTheme.apply(
      fontFamily: 'Inter',
      bodyColor: t.text,
      displayColor: t.text,
    ),
    dividerColor: t.border,
    splashFactory: NoSplash.splashFactory,
    hoverColor: t.surfaceHover.withValues(alpha: dark ? 0.72 : 0.85),
    splashColor: Colors.transparent,
    highlightColor: t.surfaceHover.withValues(alpha: dark ? 0.45 : 0.55),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        overlayColor: _EnsembleIconOverlayColor(t),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll<double>(6.0),
      radius: const Radius.circular(999),
      interactive: true,
      crossAxisMargin: 2.0,
      mainAxisMargin: 4.0,
      minThumbLength: 32.0,
      thumbColor: _EnsembleScrollbarColor(t),
      trackColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      trackBorderColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    extensions: [t],
  );
}
