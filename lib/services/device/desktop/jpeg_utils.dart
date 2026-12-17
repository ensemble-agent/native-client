import 'dart:typed_data';

/// Extracts pixel dimensions `(width, height)` from a JPEG byte stream by
/// scanning Start-Of-Frame (SOF) markers. Returns `null` if invalid.
({int width, int height})? readJpegDimensions(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
    return null;
  }

  var offset = 2;
  while (offset + 3 < bytes.length) {
    // Skip any fill 0xFF bytes.
    while (offset < bytes.length && bytes[offset] != 0xFF) {
      offset++;
    }
    while (offset < bytes.length && bytes[offset] == 0xFF) {
      offset++;
    }
    if (offset >= bytes.length) break;

    final marker = bytes[offset];
    offset++;

    // Standalone markers without length field (SOI, EOI, RST0..RST7, TEM).
    if (marker == 0x00 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD9)) {
      if (marker == 0xD9) break; // EOI
      continue;
    }

    if (offset + 1 >= bytes.length) break;
    final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
    if (segmentLength < 2 || offset + segmentLength > bytes.length) {
      break;
    }

    final isSof = (marker >= 0xC0 && marker <= 0xC3) ||
        (marker >= 0xC5 && marker <= 0xC7) ||
        (marker >= 0xC9 && marker <= 0xCB) ||
        (marker >= 0xCD && marker <= 0xCF);
    if (isSof && segmentLength >= 7 && offset + 6 < bytes.length) {
      final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
      final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
      if (width > 0 && height > 0) {
        return (width: width, height: height);
      }
      return null;
    }

    offset += segmentLength;
  }

  return null;
}
