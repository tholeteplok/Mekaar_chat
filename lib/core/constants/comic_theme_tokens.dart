import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'colors.dart';
import 'dimensions.dart';

/// Metrik baku Tema Comic v2 ("Percakapan Buku Komik").
class MekaarComicMetrics {
  MekaarComicMetrics._();

  static const double borderWidth = 2.5;
  static const double mediaBorderWidth = 2.0;
  static const double smallBorderWidth = 1.5;
  static const double starburstStrokeWidth = 1.5;

  static const Offset shadowOffset = Offset(4, 4);
  static const Offset smallShadowOffset = Offset(2, 2);

  static const double panelRadius = MekaarRadius.sm; // 8.0
  static const double narrationRadius = MekaarRadius.xs; // 4.0
  static const double bubbleRadius = MekaarRadius.base; // 12.0

  static const double nameplateTiltRad = -1.5 * math.pi / 180;
  static const double portraitSize = 36.0;
  static const double mastheadPortraitSize = 40.0;

  static const double halftoneStep = 14.0;
  static const double halftoneDotDiameter = 3.0;
}

/// Palet warna terpusat Tema Comic v2 — Adaptif Light & Dark / ForceDarkScope.
class MekaarComicPalette {
  final Color paperBg;
  final Color halftoneDot;

  final Color incomingBg;
  final Color incomingText;
  final Color incomingBorder;

  final Color outgoingBg;
  final Color outgoingText;
  final Color outgoingBorder;

  final Color hardShadow;

  final Color narrationBg;
  final Color narrationText;
  final Color narrationBorder;

  final Color systemBg;
  final Color systemText;

  final Color flashbackBg;
  final Color flashbackName;
  final Color flashbackText;
  final Color flashbackBorder;

  final Color readCheck;

  final Color starburstFill;
  final Color starburstBorder;
  final Color starburstText;

  final Color thoughtCloudBg;
  final Color thoughtCloudBorder;
  final Color thoughtDotColor;

  final Color mastheadBg;
  final Color mastheadText;
  final Color mastheadSubtitle;
  final Color mastheadBorder;
  final Color accentColor;

  const MekaarComicPalette({
    required this.paperBg,
    required this.halftoneDot,
    required this.incomingBg,
    required this.incomingText,
    required this.incomingBorder,
    required this.outgoingBg,
    required this.outgoingText,
    required this.outgoingBorder,
    required this.hardShadow,
    required this.narrationBg,
    required this.narrationText,
    required this.narrationBorder,
    required this.systemBg,
    required this.systemText,
    required this.flashbackBg,
    required this.flashbackName,
    required this.flashbackText,
    required this.flashbackBorder,
    required this.readCheck,
    required this.starburstFill,
    required this.starburstBorder,
    required this.starburstText,
    required this.thoughtCloudBg,
    required this.thoughtCloudBorder,
    required this.thoughtDotColor,
    required this.mastheadBg,
    required this.mastheadText,
    required this.mastheadSubtitle,
    required this.mastheadBorder,
    required this.accentColor,
  });

  /// Palet Light — "Komik Klasik Siang".
  static const MekaarComicPalette light = MekaarComicPalette(
    paperBg: Color(0xFFFFF7E0),
    halftoneDot: Color(0x1A111111),
    incomingBg: Color(0xFFFFFFFF),
    incomingText: Color(0xFF141414),
    incomingBorder: Color(0xFF111111),
    outgoingBg: Color(0xFFFFD23F),
    outgoingText: Color(0xFF141414),
    outgoingBorder: Color(0xFF111111),
    hardShadow: Color(0xFF111111),
    narrationBg: Color(0xFFFFEB8A),
    narrationText: Color(0xFF111111),
    narrationBorder: Color(0xFF111111),
    systemBg: Color(0xFFFFF3B0),
    systemText: Color(0xFF4A3F14),
    flashbackBg: Color(0xFFF7EBC3),
    flashbackName: Color(0xFFB45309),
    flashbackText: Color(0xFF3A3114),
    flashbackBorder: Color(0xFF111111),
    readCheck: Color(0xFF1D6FE0),
    starburstFill: Color(0xFFFFD23F),
    starburstBorder: Color(0xFF111111),
    starburstText: Color(0xFF111111),
    thoughtCloudBg: Color(0xFFFFFFFF),
    thoughtCloudBorder: Color(0xFF111111),
    thoughtDotColor: Color(0xFF111111),
    mastheadBg: Color(0xFFFFEB8A),
    mastheadText: Color(0xFF111111),
    mastheadSubtitle: Color(0xFF4A3F14),
    mastheadBorder: Color(0xFF111111),
    accentColor: Color(0xFF1D6FE0),
  );

  /// Palet Dark — "Komik Neo-Noir Malam".
  static const MekaarComicPalette dark = MekaarComicPalette(
    paperBg: Color(0xFF170B2E),
    halftoneDot: Color(0x17FFFFFF),
    incomingBg: Color(0xFF2B1D3D),
    incomingText: Color(0xFFFDF4FF),
    incomingBorder: Color(0xFF6B4F8F),
    outgoingBg: Color(0xFF26190A),
    outgoingText: Color(0xFFFFF3D1),
    outgoingBorder: Color(0xFFFFD23F),
    hardShadow: Color(0xFF000000),
    narrationBg: Color(0xFFFFEB8A),
    narrationText: Color(0xFF111111),
    narrationBorder: Color(0xFF000000),
    systemBg: Color(0xFFFFEB8A),
    systemText: Color(0xFF111111),
    flashbackBg: Color(0xFF4A3A12),
    flashbackName: Color(0xFFFFD23F),
    flashbackText: Color(0xFFFFF3D1),
    flashbackBorder: Color(0xFFFFD23F),
    readCheck: Color(0xFF7CC4FF),
    starburstFill: Color(0xFFFFD23F),
    starburstBorder: Color(0xFF111111),
    starburstText: Color(0xFF111111),
    thoughtCloudBg: Color(0xFF2B1D3D),
    thoughtCloudBorder: Color(0xFF6B4F8F),
    thoughtDotColor: Color(0xFFFFD23F),
    mastheadBg: Color(0xFF231438),
    mastheadText: Color(0xFFFFF3D1),
    mastheadSubtitle: Color(0xFFD6C8EE),
    mastheadBorder: Color(0xFFFFD23F),
    accentColor: Color(0xFFFFD23F),
  );

  /// Daftar 6 pasangan warna kontras tinggi deterministik untuk nameplate pengirim grup.
  static const List<({Color bg, Color text})> _nameplateColorsLight = [
    (bg: Color(0xFFFFD23F), text: Color(0xFF111111)),
    (bg: Color(0xFF7DD3FC), text: Color(0xFF0C2340)),
    (bg: Color(0xFFFDA4AF), text: Color(0xFF3B0A18)),
    (bg: Color(0xFF86EFAC), text: Color(0xFF0B2E19)),
    (bg: Color(0xFFDDD6FE), text: Color(0xFF22134A)),
    (bg: Color(0xFFFDBA74), text: Color(0xFF3A1805)),
  ];

  static const List<({Color bg, Color text})> _nameplateColorsDark = [
    (bg: Color(0xFFFFD23F), text: Color(0xFF111111)),
    (bg: Color(0xFF38BDF8), text: Color(0xFF071B2E)),
    (bg: Color(0xFFFB7185), text: Color(0xFF2B0712)),
    (bg: Color(0xFF4ADE80), text: Color(0xFF062412)),
    (bg: Color(0xFFC4B5FD), text: Color(0xFF1B0E3B)),
    (bg: Color(0xFFFB923C), text: Color(0xFF2B1104)),
  ];

  /// Mengambil palet adaptif sesuai konteks terang/gelap (menghormati [ForceDarkScope]).
  static MekaarComicPalette of(BuildContext context) {
    return fromBrightness(isDark: MekaarColors.isDarkContext(context));
  }

  /// Mengambil palet berdasarkan flag [isDark].
  static MekaarComicPalette fromBrightness({required bool isDark}) {
    return isDark ? dark : light;
  }

  /// Menghasilkan pasangan warna latar + teks deterministik untuk pengirim grup.
  static ({Color bg, Color text}) nameplateColorsFor(
    String senderKey, {
    required bool isDark,
  }) {
    var hash = 0;
    for (final unit in senderKey.codeUnits) {
      hash = (hash * 31 + unit) & 0x7FFFFFFF;
    }
    final palette = isDark ? _nameplateColorsDark : _nameplateColorsLight;
    return palette[hash % palette.length];
  }
}
