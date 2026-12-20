import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pasteboard/pasteboard.dart';

import '../models/ensemble_types.dart';

class ClipboardAttachmentItem {
  const ClipboardAttachmentItem({
    required this.name,
    required this.bytes,
    required this.mimeType,
    this.filePath,
  });

  final String name;
  final Uint8List bytes;
  final String mimeType;
  final String? filePath;
}

class ClipboardAttachmentService {
  ClipboardAttachmentService._();

  static const Duration _readTimeout = Duration(milliseconds: 800);

  /// Optional override used by widget tests to provide deterministic clipboard
  /// attachments without invoking platform channels.
  @visibleForTesting
  static Future<List<ClipboardAttachmentItem>> Function()? testReader;

  /// Reads files or an image from the system clipboard.
  ///
  /// Returns an empty list when no attachable media is present (or if reading
  /// fails), signaling the caller to fall back to standard plain-text paste.
  static Future<List<ClipboardAttachmentItem>> readAttachments() async {
    final override = testReader;
    if (override != null) {
      return override();
    }

    // Desktop platforms: check copied files first (file managers sometimes
    // also populate plain text with the file path).
    if (!kIsWeb &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      final fileItems = await _readClipboardFiles();
      if (fileItems.isNotEmpty) return fileItems;
    }

    // Desktop & Android: check image bytes on the clipboard.
    if (!kIsWeb &&
        (Platform.isLinux ||
            Platform.isWindows ||
            Platform.isMacOS ||
            Platform.isAndroid)) {
      final imageItem = await _readClipboardImage();
      if (imageItem != null) return [imageItem];
    }

    return const [];
  }

  static Future<List<ClipboardAttachmentItem>> _readClipboardFiles() async {
    try {
      final paths = await Pasteboard.files().timeout(
        _readTimeout,
        onTimeout: () => const <String>[],
      );
      if (paths.isEmpty) return const [];

      final items = <ClipboardAttachmentItem>[];
      for (final rawPath in paths) {
        final path = rawPath.trim();
        if (path.isEmpty) continue;
        final file = File(path);
        if (!await file.exists()) continue;
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file) continue;
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        final name = _basename(path);
        items.add(
          ClipboardAttachmentItem(
            name: name.isNotEmpty ? name : 'pasted-file',
            bytes: bytes,
            mimeType: detectMimeType(name),
            filePath: path,
          ),
        );
      }
      return items;
    } catch (_) {
      return const [];
    }
  }

  static Future<ClipboardAttachmentItem?> _readClipboardImage() async {
    try {
      final bytes = await Pasteboard.image.timeout(
        _readTimeout,
        onTimeout: () => null,
      );
      if (bytes == null || bytes.isEmpty) return null;
      final fmt = detectImageFormatFromBytes(bytes);
      final ts = DateTime.now().millisecondsSinceEpoch;
      return ClipboardAttachmentItem(
        name: 'pasted-image-$ts.${fmt.ext}',
        bytes: bytes,
        mimeType: fmt.mimeType,
      );
    } catch (_) {
      return null;
    }
  }

  static String _basename(String path) {
    final parts = path.split(RegExp(r'[/\\]'));
    for (var i = parts.length - 1; i >= 0; i--) {
      if (parts[i].isNotEmpty) return parts[i];
    }
    return path;
  }

  static ({String ext, String mimeType}) detectImageFormatFromBytes(
    Uint8List bytes,
  ) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return (ext: 'png', mimeType: 'image/png');
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return (ext: 'jpg', mimeType: 'image/jpeg');
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return (ext: 'gif', mimeType: 'image/gif');
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return (ext: 'webp', mimeType: 'image/webp');
    }
    return (ext: 'png', mimeType: 'image/png');
  }

  static String extensionFromMimeType(String mimeType) {
    switch (mimeType.toLowerCase().split(';').first.trim()) {
      case 'image/jpeg':
      case 'image/jpg':
        return 'jpg';
      case 'image/gif':
        return 'gif';
      case 'image/webp':
        return 'webp';
      case 'image/svg+xml':
        return 'svg';
      case 'application/pdf':
        return 'pdf';
      case 'text/plain':
        return 'txt';
      default:
        return 'png';
    }
  }
}
