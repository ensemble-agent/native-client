import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:xterm/xterm.dart';
import '../models/ensemble_types.dart';
import '../services/ensemble_api_client.dart';
import '../services/app_logger.dart';
import '../theme/ensemble_theme.dart';
import 'download_actions.dart';
import 'markdown_renderer.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';

class WorkspaceFileRequest {
  const WorkspaceFileRequest({
    required this.path,
    this.line,
    required this.nonce,
  });

  final String path;
  final int? line;
  final int nonce;
}

class WorkspacePanel extends StatefulWidget {
  const WorkspacePanel({
    super.key,
    required this.conversationId,
    required this.apiClient,
    required this.onClose,
    this.requestedFile,
    this.onArtifactPresented,
    this.maxUploadSizeMb,
    this.onShowToast,
  });

  final String conversationId;
  final EnsembleApiClient apiClient;
  final VoidCallback onClose;
  final WorkspaceFileRequest? requestedFile;
  final ValueChanged<ArtifactItem>? onArtifactPresented;
  final int? maxUploadSizeMb;
  final ValueChanged<String>? onShowToast;

  @override
  State<WorkspacePanel> createState() => _WorkspacePanelState();
}

class _WorkspacePanelState extends State<WorkspacePanel>
    with SingleTickerProviderStateMixin {
  String _tab = 'files'; // 'files' | 'terminal'
  late final AnimationController _tabSlideCtrl;
  String _currentPath = '.';
  final String _rootPath = '/workspace';
  List<WorkspaceFileEntry> _entries = [];
  bool _loadingFiles = false;
  String? _fileError;

  WorkspaceFileContent? _openFile;
  final TextEditingController _editorCtrl = TextEditingController();
  final ScrollController _editorScrollCtrl = ScrollController();
  final SmoothScrollController _fileListScrollCtrl = SmoothScrollController();
  final SmoothScrollController _previewScrollCtrl = SmoothScrollController();
  bool _dirty = false;
  bool _savingFile = false;
  bool _savedRecently = false;
  Timer? _savedTimer;
  bool _uploading = false;
  bool _previewMarkdown = false;
  int? _highlightedLine;
  Uint8List? _openImageBytes;
  int _dirSeq = 0;
  int _fileSeq = 0;

  @override
  void initState() {
    super.initState();
    _tabSlideCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
    if (widget.requestedFile != null) {
      _handleRequestedFile(widget.requestedFile!);
    } else {
      _loadDirectory('.');
    }
  }

  @override
  void didUpdateWidget(covariant WorkspacePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _currentPath = '.';
      _openFile = null;
      _openImageBytes = null;
      _dirty = false;
      _fileSeq++;
      _loadDirectory('.');
    }
    if (widget.requestedFile != null &&
        widget.requestedFile?.nonce != oldWidget.requestedFile?.nonce) {
      _handleRequestedFile(widget.requestedFile!);
    }
  }

  Future<void> _handleRequestedFile(WorkspaceFileRequest req) async {
    _setTab('files');
    var clean = req.path.trim();
    if (clean.startsWith('/workspace/')) {
      clean = clean.substring('/workspace/'.length);
    } else if (clean == '/workspace' || clean == '/') {
      clean = '';
    }
    clean = clean.replaceAll(RegExp(r'^/+'), '');
    if (clean.isEmpty) {
      await _loadDirectory('.');
      return;
    }
    // The server may find the file in a subfolder, so the listing follows the
    // resolved path.
    final resolved = await _openFileByPath(clean, lineHint: req.line);
    if (!mounted || widget.requestedFile?.nonce != req.nonce) return;
    final path = resolved ?? clean;
    final slash = path.lastIndexOf('/');
    final parent = slash > 0 ? path.substring(0, slash) : '.';
    if (resolved == null && !_dirty) {
      setState(() {
        _openFile = null;
        _openImageBytes = null;
      });
    }
    await _loadDirectory(parent, keepError: resolved == null, quiet: true);
  }

  void _setTab(String next) {
    if (_tab == next) return;
    setState(() => _tab = next);
    _tabSlideCtrl.animateSpringTo(
      next == 'terminal' ? 1.0 : 0.0,
      spring: EnsembleSprings.ui,
    );
  }

  @override
  void dispose() {
    _savedTimer?.cancel();
    _tabSlideCtrl.dispose();
    _editorCtrl.dispose();
    _editorScrollCtrl.dispose();
    _fileListScrollCtrl.dispose();
    _previewScrollCtrl.dispose();
    super.dispose();
  }

  /// [quiet] failures leave the current error and view alone.
  Future<void> _loadDirectory(
    String path, {
    bool keepError = false,
    bool quiet = false,
  }) async {
    final seq = ++_dirSeq;
    setState(() {
      _loadingFiles = true;
      if (!keepError) _fileError = null;
    });
    try {
      final res = await widget.apiClient.fetchWorkspaceFiles(
        widget.conversationId,
        path: path,
      );
      if (!mounted || seq != _dirSeq) return;
      setState(() {
        _currentPath = res.path.isEmpty ? '.' : res.path;
        _entries = res.entries;
        _loadingFiles = false;
      });
    } catch (e) {
      if (!mounted || seq != _dirSeq) return;
      setState(() {
        if (!quiet) _fileError = e.toString();
        _loadingFiles = false;
      });
    }
  }

  Future<void> _openEntry(WorkspaceFileEntry entry) async {
    if (entry.isDirectory) {
      await _loadDirectory(entry.path);
      return;
    }
    await _openFileByPath(entry.path, nameHint: entry.name, sizeHint: entry.size, modifiedHint: entry.modifiedAt);
  }

  /// Returns the path of the opened file, or null if it could not be opened.
  Future<String?> _openFileByPath(
    String path, {
    String? nameHint,
    int? sizeHint,
    int? modifiedHint,
    int? lineHint,
  }) async {
    final seq = ++_fileSeq;
    setState(() {
      _loadingFiles = true;
      _fileError = null;
      _openImageBytes = null;
      _highlightedLine = lineHint;
      _savedRecently = false;
    });
    try {
      final name = nameHint ?? path.split('/').last;
      final mime = detectMimeType(name);
      if (mime.startsWith('image/') && !mime.contains('svg')) {
        final url = widget.apiClient.workspaceDownloadUrl(
          widget.conversationId,
          path,
          inline: true,
        );
        final bytes = await widget.apiClient.downloadAuthenticatedBytes(url);
        if (!mounted || seq != _fileSeq) return null;
        setState(() {
          _openImageBytes = bytes;
          _openFile = WorkspaceFileContent(
            path: path,
            name: name,
            size: sizeHint ?? bytes.length,
            modifiedAt: modifiedHint ?? 0,
            mimeType: mime,
            isBinary: true,
            tooLarge: false,
            content: '',
          );
          _dirty = false;
          _loadingFiles = false;
        });
        return path;
      }

      final content = await widget.apiClient.fetchWorkspaceFileContent(
        widget.conversationId,
        path,
      );
      if (!mounted || seq != _fileSeq) return null;
      final resolved = content.path.isEmpty ? path : content.path;
      setState(() {
        _openFile = content.path.isEmpty
            ? WorkspaceFileContent(
                path: path,
                name: name,
                size: content.size,
                modifiedAt: content.modifiedAt,
                mimeType: content.mimeType,
                isBinary: content.isBinary,
                tooLarge: content.tooLarge,
                content: content.content,
              )
            : content;
        _editorCtrl.text = content.content;
        _dirty = false;
        _previewMarkdown =
            lineHint == null && resolved.toLowerCase().endsWith('.md');
        _loadingFiles = false;
      });
      if (lineHint != null && lineHint > 0 && !content.isBinary && !content.tooLarge) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || seq != _fileSeq || !_editorScrollCtrl.hasClients) return;
          final targetY = ((lineHint - 1) * 18.75 - 48.0)
              .clamp(0.0, _editorScrollCtrl.position.maxScrollExtent);
          _editorScrollCtrl.jumpTo(targetY);
        });
      }
      return resolved;
    } catch (e) {
      if (!mounted || seq != _fileSeq) return null;
      setState(() {
        _fileError = e.toString();
        _loadingFiles = false;
      });
      return null;
    }
  }

  Future<void> _download(String path) => downloadWithToast(
        context,
        filename: path.split('/').last,
        write: (file) => widget.apiClient.downloadToFile(
          widget.apiClient.workspaceDownloadUrl(widget.conversationId, path),
          file,
        ),
      );

  Future<void> _saveCurrentFile() async {
    final file = _openFile;
    if (file == null || file.isBinary || file.tooLarge || _savingFile) return;
    setState(() => _savingFile = true);
    try {
      await widget.apiClient.saveWorkspaceFileContent(
        widget.conversationId,
        file.path,
        _editorCtrl.text,
      );
      if (!mounted) return;
      setState(() {
        _dirty = false;
        _savingFile = false;
        _savedRecently = true;
      });
      _savedTimer?.cancel();
      _savedTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _savedRecently = false);
      });
      widget.onShowToast?.call('Saved ${file.name}');
      await _loadDirectory(_currentPath, quiet: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fileError = 'Save failed: $e';
        _savingFile = false;
      });
    }
  }

  Future<void> _presentArtifact() async {
    final file = _openFile;
    if (file == null || file.isBinary || file.tooLarge) return;
    try {
      final created = await widget.apiClient.presentWorkspaceArtifact(
        widget.conversationId,
        filePath: file.path,
      );
      widget.onArtifactPresented?.call(created);
    } catch (e) {
      if (mounted) {
        setState(() => _fileError = 'Present failed: $e');
      }
    }
  }

  Future<void> _createItem({required bool isFolder}) async {
    final ctrl = TextEditingController();
    final t = context.tokens;
    String? name;
    try {
      name = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: t.popover,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: t.border),
          ),
          title: Text(
            isFolder ? 'New Folder' : 'New File',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: t.text),
          ),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
            style: TextStyle(color: t.text, fontSize: 14),
            decoration: InputDecoration(
              hintText: isFolder ? 'folder-name' : 'script.py',
              hintStyle: TextStyle(color: t.textMuted),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
              style: FilledButton.styleFrom(
                backgroundColor: t.text,
                foregroundColor: t.bg,
              ),
              child: const Text('Create'),
            ),
          ],
        ),
      );
    } finally {
      ctrl.dispose();
    }
    if (name == null || name.isEmpty) return;

    final targetPath = _currentPath == '.' || _currentPath.isEmpty
        ? name
        : '$_currentPath/$name';
    try {
      if (isFolder) {
        await widget.apiClient.createWorkspaceFolder(
          widget.conversationId,
          targetPath,
        );
        await _loadDirectory(_currentPath);
      } else {
        await widget.apiClient.saveWorkspaceFileContent(
          widget.conversationId,
          targetPath,
          '',
        );
        await _loadDirectory(_currentPath, quiet: true);
        await _openFileByPath(targetPath);
      }
    } catch (e) {
      if (mounted) setState(() => _fileError = e.toString());
    }
  }

  Future<void> _uploadFiles() async {
    if (_uploading) return;
    final files = await openFiles();
    if (files.isEmpty) return;
    final maxMb = widget.maxUploadSizeMb;
    setState(() {
      _uploading = true;
      _fileError = null;
    });
    try {
      for (final f in files) {
        final bytes = await f.readAsBytes();
        if (maxMb != null && maxMb > 0 && bytes.length > maxMb * 1024 * 1024) {
          throw EnsembleApiException(
            '${f.name} exceeds the $maxMb MB upload limit.',
            413,
          );
        }
        await widget.apiClient.uploadWorkspaceFile(
          conversationId: widget.conversationId,
          dir: _currentPath == '.' ? '' : _currentPath,
          filename: f.name,
          bytes: bytes,
        );
      }
      widget.onShowToast?.call(
        files.length == 1
            ? 'Uploaded ${files.first.name}'
            : 'Uploaded ${files.length} files',
      );
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) setState(() => _fileError = 'Upload failed: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _confirmDeleteEntry(WorkspaceFileEntry entry) async {
    final t = context.tokens;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.popover,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: t.border),
        ),
        title: Text(
          entry.isDirectory ? 'Delete Folder' : 'Delete File',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: t.text),
        ),
        content: Text(
          'Delete "${entry.name}"${entry.isDirectory ? ' and its contents' : ''}? This cannot be undone.',
          style: TextStyle(fontSize: 13.5, color: t.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE11D48),
              foregroundColor: Colors.white,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _deleteEntry(entry);
    }
  }

  Future<void> _deleteEntry(WorkspaceFileEntry entry) async {
    try {
      await widget.apiClient.deleteWorkspaceFile(
        widget.conversationId,
        entry.path,
      );
      if (_openFile?.path == entry.path) {
        setState(() {
          _openFile = null;
          _openImageBytes = null;
          _dirty = false;
        });
      }
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) setState(() => _fileError = e.toString());
    }
  }

  String _parentPath() {
    if (_currentPath == '.' || _currentPath.isEmpty) return '.';
    final parts = _currentPath.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.length <= 1) return '.';
    return parts.sublist(0, parts.length - 1).join('/');
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '${bytes}B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final isFiles = _tab == 'files';

    return Container(
      color: t.bg,
      child: Column(
        children: [
          // Header bar with Apple spring Files / Terminal switcher + Close
          Material(
            color: t.sidebar,
            child: Container(
              height: 50,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: t.border)),
              ),
              child: Row(
                children: [
                  _WorkspaceTabSwitch(
                    activeTab: _tab,
                    onChanged: _setTab,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        _rootPath,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 11,
                          color: t.textMuted,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    onPressed: widget.onClose,
                    tooltip: 'Close Workspace',
                    icon: Icon(LucideIcons.x, size: 17, color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: AnimatedBuilder(
              animation: _tabSlideCtrl,
              builder: (_, _) {
                final v = _tabSlideCtrl.value;
                final filesOpacity = (1.0 - v).clamp(0.0, 1.0);
                final termOpacity = v.clamp(0.0, 1.0);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    IgnorePointer(
                      ignoring: !isFiles,
                      child: Opacity(
                        opacity: filesOpacity,
                        child: FractionalTranslation(
                          translation: Offset(-0.04 * v, 0),
                          child: _buildFilesView(t),
                        ),
                      ),
                    ),
                    IgnorePointer(
                      ignoring: isFiles,
                      child: Opacity(
                        opacity: termOpacity,
                        child: FractionalTranslation(
                          translation: Offset(0.04 * (1.0 - v), 0),
                          child: _WorkspaceTerminalView(
                            conversationId: widget.conversationId,
                            apiClient: widget.apiClient,
                            isActive: !isFiles,
                            onProcessExit: () => _loadDirectory(_currentPath, quiet: true),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilesView(EnsembleTokens t) {
    if (_openFile != null) {
      return _buildFileEditorView(t, _openFile!);
    }
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: t.border)),
          ),
          child: Row(
            children: [
              IconButton(
                onPressed: _currentPath == '.' || _currentPath.isEmpty
                    ? null
                    : () => _loadDirectory(_parentPath()),
                tooltip: 'Up',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  LucideIcons.cornerLeftUp,
                  size: 16,
                  color: _currentPath == '.' || _currentPath.isEmpty
                      ? t.textMuted
                      : t.text,
                ),
              ),
              Expanded(
                child: EnsembleHorizontalScroll(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: () => _loadDirectory('.'),
                        borderRadius: BorderRadius.circular(5),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: Text(
                            '/workspace',
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: _currentPath == '.' || _currentPath.isEmpty
                                  ? t.text
                                  : t.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      if (_currentPath != '.' && _currentPath.isNotEmpty)
                        for (var i = 0; i < _currentPath.split('/').where((p) => p.isNotEmpty).length; i++)
                          Builder(
                            builder: (_) {
                              final parts = _currentPath.split('/').where((p) => p.isNotEmpty).toList();
                              final seg = parts[i];
                              final target = parts.sublist(0, i + 1).join('/');
                              final isLast = i == parts.length - 1;
                              return Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '/',
                                    style: TextStyle(
                                      fontFamily: 'JetBrainsMono',
                                      fontSize: 12,
                                      color: t.textMuted,
                                    ),
                                  ),
                                  InkWell(
                                    onTap: isLast ? null : () => _loadDirectory(target),
                                    borderRadius: BorderRadius.circular(5),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                      child: Text(
                                        seg,
                                        style: TextStyle(
                                          fontFamily: 'JetBrainsMono',
                                          fontSize: 12,
                                          fontWeight: isLast ? FontWeight.w600 : FontWeight.w400,
                                          color: isLast ? t.text : t.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                    ],
                  ),
                ),
              ),
              IconButton(
                onPressed: () => _createItem(isFolder: false),
                tooltip: 'New File',
                visualDensity: VisualDensity.compact,
                icon: Icon(LucideIcons.filePlus, size: 16, color: t.textSecondary),
              ),
              IconButton(
                onPressed: () => _createItem(isFolder: true),
                tooltip: 'New Folder',
                visualDensity: VisualDensity.compact,
                icon: Icon(LucideIcons.folderPlus, size: 16, color: t.textSecondary),
              ),
              IconButton(
                onPressed: _uploading ? null : _uploadFiles,
                tooltip: _uploading ? 'Uploading...' : 'Upload File',
                visualDensity: VisualDensity.compact,
                icon: _uploading
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: t.textSecondary,
                        ),
                      )
                    : Icon(LucideIcons.upload, size: 16, color: t.textSecondary),
              ),
              IconButton(
                onPressed: _loadingFiles ? null : () => _loadDirectory(_currentPath),
                tooltip: 'Refresh',
                visualDensity: VisualDensity.compact,
                icon: _loadingFiles
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: t.textSecondary,
                        ),
                      )
                    : Icon(LucideIcons.refreshCw, size: 15, color: t.textSecondary),
              ),
            ],
          ),
        ),
        if (_fileError != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: const Color(0x1AF43F5E),
            child: Text(
              _fileError!,
              style: const TextStyle(fontSize: 12, color: Color(0xFFFB7185)),
            ),
          ),
        Expanded(
          child: _loadingFiles
              ? Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: t.textMuted,
                  ),
                )
              : _entries.isEmpty
                  ? Center(
                      child: Text(
                        'Empty directory',
                        style: TextStyle(fontSize: 13, color: t.textMuted),
                      ),
                    )
                  : ListView.separated(
                      controller: _fileListScrollCtrl,
                      padding: const EdgeInsets.all(8),
                      itemCount: _entries.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 2),
                      itemBuilder: (_, i) {
                        final entry = _entries[i];
                        return Material(
                          color: Colors.transparent,
                          child: InkWell(
                            mouseCursor: SystemMouseCursors.click,
                            onTap: () => _openEntry(entry),
                            borderRadius: BorderRadius.circular(10),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    entry.isDirectory
                                        ? LucideIcons.folder
                                        : detectMimeType(entry.name).startsWith('image/')
                                            ? LucideIcons.image
                                            : LucideIcons.fileCode,
                                    size: 16,
                                    color: entry.isDirectory
                                        ? const Color(0xFFF59E0B)
                                        : detectMimeType(entry.name).startsWith('image/')
                                            ? EnsembleTokens.mint
                                            : EnsembleTokens.cyan,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      entry.name,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: entry.isDirectory
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        color: t.text,
                                      ),
                                    ),
                                  ),
                                  if (!entry.isDirectory)
                                    Text(
                                      _formatSize(entry.size),
                                      style: TextStyle(
                                        fontFamily: 'JetBrainsMono',
                                        fontSize: 11,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  const SizedBox(width: 6),
                                  if (!entry.isDirectory)
                                    InkWell(
                                      key: ValueKey('download-${entry.path}'),
                                      mouseCursor: SystemMouseCursors.click,
                                      onTap: () => _download(entry.path),
                                      borderRadius: BorderRadius.circular(6),
                                      child: Padding(
                                        padding: const EdgeInsets.all(6),
                                        child: Icon(
                                          LucideIcons.download,
                                          size: 14,
                                          color: t.textMuted,
                                        ),
                                      ),
                                    ),
                                  InkWell(
                                    mouseCursor: SystemMouseCursors.click,
                                    onTap: () => _confirmDeleteEntry(entry),
                                    borderRadius: BorderRadius.circular(6),
                                    child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: Icon(
                                        LucideIcons.trash2,
                                        size: 14,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _buildFileEditorView(EnsembleTokens t, WorkspaceFileContent file) {
    final isMd = file.path.toLowerCase().endsWith('.md');
    final canPresentArtifact = !file.isBinary && !file.tooLarge;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: t.border)),
          ),
          child: Row(
            children: [
              IconButton(
                onPressed: () {
                  setState(() {
                    _openFile = null;
                    _openImageBytes = null;
                    _dirty = false;
                    _fileError = null;
                  });
                },
                visualDensity: VisualDensity.compact,
                icon: Icon(LucideIcons.arrowLeft, size: 17, color: t.text),
              ),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        file.path,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: t.text,
                        ),
                      ),
                    ),
                    if (_highlightedLine != null && _highlightedLine! > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: t.border),
                        ),
                        child: Text(
                          'L$_highlightedLine',
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 10.5,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ],
                    if (_dirty) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: const Color(0x1AF59E0B),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: const Text(
                          'Unsaved',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFFF59E0B),
                          ),
                        ),
                      ),
                    ] else if (_savedRecently) ...[
                      const SizedBox(width: 6),
                      const Icon(
                        LucideIcons.check,
                        size: 13,
                        color: EnsembleTokens.mint,
                      ),
                    ],
                  ],
                ),
              ),
              if (isMd && !file.isBinary)
                IconButton(
                  onPressed: () =>
                      setState(() => _previewMarkdown = !_previewMarkdown),
                  tooltip: _previewMarkdown ? 'Edit Markdown' : 'Preview Markdown',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _previewMarkdown ? LucideIcons.code : LucideIcons.eye,
                    size: 16,
                    color: t.textSecondary,
                  ),
                ),
              IconButton(
                onPressed: () => _download(file.path),
                tooltip: 'Download',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  LucideIcons.download,
                  size: 16,
                  color: t.textSecondary,
                ),
              ),
              if (canPresentArtifact)
                IconButton(
                  onPressed: _presentArtifact,
                  tooltip: 'Present as Artifact',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    LucideIcons.panelRightOpen,
                    size: 16,
                    color: EnsembleTokens.mint,
                  ),
                ),
              if (canPresentArtifact) ...[
                const SizedBox(width: 4),
                FilledButton(
                  onPressed: (_dirty && !_savingFile) ? _saveCurrentFile : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: t.text,
                    foregroundColor: t.bg,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    minimumSize: Size.zero,
                  ),
                  child: Text(
                    _savingFile ? 'Saving...' : 'Save',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (_fileError != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: const Color(0x1AF43F5E),
            child: Text(
              _fileError!,
              style: const TextStyle(fontSize: 12, color: Color(0xFFFB7185)),
            ),
          ),
        Expanded(
          child: _openImageBytes != null
              ? Container(
                  color: const Color(0x0D000000),
                  child: InteractiveViewer(
                    child: Center(
                      child: Image.memory(_openImageBytes!, fit: BoxFit.contain),
                    ),
                  ),
                )
              : file.isBinary || file.tooLarge
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            file.isBinary
                                ? 'Binary file (${_formatSize(file.size)})'
                                : 'File exceeds 2 MB editor limit (${_formatSize(file.size)})',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: t.textMuted),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: () => _download(file.path),
                            style: FilledButton.styleFrom(
                              backgroundColor: t.text,
                              foregroundColor: t.bg,
                            ),
                            icon: const Icon(LucideIcons.download, size: 15),
                            label: const Text('Download'),
                          ),
                        ],
                      ),
                    )
                  : _previewMarkdown
                          ? SingleChildScrollView(
                              controller: _previewScrollCtrl,
                              padding: const EdgeInsets.all(16),
                              child: MarkdownRenderer(
                                content: _editorCtrl.text,
                                enableSelectionArea: true,
                                conversationId: widget.conversationId,
                                resolveDownloadUrl: (cid, p) => widget.apiClient
                                    .workspaceDownloadUrl(cid, p, inline: true),
                                fetchBytes:
                                    widget.apiClient.downloadAuthenticatedBytes,
                                onOpenWorkspaceFile: (p, {line}) {
                                  _openFileByPath(p, lineHint: line);
                                },
                              ),
                            )
                          : CallbackShortcuts(
                              bindings: {
                                const SingleActivator(
                                  LogicalKeyboardKey.keyS,
                                  control: true,
                                ): () {
                                  if (_dirty && !_savingFile) _saveCurrentFile();
                                },
                                const SingleActivator(
                                  LogicalKeyboardKey.keyS,
                                  meta: true,
                                ): () {
                                  if (_dirty && !_savingFile) _saveCurrentFile();
                                },
                              },
                              child: TextField(
                                controller: _editorCtrl,
                                scrollController: _editorScrollCtrl,
                                maxLines: null,
                                expands: true,
                                onChanged: (_) {
                                  if (!_dirty) {
                                    setState(() {
                                      _dirty = true;
                                      _savedRecently = false;
                                    });
                                  }
                                },
                                textAlignVertical: TextAlignVertical.top,
                                style: TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 12.5,
                                  height: 1.5,
                                  color: t.text,
                                ),
                                decoration: const InputDecoration(
                                  border: InputBorder.none,
                                  contentPadding: EdgeInsets.all(14),
                                ),
                              ),
                            ),
        ),
      ],
    );
  }
}

class _WorkspaceTabSwitch extends StatelessWidget {
  const _WorkspaceTabSwitch({
    required this.activeTab,
    required this.onChanged,
  });

  final String activeTab;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final idx = activeTab == 'terminal' ? 1 : 0;

    return Container(
      width: 216,
      height: 34,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: t.border),
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final slotW = constraints.maxWidth / 2;
          return Stack(
            children: [
              SpringSegmentedIndicator(
                activeIndex: idx,
                slotWidth: slotW,
                child: Container(
                  decoration: BoxDecoration(
                    color: t.text,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x22000000),
                        blurRadius: 4,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox.expand(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onChanged('files'),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Icon(
                                LucideIcons.folderTree,
                                size: 13.5,
                                color: idx == 0 ? t.bg : t.textSecondary,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'Files',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.0,
                                    fontWeight: FontWeight.w500,
                                    color: idx == 0 ? t.bg : t.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    ),
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onChanged('terminal'),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Icon(
                                LucideIcons.terminal,
                                size: 13.5,
                                color: idx == 1 ? t.bg : t.textSecondary,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  'Terminal',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.0,
                                    fontWeight: FontWeight.w500,
                                    color: idx == 1 ? t.bg : t.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _WorkspaceTerminalView extends StatefulWidget {
  const _WorkspaceTerminalView({
    required this.conversationId,
    required this.apiClient,
    required this.isActive,
    this.onProcessExit,
  });

  final String conversationId;
  final EnsembleApiClient apiClient;
  final bool isActive;
  final VoidCallback? onProcessExit;

  @override
  State<_WorkspaceTerminalView> createState() => _WorkspaceTerminalViewState();
}

class _WorkspaceTerminalViewState extends State<_WorkspaceTerminalView>
    with WidgetsBindingObserver {
  late final Terminal _terminal;
  final FocusNode _focusNode = FocusNode();
  WebSocket? _ws;
  String _status = 'connecting'; // connecting | ready | exited | error
  String? _error;
  bool _ctrlActive = false;
  bool _altActive = false;
  double _fontSize = 13.0;
  int _lastCols = 80;
  int _lastRows = 24;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _terminal = Terminal(maxLines: 5000);
    _terminal.onOutput = _handleTerminalOutput;
    _terminal.onResize = (cols, rows, _, _) {
      _lastCols = cols > 0 ? cols : _lastCols;
      _lastRows = rows > 0 ? rows : _lastRows;
      _sendWsResize(_lastCols, _lastRows);
    };
    _connect();
  }

  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  void _handleTerminalOutput(String raw) {
    final sock = _ws;
    if (sock == null || sock.readyState != WebSocket.open) return;

    var out = raw;
    if (_ctrlActive && out.length == 1) {
      final code = out.toUpperCase().codeUnitAt(0);
      if (code >= 64 && code <= 95) {
        out = String.fromCharCode(code - 64);
      }
      setState(() => _ctrlActive = false);
    }
    if (_altActive) {
      out = '\x1b$out';
      setState(() => _altActive = false);
    }
    sock.add(jsonEncode({'type': 'input', 'data': out}));
  }

  void _sendWsResize(int cols, int rows) {
    final sock = _ws;
    if (sock == null || sock.readyState != WebSocket.open) return;
    final c = cols.clamp(20, 400);
    final r = rows.clamp(6, 200);
    sock.add(jsonEncode({'type': 'resize', 'cols': c, 'rows': r}));
  }

  @override
  void didUpdateWidget(covariant _WorkspaceTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _disconnect();
      _terminal.write('\x1bc');
      _connect();
    } else if (widget.isActive && !oldWidget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _sendWsResize(_terminal.viewWidth, _terminal.viewHeight);
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.dispose();
    _disconnect();
    super.dispose();
  }

  void _disconnect() {
    final sock = _ws;
    _ws = null;
    try {
      sock?.close();
    } catch (_) {}
  }

  Future<void> _connect() async {
    setState(() {
      _status = 'connecting';
      _error = null;
    });

    final cookie = widget.apiClient.sessionCookie ?? '';
    final cols = _terminal.viewWidth > 0 ? _terminal.viewWidth : _lastCols;
    final rows = _terminal.viewHeight > 0 ? _terminal.viewHeight : _lastRows;
    final uri = widget.apiClient.wsUriFor('/ws/workspace-terminal', {
      'conversationId': widget.conversationId,
      'cols': '$cols',
      'rows': '$rows',
    });

    try {
      final ws = await WebSocket.connect(
        uri.toString(),
        headers: {if (cookie.isNotEmpty) 'Cookie': cookie},
      ).timeout(const Duration(seconds: 12));
      if (!mounted) {
        await ws.close();
        return;
      }
      _ws = ws;

      ws.listen(
        (raw) {
          if (raw is! String) return;
          try {
            final msg = jsonDecode(raw) as Map<String, dynamic>;
            final type = msg['type']?.toString();
            if (type == 'ready') {
              if (mounted) setState(() => _status = 'ready');
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  _sendWsResize(
                    _terminal.viewWidth > 0 ? _terminal.viewWidth : _lastCols,
                    _terminal.viewHeight > 0 ? _terminal.viewHeight : _lastRows,
                  );
                }
              });
            } else if (type == 'output') {
              final data = msg['data']?.toString() ?? '';
              _terminal.write(data);
            } else if (type == 'exit') {
              if (mounted) setState(() => _status = 'exited');
              final code = msg['exitCode'] ?? msg['code'];
              final codeLabel = code != null ? ' (exit $code)' : '';
              _terminal.write('\r\n\x1b[90m[Process exited$codeLabel]\x1b[0m\r\n');
              widget.onProcessExit?.call();
            } else if (type == 'error') {
              final err = msg['message']?.toString() ??
                  msg['error']?.toString() ??
                  'Terminal error';
              if (mounted) {
                setState(() {
                  _status = 'error';
                  _error = err;
                });
              }
              _terminal.write('\r\n\x1b[31m$err\x1b[0m\r\n');
            }
          } catch (_) {}
        },
        onDone: () {
          if (_ws == ws && mounted) {
            setState(() => _status = 'exited');
          }
        },
        onError: (Object err) {
          AppLogger.instance.warn(
            'Terminal socket error: ${AppLogger.describeError(err)}',
          );
          if (_ws == ws && mounted) {
            setState(() {
              _status = 'error';
              _error = err.toString();
            });
          }
        },
      );
    } catch (e) {
      AppLogger.instance.warn(
        'Terminal connection failed: ${AppLogger.describeError(e)}',
      );
      if (mounted) {
        setState(() {
          _status = 'error';
          _error = 'Failed to connect terminal: $e';
        });
      }
    }
  }

  void _sendSequence(String seq) {
    final sock = _ws;
    if (sock != null && sock.readyState == WebSocket.open) {
      final out = _altActive && !seq.startsWith('\x1b') ? '\x1b$seq' : seq;
      sock.add(jsonEncode({'type': 'input', 'data': out}));
    }
    if (_ctrlActive || _altActive) {
      setState(() {
        _ctrlActive = false;
        _altActive = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final view = View.of(context);
    final rawKbHeight = view.viewInsets.bottom / view.devicePixelRatio;
    final keyboardOpen = widget.isActive && rawKbHeight > 40;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          color: const Color(0xFF141414),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _status == 'ready'
                      ? EnsembleTokens.mint
                      : _status == 'connecting'
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFFF43F5E),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _status == 'ready'
                    ? 'bash'
                    : _status == 'connecting'
                        ? 'Connecting...'
                        : (_error ?? 'Disconnected'),
                style: const TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: 11.5,
                  color: Color(0xFFB4B4B4),
                ),
              ),
              const Spacer(),
              // Font / terminal grid resize controls + restart
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: () => setState(() => _fontSize = (_fontSize - 1).clamp(9.0, 20.0)),
                borderRadius: BorderRadius.circular(6),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    'A-',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: Color(0xFFB4B4B4),
                    ),
                  ),
                ),
              ),
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: () => setState(() => _fontSize = (_fontSize + 1).clamp(9.0, 20.0)),
                borderRadius: BorderRadius.circular(6),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    'A+',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: Color(0xFFB4B4B4),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: _status == 'ready' ? () => _sendSequence('\x03') : null,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    'Ctrl+C',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: _status == 'ready'
                          ? const Color(0xFFB4B4B4)
                          : const Color(0xFF5A5A5A),
                    ),
                  ),
                ),
              ),
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: () => _terminal.write('\x1b[2J\x1b[3J\x1b[H'),
                borderRadius: BorderRadius.circular(6),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    'Clear',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: Color(0xFFB4B4B4),
                    ),
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  _disconnect();
                  _terminal.write('\x1bc');
                  _connect();
                },
                icon: const Icon(LucideIcons.rotateCcw,
                    size: 13, color: Color(0xFFB4B4B4)),
                label: const Text(
                  'Restart',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFFB4B4B4)),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: const Color(0xFF0E0E0E),
            child: TerminalView(
              _terminal,
              focusNode: _focusNode,
              autofocus: false,
              autoResize: true,
              padding: const EdgeInsets.all(6),
              textStyle: TerminalStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: _fontSize,
              ),
            ),
          ),
        ),
        // Full-width terminal key bar shown ONLY while software keyboard is open
        if (keyboardOpen)
          Material(
            color: t.sidebar,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.border)),
              ),
            child: Row(
              children: [
                Expanded(
                  child: _TermKeyButton(
                    label: 'Ctrl',
                    active: _ctrlActive,
                    onTap: () {
                      setState(() => _ctrlActive = !_ctrlActive);
                      _focusNode.requestFocus();
                    },
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: 'Alt',
                    active: _altActive,
                    onTap: () {
                      setState(() => _altActive = !_altActive);
                      _focusNode.requestFocus();
                    },
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: 'Esc',
                    onTap: () => _sendSequence('\x1b'),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: 'Tab',
                    onTap: () => _sendSequence('\t'),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: '←',
                    onTap: () => _sendSequence('\x1b[D'),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: '↑',
                    onTap: () => _sendSequence('\x1b[A'),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: '↓',
                    onTap: () => _sendSequence('\x1b[B'),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _TermKeyButton(
                    label: '→',
                    onTap: () => _sendSequence('\x1b[C'),
                  ),
                ),
              ],
            ),
          ),
          ),
      ],
    );
  }
}

class _TermKeyButton extends StatelessWidget {
  const _TermKeyButton({
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? EnsembleTokens.mint : t.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active ? EnsembleTokens.mint : t.border,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontFamily: 'JetBrainsMono',
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: active ? Colors.black : t.text,
          ),
        ),
      ),
      ),
    );
  }
}
