import 'dart:typed_data';

import 'media_compressor.dart';

/// Pembersih metadata fail-closed (EX-08 / EX-08a) untuk media sisipan keyboard
/// (PNG, WebP, JPEG, dan validasi header GIF) tanpa melempar keluar byte korup
/// secara diam-diam.
class MediaMetadataStripper {
  MediaMetadataStripper._();

  static const List<int> _pngSignature = <int>[
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
  ];

  static const Set<String> _pngStripChunks = <String>{
    'tEXt',
    'zTXt',
    'iTXt',
    'eXIf',
    'tIME',
    'iCCP',
  };

  static const Set<int> _jpegStripMarkers = <int>{
    0xE1, // APP1 (EXIF, XMP)
    0xE2, // APP2 (ICC Profile / MPF)
    0xED, // APP13 (Photoshop / IPTC)
    0xFE, // COM (Comment)
  };

  static bool isPng(Uint8List bytes) {
    if (bytes.length < _pngSignature.length) return false;
    for (var i = 0; i < _pngSignature.length; i++) {
      if (bytes[i] != _pngSignature[i]) return false;
    }
    return true;
  }

  static bool isWebp(Uint8List bytes) {
    if (bytes.length < 12) return false;
    return bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x45 && // E
        bytes[10] == 0x42 && // B
        bytes[11] == 0x50; // P
  }

  static bool isJpeg(Uint8List bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF;
  }

  static bool isGif(Uint8List bytes) {
    if (bytes.length < 13) return false;
    final header = String.fromCharCodes(bytes.sublist(0, 6));
    return header == 'GIF87a' || header == 'GIF89a';
  }

  /// Mendeteksi format PNG, WebP, JPEG, atau GIF berdasarkan magic bytes dan
  /// membuang metadata secara fail-closed. Struktur korup atau format tak dikenal
  /// melempar [MediaSanitizationException].
  static Uint8List stripKeyboardMedia(Uint8List bytes) {
    if (isPng(bytes)) {
      return stripPng(bytes);
    }
    if (isWebp(bytes)) {
      return stripWebp(bytes);
    }
    if (isJpeg(bytes)) {
      return stripJpeg(bytes);
    }
    if (isGif(bytes)) {
      return bytes;
    }
    throw const MediaSanitizationException(
      MediaCompressor.sanitizationFailedMessage,
    );
  }

  /// Menghapus chunk `tEXt`, `zTXt`, `iTXt`, `eXIf`, `tIME`, dan `iCCP` dari PNG.
  /// Fail-closed: melempar [MediaSanitizationException] jika struktur PNG korup.
  static Uint8List stripPng(Uint8List bytes) {
    if (!isPng(bytes)) {
      throw const MediaSanitizationException(
        MediaCompressor.sanitizationFailedMessage,
      );
    }

    try {
      final bd = ByteData.sublistView(bytes);
      final out = BytesBuilder(copy: false);
      out.add(bytes.sublist(0, _pngSignature.length));

      var offset = _pngSignature.length;
      var sawIend = false;

      while (offset < bytes.length) {
        if (offset + 12 > bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        final chunkLength = bd.getUint32(offset, Endian.big);
        final totalChunkSize = 12 + chunkLength;
        if (totalChunkSize < 12 || offset + totalChunkSize > bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        final type = String.fromCharCodes(
          bytes.sublist(offset + 4, offset + 8),
        );
        if (!_pngStripChunks.contains(type)) {
          out.add(bytes.sublist(offset, offset + totalChunkSize));
        }

        offset += totalChunkSize;
        if (type == 'IEND') {
          sawIend = true;
          break;
        }
      }

      if (!sawIend) {
        throw const MediaSanitizationException(
          MediaCompressor.sanitizationFailedMessage,
        );
      }
      return out.toBytes();
    } on MediaSanitizationException {
      rethrow;
    } catch (_) {
      throw const MediaSanitizationException(
        MediaCompressor.sanitizationFailedMessage,
      );
    }
  }

  /// Menghapus chunk `EXIF`, `XMP `, dan `ICCP` dari kontainer WebP RIFF serta
  /// membersihkan bit flag ICC (0x20), EXIF (0x08), dan XMP (0x04) pada `VP8X`.
  /// Fail-closed: melempar [MediaSanitizationException] jika struktur korup.
  static Uint8List stripWebp(Uint8List bytes) {
    if (!isWebp(bytes)) {
      throw const MediaSanitizationException(
        MediaCompressor.sanitizationFailedMessage,
      );
    }

    try {
      final bd = ByteData.sublistView(bytes);
      final declaredRiffEnd = 8 + bd.getUint32(4, Endian.little);
      if (declaredRiffEnd > bytes.length) {
        throw const MediaSanitizationException(
          MediaCompressor.sanitizationFailedMessage,
        );
      }

      final out = BytesBuilder(copy: false);
      out.add(bytes.sublist(0, 12));

      var offset = 12;
      var chunkCount = 0;
      while (offset < bytes.length) {
        if (offset + 8 > bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        final fourCc = String.fromCharCodes(bytes.sublist(offset, offset + 4));
        final chunkSize = bd.getUint32(offset + 4, Endian.little);
        final paddedDataSize = chunkSize + (chunkSize.isOdd ? 1 : 0);
        final totalChunkSize = 8 + paddedDataSize;

        if (totalChunkSize < 8 || offset + totalChunkSize > bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        chunkCount++;
        if (fourCc != 'EXIF' && fourCc != 'XMP ' && fourCc != 'ICCP') {
          final chunkBytes = Uint8List.fromList(
            bytes.sublist(offset, offset + totalChunkSize),
          );
          if (fourCc == 'VP8X' && chunkSize >= 1 && chunkBytes.length >= 9) {
            // Hapus bit ICC (0x20), EXIF (0x08), dan XMP (0x04) pada byte flags VP8X
            chunkBytes[8] = chunkBytes[8] & ~0x2C;
          }
          out.add(chunkBytes);
        }

        offset += totalChunkSize;
      }

      final result = out.toBytes();
      if (chunkCount == 0 || result.length <= 12) {
        throw const MediaSanitizationException(
          MediaCompressor.sanitizationFailedMessage,
        );
      }

      final outBd = ByteData.sublistView(result);
      outBd.setUint32(4, result.length - 8, Endian.little);
      return result;
    } on MediaSanitizationException {
      rethrow;
    } catch (_) {
      throw const MediaSanitizationException(
        MediaCompressor.sanitizationFailedMessage,
      );
    }
  }

  /// Menghapus segmen metadata `APP1` (EXIF/XMP), `APP2` (ICC), `APP13` (IPTC),
  /// dan `COM` dari berkas JPEG secara fail-closed.
  static Uint8List stripJpeg(Uint8List bytes) {
    if (!isJpeg(bytes)) {
      throw const MediaSanitizationException(
        MediaCompressor.sanitizationFailedMessage,
      );
    }

    try {
      final out = BytesBuilder(copy: false);
      out.add(const [0xFF, 0xD8]); // SOI

      var offset = 2;
      var sawSos = false;
      var sawEoi = false;

      while (offset < bytes.length) {
        if (bytes[offset] != 0xFF) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        while (offset < bytes.length && bytes[offset] == 0xFF) {
          offset++;
        }
        if (offset >= bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        final marker = bytes[offset++];
        if (marker == 0xD9) {
          // EOI
          out.add(const [0xFF, 0xD9]);
          sawEoi = true;
          break;
        }
        if (marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01) {
          out.add(<int>[0xFF, marker]);
          continue;
        }

        if (offset + 2 > bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }
        final segLen = (bytes[offset] << 8) | bytes[offset + 1];
        if (segLen < 2 || offset + segLen > bytes.length) {
          throw const MediaSanitizationException(
            MediaCompressor.sanitizationFailedMessage,
          );
        }

        if (!_jpegStripMarkers.contains(marker)) {
          out.add(<int>[0xFF, marker]);
          out.add(bytes.sublist(offset, offset + segLen));
        }

        offset += segLen;
        if (marker == 0xDA) {
          // SOS: salin entropy-coded data sampai EOI (0xFF 0xD9) atau struktur rusak
          sawSos = true;
          final scanStart = offset;
          while (offset + 1 < bytes.length) {
            if (bytes[offset] == 0xFF && bytes[offset + 1] == 0xD9) {
              out.add(bytes.sublist(scanStart, offset + 2));
              sawEoi = true;
              offset += 2;
              break;
            }
            offset++;
          }
          break;
        }
      }

      if (!sawSos && !sawEoi) {
        throw const MediaSanitizationException(
          MediaCompressor.sanitizationFailedMessage,
        );
      }
      if (sawSos && !sawEoi) {
        throw const MediaSanitizationException(
          MediaCompressor.sanitizationFailedMessage,
        );
      }

      return out.toBytes();
    } on MediaSanitizationException {
      rethrow;
    } catch (_) {
      throw const MediaSanitizationException(
        MediaCompressor.sanitizationFailedMessage,
      );
    }
  }
}
