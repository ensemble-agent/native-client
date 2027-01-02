import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_updater.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

/// Compact, non-intrusive banner shown when an OTA update from GitHub Releases
/// is available, downloading, or verified and ready to install.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.state,
    required this.onDownload,
    required this.onInstall,
    required this.onOpenPermissionSettings,
    required this.onDismiss,
  });

  final AppUpdateState state;
  final VoidCallback onDownload;
  final VoidCallback onInstall;
  final VoidCallback onOpenPermissionSettings;
  final VoidCallback onDismiss;

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = bytes / 1024;
    return '${kb.toStringAsFixed(0)} KB';
  }

  Future<void> _openNotes(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final release = state.release;
    if (!state.showBanner || release == null) {
      return const SizedBox.shrink();
    }

    final t = context.tokens;
    final tag = release.tagName;
    final isReady = state.stage == UpdateStage.readyToInstall;
    final isDownloading = state.stage == UpdateStage.downloading;
    final isVerifying = state.stage == UpdateStage.verifying;
    final isInstalling = state.stage == UpdateStage.installing;
    final needsPerm = state.stage == UpdateStage.needsPermission;
    final hasAsset = state.asset != null;

    final accent = isReady
        ? EnsembleTokens.mint
        : needsPerm
            ? const Color(0xFFF59E0B)
            : EnsembleTokens.cyan;

    final title = state.isRollback
        ? switch (state.stage) {
            UpdateStage.downloading => 'Downloading stable $tag',
            UpdateStage.verifying => 'Verifying stable $tag',
            UpdateStage.readyToInstall => 'Rollback $tag ready',
            UpdateStage.needsPermission => 'Permission needed for $tag',
            UpdateStage.installing => 'Rolling back to $tag…',
            _ => 'Roll back to stable $tag',
          }
        : switch (state.stage) {
            UpdateStage.downloading => 'Downloading Ensemble $tag',
            UpdateStage.verifying => 'Verifying Ensemble $tag',
            UpdateStage.readyToInstall => 'Update $tag ready',
            UpdateStage.needsPermission => 'Permission needed for $tag',
            UpdateStage.installing => 'Installing $tag…',
            _ => 'Update $tag available',
          };

    final subtitle = switch (state.stage) {
      UpdateStage.downloading => state.totalBytes > 0
          ? '${(state.progress * 100).round()}% · ${_formatBytes(state.downloadedBytes)} / ${_formatBytes(state.totalBytes)}'
          : '${_formatBytes(state.downloadedBytes)} downloaded',
      UpdateStage.verifying => 'Checking SHA-256 signature…',
      UpdateStage.readyToInstall => state.isRollback
          ? 'Stable release verified. Restart to roll back.'
          : 'Verified from GitHub Releases. Restart to apply.',
      UpdateStage.needsPermission =>
        'Allow "Install unknown apps" for Ensemble to continue.',
      UpdateStage.installing => state.isRollback
          ? 'Applying stable release package…'
          : 'Applying update package…',
      _ => hasAsset
          ? (state.isRollback
              ? 'Ready to download stable release from GitHub Releases.'
              : release.prerelease
                  ? 'A test release is available on GitHub Releases.'
                  : 'A newer version is available on GitHub Releases.')
          : 'Open GitHub Releases to download this version.',
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringEntrance(
        offsetY: 10,
        initialScale: 0.97,
        duration: const Duration(milliseconds: 220),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: t.popover,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x2A000000),
                blurRadius: 16,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      isReady
                          ? LucideIcons.circleArrowUp
                          : needsPerm
                              ? LucideIcons.shieldAlert
                              : LucideIcons.download,
                      size: 16,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: t.text,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: t.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (isReady)
                    _BannerActionButton(
                      label: 'Install & Restart',
                      primary: true,
                      accent: accent,
                      onTap: onInstall,
                    )
                  else if (needsPerm)
                    _BannerActionButton(
                      label: 'Allow installs',
                      primary: true,
                      accent: accent,
                      onTap: onOpenPermissionSettings,
                    )
                  else if (state.stage == UpdateStage.available && hasAsset)
                    _BannerActionButton(
                      label: 'Update',
                      primary: true,
                      accent: accent,
                      onTap: onDownload,
                    )
                  else if (state.stage == UpdateStage.available && !hasAsset)
                    _BannerActionButton(
                      label: 'Open release',
                      primary: true,
                      accent: accent,
                      onTap: () => _openNotes(release.htmlUrl),
                    ),
                  if (!isInstalling) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Release notes',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        LucideIcons.externalLink,
                        size: 14,
                        color: t.textMuted,
                      ),
                      onPressed: () => _openNotes(release.htmlUrl),
                    ),
                    IconButton(
                      tooltip: 'Later',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        LucideIcons.x,
                        size: 14,
                        color: t.textMuted,
                      ),
                      onPressed: onDismiss,
                    ),
                  ],
                ],
              ),
              if (isDownloading || isVerifying || isInstalling) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    value: isDownloading && state.totalBytes > 0
                        ? state.progress
                        : null,
                    backgroundColor: t.surfaceHover,
                    valueColor: AlwaysStoppedAnimation<Color>(accent),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _BannerActionButton extends StatelessWidget {
  const _BannerActionButton({
    required this.label,
    required this.accent,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final Color accent;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SpringTapScale(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: primary ? accent : t.surfaceHover,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: primary ? EnsembleTokens.ink : t.text,
          ),
        ),
      ),
    );
  }
}
