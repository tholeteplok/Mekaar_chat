import 'package:flutter/services.dart';

/// Jenis segmen format teks pesan Mekaar (E2EE-safe, murni client-side).
enum ChatTextSpanKind {
  plain,
  bold,
  italic,
  strikethrough,
  monospace,
  mention,
}

/// Satu segmen teks hasil parsing format ringan atau sebutan `@`.
class ChatTextSegment {
  final String text;
  final ChatTextSpanKind kind;

  const ChatTextSegment(this.text, this.kind);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatTextSegment && text == other.text && kind == other.kind;

  @override
  int get hashCode => Object.hash(text, kind);
}

/// Kandidat anggota grup untuk panel autocomplete sebutan `@`.
class GroupMentionCandidate {
  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;

  const GroupMentionCandidate({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarUrl,
  });

  /// Handle yang disisipkan setelah `@`. Fallback ke nama tanpa spasi bila
  /// username belum disetel agar autocomplete tetap fungsional.
  String get effectiveHandle {
    final trimmedUsername = username.trim();
    if (trimmedUsername.isNotEmpty) return trimmedUsername;
    final sanitizedName = displayName
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'[^a-z0-9._-]'), '');
    return sanitizedName.isNotEmpty ? sanitizedName : 'anggota';
  }
}

/// Utilitas parsing & penyuntingan format teks komposer (`L3-1`) serta sebutan `@` (`L3-2`).
///
/// Dirancang 100% client-side agar payload tetap terenkripsi E2EE tanpa migrasi
/// skema database maupun kebocoran metadata ke server.
class ChatTextFormatter {
  ChatTextFormatter._();

  static final RegExp _formattingCharsRegex = RegExp(r'[*_~`@]');
  static final RegExp _mentionHandleBodyRegex = RegExp(r'[a-zA-Z0-9._-]');

  /// Pengecekan cepat apakah teks berpotensi memuat token format atau `@mention`.
  static bool hasFormattingOrMention(String input) =>
      _formattingCharsRegex.hasMatch(input);

  static bool _isWordChar(int codeUnit) {
    return (codeUnit >= 48 && codeUnit <= 57) || // 0-9
        (codeUnit >= 65 && codeUnit <= 90) || // A-Z
        (codeUnit >= 97 && codeUnit <= 122); // a-z
  }

  static bool _isWhitespace(int codeUnit) {
    return codeUnit == 32 ||
        codeUnit == 9 ||
        codeUnit == 10 ||
        codeUnit == 13;
  }

  static bool _isMentionBoundary(int codeUnit) {
    if (_isWhitespace(codeUnit)) return true;
    // Pembuka tanda baca yang wajar sebelum @mention: ( [ " ' , : ;
    return codeUnit == 40 ||
        codeUnit == 91 ||
        codeUnit == 34 ||
        codeUnit == 39 ||
        codeUnit == 44 ||
        codeUnit == 58 ||
        codeUnit == 59;
  }

  static ChatTextSpanKind? _kindForMarker(int markerCodeUnit) {
    switch (markerCodeUnit) {
      case 42: // *
        return ChatTextSpanKind.bold;
      case 95: // _
        return ChatTextSpanKind.italic;
      case 126: // ~
        return ChatTextSpanKind.strikethrough;
      default:
        return null;
    }
  }

  /// Memecah teks non-URL menjadi segmen terformat + sebutan `@username`.
  static List<ChatTextSegment> parse(String input) {
    if (input.isEmpty) return const [];
    if (!hasFormattingOrMention(input)) {
      return [ChatTextSegment(input, ChatTextSpanKind.plain)];
    }

    final segments = <ChatTextSegment>[];
    final plain = StringBuffer();

    void flushPlain() {
      if (plain.isNotEmpty) {
        segments.add(ChatTextSegment(plain.toString(), ChatTextSpanKind.plain));
        plain.clear();
      }
    }

    var i = 0;
    while (i < input.length) {
      final ch = input.codeUnitAt(i);

      // 1. Monospace: `kode` (prioritas tertinggi, konten diperlakukan literal).
      if (ch == 96) {
        final lineBreak = input.indexOf('\n', i + 1);
        final close = input.indexOf('`', i + 1);
        if (close > i + 1 && (lineBreak == -1 || close < lineBreak)) {
          flushPlain();
          segments.add(
            ChatTextSegment(
              input.substring(i + 1, close),
              ChatTextSpanKind.monospace,
            ),
          );
          i = close + 1;
          continue;
        }
      }

      // 2. Sebutan @handle (tidak menangkap email seperti nama@domain.com).
      if (ch == 64 && (i == 0 || _isMentionBoundary(input.codeUnitAt(i - 1)))) {
        var j = i + 1;
        while (j < input.length && _mentionHandleBodyRegex.hasMatch(input[j])) {
          j++;
        }
        // Jangan serap titik atau strip di akhir kalimat (mis. "@andi.").
        while (j > i + 1 &&
            (input.codeUnitAt(j - 1) == 46 || input.codeUnitAt(j - 1) == 45)) {
          j--;
        }
        if (j - (i + 1) >= 2 && j - (i + 1) <= 32) {
          flushPlain();
          segments.add(
            ChatTextSegment(input.substring(i, j), ChatTextSpanKind.mention),
          );
          i = j;
          continue;
        }
      }

      // 3. *bold*, _italic_, ~strikethrough~
      final spanKind = _kindForMarker(ch);
      if (spanKind != null) {
        final hasValidLeadingBoundary =
            i == 0 || !_isWordChar(input.codeUnitAt(i - 1));
        final hasValidInnerStart =
            i + 1 < input.length &&
            !_isWhitespace(input.codeUnitAt(i + 1)) &&
            input.codeUnitAt(i + 1) != ch;

        if (hasValidLeadingBoundary && hasValidInnerStart) {
          var close = -1;
          for (var j = i + 2; j < input.length; j++) {
            final jc = input.codeUnitAt(j);
            if (jc == 10 || jc == 13) break;
            if (jc == ch && !_isWhitespace(input.codeUnitAt(j - 1))) {
              final hasValidTrailingBoundary =
                  j + 1 == input.length ||
                  !_isWordChar(input.codeUnitAt(j + 1));
              if (hasValidTrailingBoundary) {
                close = j;
                break;
              }
            }
          }

          if (close != -1) {
            flushPlain();
            segments.add(
              ChatTextSegment(input.substring(i + 1, close), spanKind),
            );
            i = close + 1;
            continue;
          }
        }
      }

      plain.writeCharCode(ch);
      i++;
    }

    flushPlain();
    return segments;
  }

  /// Membungkus teks terseleksi di komposer dengan [marker] (`*`, `_`, `~`, `` ` ``).
  /// Spasi di tepi seleksi dipertahankan di luar marker agar sintaks tetap valid.
  static TextEditingValue wrapSelection(TextEditingValue value, String marker) {
    final selection = value.selection;
    if (!selection.isValid || selection.isCollapsed || marker.isEmpty) {
      return value;
    }

    final start = selection.start;
    final end = selection.end;
    final selected = value.text.substring(start, end);
    final leadingMatch = RegExp(r'^\s+').firstMatch(selected);
    final trailingMatch = RegExp(r'\s+$').firstMatch(selected);
    final leadingSpace = leadingMatch?.group(0) ?? '';
    final trailingSpace = trailingMatch?.group(0) ?? '';
    final coreEnd = selected.length - trailingSpace.length;
    if (leadingSpace.length >= coreEnd) {
      return value;
    }

    final core = selected.substring(leadingSpace.length, coreEnd);
    final wrapped = '$leadingSpace$marker$core$marker$trailingSpace';
    final nextText = value.text.replaceRange(start, end, wrapped);
    final nextOffset = start + wrapped.length;

    return value.copyWith(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
      composing: TextRange.empty,
    );
  }

  /// Mengekstrak query `@` yang sedang aktif di posisi kursor saat ini.
  /// Mengembalikan `null` jika kursor tidak sedang mengetik sebutan `@`.
  static String? extractActiveMentionQuery(TextEditingValue value) {
    final selection = value.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    final cursor = selection.baseOffset;
    if (cursor <= 0 || cursor > value.text.length) return null;

    var tokenStart = cursor;
    while (tokenStart > 0 &&
        !_isWhitespace(value.text.codeUnitAt(tokenStart - 1))) {
      tokenStart--;
    }

    final token = value.text.substring(tokenStart, cursor);
    if (!token.startsWith('@')) return null;

    if (tokenStart > 0 &&
        !_isMentionBoundary(value.text.codeUnitAt(tokenStart - 1))) {
      return null;
    }

    final query = token.substring(1);
    if (query.isNotEmpty && !RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(query)) {
      return null;
    }
    return query;
  }

  /// Mengganti token `@query` pada posisi kursor menjadi `@$handle ` dan
  /// memindahkan kursor tepat setelah spasi penutup.
  static TextEditingValue applyMention(TextEditingValue value, String handle) {
    final selection = value.selection;
    if (!selection.isValid || !selection.isCollapsed) return value;
    final cursor = selection.baseOffset;
    if (cursor <= 0 || cursor > value.text.length) return value;

    var tokenStart = cursor;
    while (tokenStart > 0 &&
        !_isWhitespace(value.text.codeUnitAt(tokenStart - 1))) {
      tokenStart--;
    }

    if (!value.text.substring(tokenStart, cursor).startsWith('@')) {
      return value;
    }

    final cleanHandle = handle.startsWith('@') ? handle.substring(1) : handle;
    final replacement = '@$cleanHandle ';
    final nextText = value.text.replaceRange(tokenStart, cursor, replacement);
    return value.copyWith(
      text: nextText,
      selection: TextSelection.collapsed(offset: tokenStart + replacement.length),
      composing: TextRange.empty,
    );
  }
}
