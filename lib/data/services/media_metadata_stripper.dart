import 'dart:typed_data';

/// Pembersih metadata pasif (EX-08) untuk stiker & media sisipan keyboard
/// (PNG dan WebP) tanpa melakukan decode/re-encode ulang agar animasi APNG/WebP
/// tetap terjaga utuh.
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
  };

  /// Mendeteksi format PNG atau WebP berdasarkan magic bytes dan membuang chunk
  /// metadata. Mengembalikan [bytes] asli apa adanya jika format tidak dikenal
  /// (mis. GIF) atau korup (never throws).
  static Uint8List stripKeyboardMedia(Uint8List bytes) {
    try {
      if (_isPng(bytes)) {
        return stripPng(bytes);
      }
      if (_isWebp(bytes)) {
        return stripWebp(bytes);
      }
    } catch (_) {
      return bytes;
    }
    return bytes;
  }

  static bool _isPng(Uint8List bytes) {
    if (bytes.length < _pngSignature.length) return false;
    for (var i = 0; i < _pngSignature.length; i++) {
      if (bytes[i] != _pngSignature[i]) return false;
    }
    return true;
  }

  static bool _isWebp(Uint8List bytes) {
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

  /// Menghapus chunk `tEXt`, `zTXt`, `iTXt`, `eXIf`, dan `tIME` dari berkas PNG.
  /// Mengembalikan [bytes] asli jika struktur PNG korup atau tidak lengkap.
  static Uint8List stripPng(Uint8List bytes) {
    if (!_isPng(bytes)) return bytes;

    try {
      final bd = ByteData.sublistView(bytes);
      final out = BytesBuilder(copy: false);
      out.add(bytes.sublist(0, _pngSignature.length));

      var offset = _pngSignature.length;
      var sawIend = false;

      while (offset < bytes.length) {
        if (offset + 12 > bytes.length) return bytes;

        final chunkLength = bd.getUint32(offset, Endian.big);
        final totalChunkSize = 12 + chunkLength;
        if (offset + totalChunkSize > bytes.length) {
          return bytes;
        }

        final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
        if (!_pngStripChunks.contains(type)) {
          out.add(bytes.sublist(offset, offset + totalChunkSize));
        }

        offset += totalChunkSize;
        if (type == 'IEND') {
          sawIend = true;
          break;
        }
      }

      if (!sawIend) return bytes;
      return out.toBytes();
    } catch (_) {
      return bytes;
    }
  }

  /// Menghapus chunk `EXIF` dan `XMP ` dari kontainer WebP RIFF serta
  /// membersihkan bit flag EXIF (0x08) & XMP (0x04) pada chunk `VP8X` jika ada.
  /// Mengembalikan [bytes] asli jika struktur RIFF/WebP korup.
  static Uint8List stripWebp(Uint8List bytes) {
    if (!_isWebp(bytes)) return bytes;

    try {
      final bd = ByteData.sublistView(bytes);
      final out = BytesBuilder(copy: false);
      // Tulis placeholder header 12 byte ('RIFF' + 4 byte LE size + 'WEBP')
      out.add(bytes.sublist(0, 12));

      var offset = 12;
      while (offset < bytes.length) {
        if (offset + 8 > bytes.length) return bytes;

        final fourCc = String.fromCharCodes(bytes.sublist(offset, offset + 4));
        final chunkSize = bd.getUint32(offset + 4, Endian.little);
        final paddedDataSize = chunkSize + (chunkSize.isOdd ? 1 : 0);
        final totalChunkSize = 8 + paddedDataSize;

        if (offset + totalChunkSize > bytes.length) {
          return bytes;
        }

        if (fourCc != 'EXIF' && fourCc != 'XMP ') {
          final chunkBytes = Uint8List.fromList(
            bytes.sublist(offset, offset + totalChunkSize),
          );
          if (fourCc == 'VP8X' && chunkSize >= 1 && chunkBytes.length >= 9) {
            // Hapus bit EXIF (0x08) & XMP (0x04) pada byte flags pertama VP8X
            chunkBytes[8] = chunkBytes[8] & ~0x0C;
          }
          out.add(chunkBytes);
        }

        offset += totalChunkSize;
      }

      final result = out.toBytes();
      if (result.length < 12) return bytes;

      // Perbarui ukuran payload RIFF (total panjang - 8 byte header 'RIFF'+size)
      final outBd = ByteData.sublistView(result);
      outBd.setUint32(4, result.length - 8, Endian.little);
      return result;
    } catch (_) {
      return bytes;
    }
  }
}
