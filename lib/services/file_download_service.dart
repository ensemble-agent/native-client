import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

typedef FileWriter = Future<void> Function(File target);

/// Saves a file where the user chooses: the native save dialog on desktop, the
/// system "create document" picker on Android.
class FileDownloadService {
  static FileDownloadService instance = FileDownloadService();

  static const MethodChannel channel =
      MethodChannel('dev.ensemble.ensemble_client/files');

  /// Returns false if the user cancelled. [write] streams the content into the
  /// given file, so large downloads are never held in memory.
  Future<bool> save({
    required String filename,
    required FileWriter write,
  }) async {
    final name = safeFilename(filename);
    return Platform.isAndroid
        ? _saveWithPicker(name, write)
        : _saveWithDialog(name, write);
  }

  Future<bool> _saveWithDialog(String name, FileWriter write) async {
    final location = await getSaveLocation(suggestedName: name);
    if (location == null) return false;
    // Partial downloads must not replace an existing file.
    final part = File('${location.path}.part');
    try {
      await write(part);
      await part.rename(location.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
    return true;
  }

  Future<bool> _saveWithPicker(String name, FileWriter write) async {
    final dir = await (await getTemporaryDirectory()).createTemp('download');
    try {
      final staged = File('${dir.path}/$name');
      await write(staged);
      return await channel
              .invokeMethod<bool>('saveFile', {'path': staged.path}) ??
          false;
    } finally {
      await dir.delete(recursive: true);
    }
  }

  static String safeFilename(String raw) {
    final name = raw
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_')
        .trim();
    return name.isEmpty || name == '.' || name == '..' ? 'download' : name;
  }
}
