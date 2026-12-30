import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import '../services/app_logger.dart';
import '../services/file_download_service.dart';
import '../theme/ensemble_theme.dart';

/// Shows a brief toast in the root overlay so it is also visible above dialogs
/// such as the image lightbox.
void showOverlayToast(BuildContext context, String message) {
  final overlay = Overlay.of(context, rootOverlay: true);
  final t = context.tokens;
  if (!overlay.mounted) return;

  final entry = OverlayEntry(
    builder: (context) => Positioned(
      top: MediaQuery.paddingOf(context).top + 12,
      left: 16,
      right: 16,
      child: IgnorePointer(
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: t.popover,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: t.border),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 16,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: t.text,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  Timer(const Duration(seconds: 3), () {
    entry.remove();
    entry.dispose();
  });
}

/// Saves a file and reports the outcome with a toast. The toast sits in the root
/// overlay so it is also visible above dialogs such as the image lightbox.
Future<void> downloadWithToast(
  BuildContext context, {
  required String filename,
  required FileWriter write,
}) async {
  final name = FileDownloadService.safeFilename(filename);
  String message;
  try {
    final saved = await FileDownloadService.instance.save(
      filename: name,
      write: write,
    );
    if (!saved) return;
    message = 'Saved $name';
  } catch (e) {
    AppLogger.instance.warn('Download failed: ${AppLogger.describeError(e)}');
    message = 'Could not save $name';
  }
  if (!context.mounted) return;
  showOverlayToast(context, message);
}

FileWriter bytesWriter(List<int> bytes) =>
    (File target) => target.writeAsBytes(bytes, flush: true);
