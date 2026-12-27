// Removes metadata (location, camera model, comments, text, XMP) from photos before they are sent.
//
// It works on the bytes: nothing is decoded or re-encoded, so the pixels stay exactly as they were
// and the file keeps its width and height. Formats: JPEG, PNG, WebP and GIF, recognised by their
// first bytes (the file name and the sender's type are never trusted here). Anything else, videos
// included, comes back unchanged. A file that does not parse also comes back unchanged.
//
// The result is the same object when there was nothing to remove, so the setting being off sends
// the identical bytes, and stripping twice changes nothing.

import 'dart:typed_data';

/// Returns [bytes] without its metadata (see the file comment).
Uint8List stripImageMetadata(Uint8List bytes) {
  Uint8List? out;
  if (_startsWith(bytes, const [0xFF, 0xD8, 0xFF])) {
    out = _stripJpeg(bytes);
  } else if (_startsWith(bytes, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    out = _stripPng(bytes);
  } else if (_ascii(bytes, 0, 4) == 'RIFF' && _ascii(bytes, 8, 12) == 'WEBP') {
    out = _stripWebp(bytes);
  } else if (_ascii(bytes, 0, 3) == 'GIF') {
    out = _stripGif(bytes);
  }
  if (out == null || _sameBytes(out, bytes)) return bytes;
  return out;
}

// ----------------------------------------------------------------- helpers

bool _startsWith(Uint8List b, List<int> prefix) {
  if (b.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (b[i] != prefix[i]) return false;
  }
  return true;
}

String _ascii(Uint8List b, int from, int to) {
  if (to > b.length) return '';
  return String.fromCharCodes(b.sublist(from, to));
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _u16be(Uint8List b, int i) => (b[i] << 8) | b[i + 1];
int _u32be(Uint8List b, int i) => (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
int _u32le(Uint8List b, int i) => b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);

void _putU32le(Uint8List b, int i, int v) {
  b[i] = v & 0xff;
  b[i + 1] = (v >> 8) & 0xff;
  b[i + 2] = (v >> 16) & 0xff;
  b[i + 3] = (v >> 24) & 0xff;
}

// -------------------------------------------------------------------- JPEG

/// Drops every APPn segment except APP0 (JFIF), the ICC colour profile in APP2 and the Adobe
/// marker in APP14 (it tells CMYK files how to read their colours), and drops comments. The
/// EXIF orientation is kept: when it is not 1, a minimal EXIF block holding only that tag is
/// written where the original EXIF was. Everything from the start of the scan on is copied as is.
Uint8List? _stripJpeg(Uint8List b) {
  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  final orientation = _jpegOrientation(b);
  var orientationWritten = false;
  var i = 2;
  while (true) {
    if (i >= b.length || b[i] != 0xFF) return null;
    final marker = i;
    i++;
    while (i < b.length && b[i] == 0xFF) {
      i++; // fill bytes
    }
    if (i >= b.length) return null;
    final code = b[i];
    i++;
    if (code == 0xD9) {
      // End of image before any scan: keep the end marker and whatever follows it.
      out.add(Uint8List.sublistView(b, marker));
      return out.toBytes();
    }
    if (code == 0x01 || (code >= 0xD0 && code <= 0xD7)) {
      out.add(Uint8List.sublistView(b, marker, i));
      continue;
    }
    if (i + 2 > b.length) return null;
    final length = _u16be(b, i);
    if (length < 2) return null;
    final end = i + length;
    if (end > b.length) return null;
    if (code == 0xDA) {
      // Start of scan: its header, then the entropy-coded data and the end marker, copied as they are.
      out.add(Uint8List.sublistView(b, marker));
      return out.toBytes();
    }
    final payload = i + 2;
    if (code == 0xE1) {
      // EXIF (GPS, camera, times, thumbnail) and XMP are dropped; orientation is re-created.
      if (orientation != null && orientation != 1 && !orientationWritten && _isExif(b, payload, end)) {
        out.add(_minimalExif(orientation));
        orientationWritten = true;
      }
    } else if (code == 0xE2) {
      if (_ascii(b, payload, payload + 12) == 'ICC_PROFILE\u0000') out.add(Uint8List.sublistView(b, marker, end));
    } else if (code == 0xE0 || code == 0xEE) {
      out.add(Uint8List.sublistView(b, marker, end));
    } else if ((code >= 0xE3 && code <= 0xEF) || code == 0xFE) {
      // Other application segments and comments: dropped.
    } else {
      out.add(Uint8List.sublistView(b, marker, end));
    }
    i = end;
  }
}

bool _isExif(Uint8List b, int payload, int end) =>
    payload + 6 <= end && _ascii(b, payload, payload + 6) == 'Exif\u0000\u0000';

/// The EXIF orientation (tag 0x0112) of the first EXIF segment, or null.
int? _jpegOrientation(Uint8List b) {
  var i = 2;
  try {
    while (i + 4 <= b.length && b[i] == 0xFF) {
      final code = b[i + 1];
      if (code == 0xFF) {
        i += 1;
        continue;
      }
      if (code == 0xDA || code == 0xD9) return null;
      if (code == 0x01 || (code >= 0xD0 && code <= 0xD7)) {
        i += 2;
        continue;
      }
      final length = _u16be(b, i + 2);
      if (length < 2 || i + 2 + length > b.length) return null;
      final payload = i + 4;
      final end = i + 2 + length;
      if (code == 0xE1 && _isExif(b, payload, end)) {
        return _tiffOrientation(b, payload + 6, end);
      }
      i = end;
    }
  } on RangeError {
    return null;
  }
  return null;
}

int? _tiffOrientation(Uint8List b, int tiff, int end) {
  if (tiff + 8 > end) return null;
  final bool le;
  if (_ascii(b, tiff, tiff + 2) == 'II') {
    le = true;
  } else if (_ascii(b, tiff, tiff + 2) == 'MM') {
    le = false;
  } else {
    return null;
  }
  int u16(int at) => le ? (b[at] | (b[at + 1] << 8)) : _u16be(b, at);
  int u32(int at) => le ? _u32le(b, at) : _u32be(b, at);
  if (u16(tiff + 2) != 0x2A) return null;
  final ifd = tiff + u32(tiff + 4);
  if (ifd < tiff || ifd + 2 > end) return null;
  final count = u16(ifd);
  for (var n = 0; n < count; n++) {
    final entry = ifd + 2 + n * 12;
    if (entry + 12 > end) return null;
    if (u16(entry) == 0x0112 && u16(entry + 2) == 3) return u16(entry + 8);
  }
  return null;
}

/// A big-endian TIFF block holding one EXIF tag: the orientation (26 bytes).
Uint8List _orientationTiff(int orientation) => Uint8List.fromList([
  0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // "MM", 42, offset of IFD0
  0x00, 0x01, // one entry
  0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, // tag 0x0112, SHORT, one value
  (orientation >> 8) & 0xff, orientation & 0xff, 0x00, 0x00, // the value, padded to 4 bytes
  0x00, 0x00, 0x00, 0x00, // no next IFD
]);

/// A complete APP1 segment holding one EXIF tag: orientation.
Uint8List _minimalExif(int orientation) {
  final payload = [...'Exif'.codeUnits, 0, 0, ..._orientationTiff(orientation)];
  final length = payload.length + 2;
  return Uint8List.fromList([0xFF, 0xE1, (length >> 8) & 0xff, length & 0xff, ...payload]);
}

// --------------------------------------------------------------------- PNG

/// Ancillary chunks that change how pixels are shown or animated, and so stay. Everything else
/// that is ancillary (text, EXIF, time, private chunks) goes. Critical chunks always stay.
const _pngKeepAncillary = {'gAMA', 'sRGB', 'iCCP', 'cHRM', 'pHYs', 'tRNS', 'bKGD', 'sBIT', 'acTL', 'fcTL', 'fdAT'};

Uint8List? _stripPng(Uint8List b) {
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, 8));
  var pos = 8;
  while (true) {
    if (pos + 12 > b.length) return null;
    final length = _u32be(b, pos);
    final total = 12 + length;
    if (length < 0 || pos + total > b.length) return null;
    final type = _ascii(b, pos + 4, pos + 8);
    final critical = (b[pos + 4] & 0x20) == 0;
    final keep = critical || _pngKeepAncillary.contains(type);
    if (keep) out.add(Uint8List.sublistView(b, pos, pos + total));
    pos += total;
    if (type == 'IEND') break;
  }
  return out.toBytes();
}

// -------------------------------------------------------------------- WebP

/// Drops the EXIF (kept only as the orientation, see JPEG) and XMP chunks, and clears their flags
/// in VP8X. Sizes are rewritten.
Uint8List? _stripWebp(Uint8List b) {
  final riffEnd = 8 + _u32le(b, 4);
  if (riffEnd > b.length || riffEnd < 12) return null;
  final orientation = _webpOrientation(b, riffEnd);
  final keepOrientation = orientation != null && orientation != 1;
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, 12));
  var pos = 12;
  while (pos + 8 <= riffEnd) {
    final id = _ascii(b, pos, pos + 4);
    final size = _u32le(b, pos + 4);
    final padded = size + (size & 1);
    final end = pos + 8 + padded;
    if (pos + 8 + size > riffEnd) return null;
    if (id == 'EXIF') {
      if (keepOrientation) {
        final tiff = _orientationTiff(orientation);
        out.add([0x45, 0x58, 0x49, 0x46, tiff.length, 0, 0, 0, ...tiff]); // "EXIF", size, block
      }
    } else if (id == 'XMP ') {
      // dropped
    } else if (id == 'VP8X' && size >= 1) {
      final chunk = Uint8List.fromList(b.sublist(pos, end > riffEnd ? riffEnd : end));
      chunk[8] &= ~0x04; // XMP present flag
      if (keepOrientation) {
        chunk[8] |= 0x08; // EXIF present flag
      } else {
        chunk[8] &= ~0x08;
      }
      out.add(chunk);
    } else {
      out.add(Uint8List.sublistView(b, pos, end > riffEnd ? riffEnd : end));
    }
    pos = end;
  }
  final result = out.toBytes();
  _putU32le(result, 4, result.length - 8);
  return result;
}

/// The EXIF orientation inside a WebP file's EXIF chunk, or null.
int? _webpOrientation(Uint8List b, int riffEnd) {
  var pos = 12;
  try {
    while (pos + 8 <= riffEnd) {
      final id = _ascii(b, pos, pos + 4);
      final size = _u32le(b, pos + 4);
      if (pos + 8 + size > riffEnd) return null;
      if (id == 'EXIF') {
        var tiff = pos + 8;
        final end = tiff + size;
        if (_isExif(b, tiff, end)) tiff += 6;
        return _tiffOrientation(b, tiff, end);
      }
      pos += 8 + size + (size & 1);
    }
  } on RangeError {
    return null;
  }
  return null;
}

// --------------------------------------------------------------------- GIF

/// Drops comment extensions and application extensions other than the NETSCAPE2.0 and ANIMEXTS1.0
/// loop extensions. Image data, palettes and graphic control blocks are copied as they are.
Uint8List? _stripGif(Uint8List b) {
  if (b.length < 13) return null;
  final packed = b[10];
  final globalTable = (packed & 0x80) != 0 ? 3 * (1 << ((packed & 0x07) + 1)) : 0;
  var pos = 13 + globalTable;
  if (pos > b.length) return null;
  final out = BytesBuilder(copy: false)..add(Uint8List.sublistView(b, 0, pos));
  while (true) {
    if (pos >= b.length) return null;
    final introducer = b[pos];
    if (introducer == 0x3B) {
      out.add(const [0x3B]);
      return out.toBytes();
    }
    if (introducer == 0x21) {
      if (pos + 2 > b.length) return null;
      final label = b[pos + 1];
      final end = _gifSubBlocksEnd(b, pos + 2);
      if (end == null) return null;
      final appId = (label == 0xFF && pos + 14 <= b.length && b[pos + 2] == 11)
          ? _ascii(b, pos + 3, pos + 14)
          : null;
      final isLoop = appId == 'NETSCAPE2.0' || appId == 'ANIMEXTS1.0';
      if (label == 0xFE || (label == 0xFF && !isLoop)) {
        // comment or other application data: dropped
      } else {
        out.add(Uint8List.sublistView(b, pos, end));
      }
      pos = end;
    } else if (introducer == 0x2C) {
      if (pos + 10 > b.length) return null;
      final imagePacked = b[pos + 9];
      final localTable = (imagePacked & 0x80) != 0 ? 3 * (1 << ((imagePacked & 0x07) + 1)) : 0;
      final dataStart = pos + 10 + localTable + 1; // after the LZW minimum code size
      if (dataStart > b.length) return null;
      final end = _gifSubBlocksEnd(b, dataStart);
      if (end == null) return null;
      out.add(Uint8List.sublistView(b, pos, end));
      pos = end;
    } else {
      return null;
    }
  }
}

/// The index just after the sub-block chain that starts at [from] (its zero terminator), or null.
int? _gifSubBlocksEnd(Uint8List b, int from) {
  var p = from;
  while (true) {
    if (p >= b.length) return null;
    final n = b[p];
    p++;
    if (n == 0) return p;
    p += n;
  }
}
