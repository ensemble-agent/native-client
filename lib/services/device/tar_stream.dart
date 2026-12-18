import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const int kTarBlockSize = 512;
const int kMaxTarMetadataBytes = 1024 * 1024;
const int _kMaxOctalFileSize = 0x1FFFFFFFF; // 8 GiB - 1 (11 octal digits)
final RegExp _kDrivePrefixPattern = RegExp(r'^[A-Za-z]:');
final Uint8List _kZeroBlock = Uint8List(kTarBlockSize);

sealed class TarException implements Exception {
  const TarException(this.message);
  final String message;

  @override
  String toString() => message;
}

class TarFormatException extends TarException {
  const TarFormatException(super.message);
}

class TarPathException extends TarException {
  const TarPathException(super.message);
}

class TarLimitException extends TarException {
  const TarLimitException(super.message);
}

class TarAlreadyExistsException extends TarException {
  const TarAlreadyExistsException(super.message);
}

class TarCancelledException extends TarException {
  const TarCancelledException([super.message = 'Transfer cancelled.']);
}

class TarExtractResult {
  const TarExtractResult({
    required this.archiveBytes,
    required this.unpackedBytes,
    required this.files,
    required this.skipped,
  });

  final int archiveBytes;
  final int unpackedBytes;
  final int files;
  final int skipped;
}

class TarPlanEntry {
  const TarPlanEntry({
    required this.relativePath,
    required this.fsPath,
    required this.isDirectory,
    required this.size,
    required this.mode,
    required this.mtimeSeconds,
  });

  final String relativePath;
  final String fsPath;
  final bool isDirectory;
  final int size;
  final int mode;
  final int mtimeSeconds;
}

class TarDirectoryPlan {
  const TarDirectoryPlan({
    required this.entries,
    required this.fileCount,
    required this.skippedCount,
    required this.totalFileBytes,
    required this.totalArchiveBytes,
  });

  final List<TarPlanEntry> entries;
  final int fileCount;
  final int skippedCount;
  final int totalFileBytes;
  final int totalArchiveBytes;
}

/// Validates and normalizes a tar entry name into safe relative path segments.
///
/// Returns an empty list for the root directory (`.`, `./`, or empty).
/// Rejects NUL bytes, absolute paths, Windows drive prefixes, backslashes, and
/// any `..` segment.
List<String> validateTarEntryPath(String rawName) {
  if (rawName.contains('\x00')) {
    throw const TarPathException('Tar entry path contains a NUL byte.');
  }
  if (rawName.startsWith('/') || rawName.startsWith(r'\')) {
    throw TarPathException('Tar entry uses an absolute path: $rawName');
  }
  if (_kDrivePrefixPattern.hasMatch(rawName)) {
    throw TarPathException('Tar entry uses a drive-prefixed path: $rawName');
  }
  if (rawName.contains(r'\')) {
    throw TarPathException('Tar entry contains a backslash: $rawName');
  }

  final normalized = <String>[];
  for (final segment in rawName.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      throw TarPathException('Tar entry contains path traversal: $rawName');
    }
    normalized.add(segment);
  }
  return normalized;
}

/// Scans [rootDir] without following symlinks and computes exact tar metadata
/// and byte counts before streaming. Fails fast if [maxBytes] is exceeded.
Future<TarDirectoryPlan> scanDirectoryForTar(
  Directory rootDir, {
  required int maxBytes,
  bool Function()? isCancelled,
}) async {
  final entries = <TarPlanEntry>[];
  var fileCount = 0;
  var skippedCount = 0;
  var totalFileBytes = 0;
  // Trailing two 512-byte zero blocks.
  var totalArchiveBytes = kTarBlockSize * 2;

  void checkLimits() {
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }
    if (totalFileBytes > maxBytes) {
      throw TarLimitException(
        'Directory contents exceed maxBytes limit ($maxBytes).',
      );
    }
    if (totalArchiveBytes > maxBytes) {
      throw TarLimitException(
        'Tar archive exceeds maxBytes limit ($maxBytes).',
      );
    }
  }

  Future<void> walk(Directory current, String prefix) async {
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }

    final children = await current.list(followLinks: false).toList();
    children.sort((a, b) => a.path.compareTo(b.path));

    for (final child in children) {
      if (isCancelled?.call() == true) {
        throw const TarCancelledException();
      }

      final type = await FileSystemEntity.type(child.path, followLinks: false);
      final name = _pathBasename(child.path);
      final relPath = prefix.isEmpty ? name : '$prefix/$name';

      if (type == FileSystemEntityType.directory) {
        final stat = await child.stat();
        final entry = TarPlanEntry(
          relativePath: '$relPath/',
          fsPath: child.path,
          isDirectory: true,
          size: 0,
          mode: (stat.mode & 0x1FF) == 0 ? 0x1ED : (stat.mode & 0x1FF), // 0755
          mtimeSeconds: _unixSeconds(stat.modified),
        );
        entries.add(entry);
        totalArchiveBytes += _encodedEntryBytes(entry);
        checkLimits();
        await walk(Directory(child.path), relPath);
      } else if (type == FileSystemEntityType.file) {
        final stat = await child.stat();
        final size = stat.size;
        if (size < 0) {
          skippedCount++;
          continue;
        }
        final entry = TarPlanEntry(
          relativePath: relPath,
          fsPath: child.path,
          isDirectory: false,
          size: size,
          mode: (stat.mode & 0x1FF) == 0 ? 0x1A4 : (stat.mode & 0x1FF), // 0644
          mtimeSeconds: _unixSeconds(stat.modified),
        );
        entries.add(entry);
        fileCount++;
        totalFileBytes += size;
        totalArchiveBytes += _encodedEntryBytes(entry);
        checkLimits();
      } else {
        // Symlinks, FIFOs, sockets, devices, etc.
        skippedCount++;
      }
    }
  }

  checkLimits();
  await walk(rootDir, '');
  checkLimits();

  return TarDirectoryPlan(
    entries: entries,
    fileCount: fileCount,
    skippedCount: skippedCount,
    totalFileBytes: totalFileBytes,
    totalArchiveBytes: totalArchiveBytes,
  );
}

/// Streams a POSIX ustar (with PAX extended headers when needed) tar archive
/// directly from disk according to [plan].
Stream<List<int>> streamTarFromPlan(
  TarDirectoryPlan plan, {
  required int maxBytes,
  bool Function()? isCancelled,
}) async* {
  var archiveBytes = 0;
  var fileBytes = 0;

  void checkBudget(int extraArchiveBytes) {
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }
    if (archiveBytes + extraArchiveBytes > maxBytes) {
      throw TarLimitException(
        'Tar archive exceeds maxBytes limit ($maxBytes).',
      );
    }
  }

  for (final entry in plan.entries) {
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }

    final headerChunks = _buildEntryHeaders(entry);
    for (final chunk in headerChunks) {
      checkBudget(chunk.length);
      archiveBytes += chunk.length;
      yield chunk;
    }

    if (!entry.isDirectory) {
      final type = await FileSystemEntity.type(entry.fsPath, followLinks: false);
      if (type != FileSystemEntityType.file) {
        throw TarFormatException(
          'Source file changed during upload: ${entry.relativePath}',
        );
      }

      var writtenForEntry = 0;
      await for (final chunk in File(entry.fsPath).openRead()) {
        if (isCancelled?.call() == true) {
          throw const TarCancelledException();
        }
        writtenForEntry += chunk.length;
        fileBytes += chunk.length;
        if (writtenForEntry > entry.size) {
          throw TarFormatException(
            'Source file grew during upload: ${entry.relativePath}',
          );
        }
        if (fileBytes > maxBytes) {
          throw TarLimitException(
            'Directory contents exceed maxBytes limit ($maxBytes).',
          );
        }
        checkBudget(chunk.length);
        archiveBytes += chunk.length;
        yield chunk;
      }

      if (writtenForEntry != entry.size) {
        throw TarFormatException(
          'Source file changed size during upload: ${entry.relativePath}',
        );
      }

      final pad = _paddingForSize(entry.size);
      if (pad > 0) {
        checkBudget(pad);
        archiveBytes += pad;
        yield Uint8List.sublistView(_kZeroBlock, 0, pad);
      }
    }
  }

  // Standard POSIX end-of-archive: two 512-byte zero blocks.
  for (var i = 0; i < 2; i++) {
    checkBudget(kTarBlockSize);
    archiveBytes += kTarBlockSize;
    yield _kZeroBlock;
  }
}

/// Safely extracts an uncompressed POSIX ustar/pax tar stream into
/// [destinationPath], enforcing [maxBytes] on both archive bytes and unpacked
/// file sizes, skipping non-regular entries, and staging into a temp directory
/// so failures leave [destinationPath] untouched.
Future<TarExtractResult> extractTarStream(
  Stream<List<int>> source,
  String destinationPath, {
  required bool overwrite,
  required int maxBytes,
  bool Function()? isCancelled,
}) async {
  final destEntityType =
      FileSystemEntity.typeSync(destinationPath, followLinks: false);
  if (destEntityType != FileSystemEntityType.notFound) {
    if (!overwrite) {
      throw TarAlreadyExistsException(
        'Destination already exists: $destinationPath',
      );
    }
    if (destEntityType != FileSystemEntityType.directory) {
      throw TarFormatException(
        'Cannot extract tar archive onto non-directory: $destinationPath',
      );
    }
  }

  final destDir = Directory(destinationPath);
  final destExisted = destEntityType == FileSystemEntityType.directory;
  final stagingDir = await _createStagingDir(destDir, destExisted: destExisted);

  final reader = _BoundedTarReader(
    source,
    maxArchiveBytes: maxBytes,
    isCancelled: isCancelled,
  );

  var unpackedBytes = 0;
  var files = 0;
  var skipped = 0;
  var seenAnyBlock = false;
  final createdRelFiles = <String>{};

  Map<String, String> globalPax = <String, String>{};
  Map<String, String>? nextPax;
  String? nextGnuLongName;

  try {
    while (true) {
      final header = await reader.readHeaderOrEof();
      if (header == null) {
        if (!seenAnyBlock) {
          throw const TarFormatException('Empty tar archive.');
        }
        break;
      }
      seenAnyBlock = true;

      if (_isAllZero(header)) {
        // Consume optional second EOF zero block cleanly (still counting toward maxBytes).
        final second = await reader.readOptionalHeader();
        if (second != null && !_isAllZero(second)) {
          // Non-zero after a single zero block is malformed, ignore trailing?
          // Better to reject strictly malformed archives.
          throw const TarFormatException('Unexpected data after tar EOF block.');
        }
        break;
      }

      _verifyHeaderChecksum(header);

      final rawType = header[156];
      final headerSize = _parseTarSize(header);
      if (headerSize < 0) {
        throw const TarFormatException('Invalid negative entry size in tar.');
      }

      // PAX global extended header ('g')
      if (rawType == 0x67 /* 'g' */) {
        final data = await reader.readMetadataBytes(headerSize);
        globalPax = {...globalPax, ..._parsePaxRecords(data)};
        await reader.skipPadding(headerSize);
        continue;
      }

      // PAX per-file extended header ('x')
      if (rawType == 0x78 /* 'x' */) {
        final data = await reader.readMetadataBytes(headerSize);
        nextPax = _parsePaxRecords(data);
        await reader.skipPadding(headerSize);
        continue;
      }

      // GNU long name ('L')
      if (rawType == 0x4C /* 'L' */) {
        final data = await reader.readMetadataBytes(headerSize);
        nextGnuLongName = _decodeNullTerminatedUtf8(data);
        await reader.skipPadding(headerSize);
        continue;
      }

      // GNU long link target ('K') - ignore safely (links are skipped anyway).
      if (rawType == 0x4B /* 'K' */) {
        await reader.readMetadataBytes(headerSize);
        await reader.skipPadding(headerSize);
        continue;
      }

      // Resolve effective metadata from PAX / GNU headers.
      final effectivePax = nextPax == null
          ? globalPax
          : <String, String>{...globalPax, ...nextPax};
      final rawName = effectivePax['path'] ??
          nextGnuLongName ??
          _parseUstarName(header);
      final effectiveSize = _parsePaxSize(effectivePax['size']) ?? headerSize;

      nextPax = null;
      nextGnuLongName = null;

      if (effectiveSize < 0) {
        throw const TarFormatException('Invalid entry size in tar.');
      }

      // Directory ('5', or legacy regular entry ending with '/')
      final isDir = rawType == 0x35 /* '5' */ ||
          ((rawType == 0x30 /* '0' */ || rawType == 0) && rawName.endsWith('/'));

      // Regular file ('0' or NUL byte)
      final isFile = !isDir && (rawType == 0x30 /* '0' */ || rawType == 0);

      if (!isDir && !isFile) {
        // Skip symlinks ('2'), hardlinks ('1'), devices ('3','4'), FIFOs ('6'), etc.
        skipped++;
        await reader.skipBytes(effectiveSize);
        await reader.skipPadding(effectiveSize);
        continue;
      }

      final segments = validateTarEntryPath(rawName);
      if (segments.isEmpty) {
        // Root directory entry (`.` or `./`).
        if (effectiveSize > 0) {
          await reader.skipBytes(effectiveSize);
          await reader.skipPadding(effectiveSize);
        }
        continue;
      }

      final relPath = segments.join(Platform.pathSeparator);
      final stagedPath = '${stagingDir.path}${Platform.pathSeparator}$relPath';

      if (isDir) {
        await Directory(stagedPath).create(recursive: true);
        if (effectiveSize > 0) {
          await reader.skipBytes(effectiveSize);
          await reader.skipPadding(effectiveSize);
        }
        continue;
      }

      // Regular file.
      if (!overwrite && !createdRelFiles.add(relPath)) {
        throw TarAlreadyExistsException(
          'Duplicate entry in tar archive: $rawName',
        );
      }
      if (overwrite) {
        createdRelFiles.add(relPath);
      }

      if (unpackedBytes + effectiveSize > maxBytes) {
        throw TarLimitException(
          'Unpacked archive size exceeds maxBytes limit ($maxBytes).',
        );
      }

      final outFile = File(stagedPath);
      await outFile.parent.create(recursive: true);
      final sink = outFile.openWrite();
      try {
        await reader.pipeExactToSink(effectiveSize, sink);
        await sink.flush();
      } finally {
        await sink.close();
      }
      await reader.skipPadding(effectiveSize);

      unpackedBytes += effectiveSize;
      files++;
    }

    // Drain any trailing bytes only if needed? Check EOF cleanly.
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }

    // Commit staging directory into destination.
    if (!destExisted) {
      if (FileSystemEntity.typeSync(destinationPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        if (!overwrite) {
          throw TarAlreadyExistsException(
            'Destination already exists: $destinationPath',
          );
        }
        await _commitStagingIntoExisting(
          stagingDir,
          destDir,
          isCancelled: isCancelled,
        );
      } else {
        await destDir.parent.create(recursive: true);
        await stagingDir.rename(destinationPath);
      }
    } else {
      await _commitStagingIntoExisting(
        stagingDir,
        destDir,
        isCancelled: isCancelled,
      );
    }

    return TarExtractResult(
      archiveBytes: reader.bytesRead,
      unpackedBytes: unpackedBytes,
      files: files,
      skipped: skipped,
    );
  } finally {
    await reader.close();
    if (await stagingDir.exists()) {
      try {
        await stagingDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}

Future<Directory> _createStagingDir(
  Directory destDir, {
  required bool destExisted,
}) async {
  final random = math.Random.secure();
  final suffix = List<int>.generate(8, (_) => random.nextInt(256))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  final name = '.ensemble-tar-$suffix';

  if (!destExisted) {
    await destDir.parent.create(recursive: true);
    final dir = Directory('${destDir.parent.path}${Platform.pathSeparator}$name');
    await dir.create(recursive: false);
    return dir;
  }

  try {
    final parentDir = Directory('${destDir.parent.path}${Platform.pathSeparator}$name');
    await parentDir.create(recursive: false);
    return parentDir;
  } on FileSystemException {
    // Fallback if destination exists inside a non-writable parent directory.
    final innerDir = Directory('${destDir.path}${Platform.pathSeparator}$name');
    await innerDir.create(recursive: false);
    return innerDir;
  }
}

Future<void> _commitStagingIntoExisting(
  Directory stagingDir,
  Directory destDir, {
  bool Function()? isCancelled,
}) async {
  final destReal = await destDir.resolveSymbolicLinks();
  final sep = Platform.pathSeparator;
  final stagedDirs = <List<String>>[];
  final stagedFiles = <({String stagedPath, List<String> segments})>[];

  Future<void> verifyParentsReadOnly(
    List<String> segments, {
    required bool isDir,
  }) async {
    var current = destReal;
    final limit = isDir ? segments.length : segments.length - 1;
    for (var i = 0; i < limit; i++) {
      current = '$current$sep${segments[i]}';
      final t = FileSystemEntity.typeSync(current, followLinks: false);
      if (t == FileSystemEntityType.link) {
        throw TarPathException(
          'Destination contains a symlink directory along path: ${segments.join('/')}',
        );
      }
      if (t == FileSystemEntityType.file) {
        throw TarFormatException(
          'Destination path component is a file, expected directory: ${segments.join('/')}',
        );
      }
      if (t == FileSystemEntityType.notFound) {
        // Parent does not exist yet; deeper segments will be created fresh in
        // the commit pass, so no existing symlink can live below this point.
        return;
      }
      final resolved = await Directory(current).resolveSymbolicLinks();
      if (!_isWithinRoot(resolved, destReal)) {
        throw TarPathException(
          'Resolved path escapes destination directory: ${segments.join('/')}',
        );
      }
    }
  }

  // Phase 1: read-only preflight walk over the entire staging tree so any
  // symlink-directory escape or file-vs-dir conflict aborts before touching
  // destDir.
  Future<void> preflightDir(
    Directory currentStage,
    List<String> prefixSegments,
  ) async {
    final children = await currentStage.list(followLinks: false).toList();
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      if (isCancelled?.call() == true) {
        throw const TarCancelledException();
      }
      final name = _pathBasename(child.path);
      final segments = <String>[...prefixSegments, name];
      final type = FileSystemEntity.typeSync(child.path, followLinks: false);

      if (type == FileSystemEntityType.directory) {
        await verifyParentsReadOnly(segments, isDir: true);
        stagedDirs.add(segments);
        await preflightDir(Directory(child.path), segments);
      } else if (type == FileSystemEntityType.file) {
        await verifyParentsReadOnly(segments, isDir: false);
        final targetPath = '$destReal$sep${segments.join(sep)}';
        final targetType =
            FileSystemEntity.typeSync(targetPath, followLinks: false);
        if (targetType == FileSystemEntityType.directory) {
          throw TarFormatException(
            'Cannot overwrite directory with file: ${segments.join('/')}',
          );
        }
        stagedFiles.add((stagedPath: child.path, segments: segments));
      }
    }
  }

  await preflightDir(stagingDir, const <String>[]);

  // Phase 2: commit validated directories and files into destDir.
  Future<void> ensureParents(List<String> segments, {required bool isDir}) async {
    var current = destReal;
    final limit = isDir ? segments.length : segments.length - 1;
    for (var i = 0; i < limit; i++) {
      current = '$current$sep${segments[i]}';
      final t = FileSystemEntity.typeSync(current, followLinks: false);
      if (t == FileSystemEntityType.link) {
        throw TarPathException(
          'Destination contains a symlink directory along path: ${segments.join('/')}',
        );
      }
      if (t == FileSystemEntityType.file) {
        throw TarFormatException(
          'Destination path component is a file, expected directory: ${segments.join('/')}',
        );
      }
      if (t == FileSystemEntityType.notFound) {
        await Directory(current).create();
      }
      final resolved = await Directory(current).resolveSymbolicLinks();
      if (!_isWithinRoot(resolved, destReal)) {
        throw TarPathException(
          'Resolved path escapes destination directory: ${segments.join('/')}',
        );
      }
    }
  }

  for (final segments in stagedDirs) {
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }
    await ensureParents(segments, isDir: true);
  }

  for (final file in stagedFiles) {
    if (isCancelled?.call() == true) {
      throw const TarCancelledException();
    }
    await ensureParents(file.segments, isDir: false);
    final targetPath = '$destReal$sep${file.segments.join(sep)}';
    final targetType =
        FileSystemEntity.typeSync(targetPath, followLinks: false);
    if (targetType == FileSystemEntityType.directory) {
      throw TarFormatException(
        'Cannot overwrite directory with file: ${file.segments.join('/')}',
      );
    }
    if (targetType == FileSystemEntityType.link) {
      await Link(targetPath).delete();
    }
    await File(file.stagedPath).rename(targetPath);
  }
}

bool _isWithinRoot(String candidate, String root) {
  final sep = Platform.pathSeparator;
  final normalizedRoot = root.endsWith(sep) ? root : '$root$sep';
  if (candidate == root) return true;
  if (Platform.isWindows) {
    return candidate.toLowerCase().startsWith(normalizedRoot.toLowerCase());
  }
  return candidate.startsWith(normalizedRoot);
}

class _BoundedTarReader {
  _BoundedTarReader(
    Stream<List<int>> source, {
    required this.maxArchiveBytes,
    this.isCancelled,
  }) : _iterator = StreamIterator<List<int>>(source);

  final StreamIterator<List<int>> _iterator;
  final int maxArchiveBytes;
  final bool Function()? isCancelled;

  List<int> _current = const <int>[];
  int _offset = 0;
  int bytesRead = 0;
  bool _eof = false;

  Future<void> close() async {
    await _iterator.cancel();
  }

  Future<bool> _ensureChunk() async {
    while (_offset >= _current.length) {
      if (isCancelled?.call() == true) {
        throw const TarCancelledException();
      }
      if (_eof) return false;
      final hasMore = await _iterator.moveNext();
      if (!hasMore) {
        _eof = true;
        return false;
      }
      _current = _iterator.current;
      _offset = 0;
    }
    return true;
  }

  void _recordBytes(int count) {
    bytesRead += count;
    if (bytesRead > maxArchiveBytes) {
      throw TarLimitException(
        'Tar archive exceeds maxBytes limit ($maxArchiveBytes).',
      );
    }
  }

  Future<Uint8List?> readHeaderOrEof() async {
    final hasAny = await _ensureChunk();
    if (!hasAny) return null;
    final header = Uint8List(kTarBlockSize);
    var filled = 0;
    while (filled < kTarBlockSize) {
      if (!await _ensureChunk()) {
        throw const TarFormatException('Truncated tar header.');
      }
      final available = _current.length - _offset;
      final take = math.min(kTarBlockSize - filled, available);
      _recordBytes(take);
      header.setRange(filled, filled + take, _current, _offset);
      _offset += take;
      filled += take;
    }
    return header;
  }

  Future<Uint8List?> readOptionalHeader() async {
    final hasAny = await _ensureChunk();
    if (!hasAny) return null;
    final header = Uint8List(kTarBlockSize);
    var filled = 0;
    while (filled < kTarBlockSize) {
      if (!await _ensureChunk()) {
        return null;
      }
      final available = _current.length - _offset;
      final take = math.min(kTarBlockSize - filled, available);
      _recordBytes(take);
      header.setRange(filled, filled + take, _current, _offset);
      _offset += take;
      filled += take;
    }
    return header;
  }

  Future<Uint8List> readMetadataBytes(int count) async {
    if (count > kMaxTarMetadataBytes) {
      throw TarFormatException(
        'Tar metadata entry too large ($count bytes).',
      );
    }
    if (bytesRead + count > maxArchiveBytes) {
      throw TarLimitException(
        'Tar archive exceeds maxBytes limit ($maxArchiveBytes).',
      );
    }
    final out = Uint8List(count);
    var filled = 0;
    while (filled < count) {
      if (!await _ensureChunk()) {
        throw const TarFormatException('Truncated tar metadata entry.');
      }
      final available = _current.length - _offset;
      final take = math.min(count - filled, available);
      _recordBytes(take);
      out.setRange(filled, filled + take, _current, _offset);
      _offset += take;
      filled += take;
    }
    return out;
  }

  Future<void> pipeExactToSink(int count, IOSink sink) async {
    if (bytesRead + count > maxArchiveBytes) {
      throw TarLimitException(
        'Tar archive exceeds maxBytes limit ($maxArchiveBytes).',
      );
    }
    Stream<List<int>> exactChunks() async* {
      var remaining = count;
      while (remaining > 0) {
        if (!await _ensureChunk()) {
          throw const TarFormatException('Truncated tar file entry.');
        }
        final available = _current.length - _offset;
        final take = math.min(remaining, available);
        _recordBytes(take);
        final slice = (_offset == 0 && take == _current.length)
            ? _current
            : _current.sublist(_offset, _offset + take);
        _offset += take;
        remaining -= take;
        yield slice;
      }
    }

    await sink.addStream(exactChunks());
  }

  Future<void> skipBytes(int count) async {
    if (bytesRead + count > maxArchiveBytes) {
      throw TarLimitException(
        'Tar archive exceeds maxBytes limit ($maxArchiveBytes).',
      );
    }
    var remaining = count;
    while (remaining > 0) {
      if (!await _ensureChunk()) {
        throw const TarFormatException('Truncated tar entry.');
      }
      final available = _current.length - _offset;
      final take = math.min(remaining, available);
      _recordBytes(take);
      _offset += take;
      remaining -= take;
    }
  }

  Future<void> skipPadding(int entrySize) async {
    final pad = _paddingForSize(entrySize);
    if (pad > 0) {
      await skipBytes(pad);
    }
  }
}

int _encodedEntryBytes(TarPlanEntry entry) {
  var total = kTarBlockSize;
  final chunks = _buildEntryHeaders(entry);
  if (chunks.length > 1) {
    total = 0;
    for (final c in chunks) {
      total += c.length;
    }
  }
  if (!entry.isDirectory) {
    total += entry.size + _paddingForSize(entry.size);
  }
  return total;
}

List<Uint8List> _buildEntryHeaders(TarPlanEntry entry) {
  final nameBytes = utf8.encode(entry.relativePath);
  final isAscii = nameBytes.every((b) => b < 0x80);
  final needsSizePax = entry.size > _kMaxOctalFileSize;

  String? ustarPrefix;
  String ustarName = entry.relativePath;
  var needsPathPax = !isAscii;

  if (!needsPathPax && nameBytes.length > 100) {
    final split = _splitUstarPath(entry.relativePath);
    if (split != null) {
      ustarPrefix = split.prefix;
      ustarName = split.name;
    } else {
      needsPathPax = true;
    }
  }

  final out = <Uint8List>[];
  if (needsPathPax || needsSizePax) {
    final paxBuf = BytesBuilder(copy: false);
    if (needsPathPax) {
      paxBuf.add(_encodePaxRecord('path', entry.relativePath));
    }
    if (needsSizePax) {
      paxBuf.add(_encodePaxRecord('size', '${entry.size}'));
    }
    final paxData = paxBuf.takeBytes();
    final paxName = 'PaxHeader/entry';
    out.add(_buildUstarHeader(
      name: paxName,
      prefix: null,
      mode: 0x1A4, // 0644
      size: paxData.length,
      mtimeSeconds: entry.mtimeSeconds,
      typeFlag: 0x78, // 'x'
    ));
    out.add(paxData);
    final pad = _paddingForSize(paxData.length);
    if (pad > 0) {
      out.add(Uint8List.sublistView(_kZeroBlock, 0, pad));
    }
    if (needsPathPax) {
      ustarName = _asciiFallbackName(entry.relativePath);
      ustarPrefix = null;
    }
  }

  out.add(_buildUstarHeader(
    name: ustarName,
    prefix: ustarPrefix,
    mode: entry.mode,
    size: entry.isDirectory ? 0 : entry.size,
    mtimeSeconds: entry.mtimeSeconds,
    typeFlag: entry.isDirectory ? 0x35 /* '5' */ : 0x30 /* '0' */,
  ));

  return out;
}

({String prefix, String name})? _splitUstarPath(String path) {
  final isDir = path.endsWith('/');
  final trimmed = isDir ? path.substring(0, path.length - 1) : path;
  var idx = trimmed.lastIndexOf('/');
  while (idx > 0) {
    final prefix = trimmed.substring(0, idx);
    final name = trimmed.substring(idx + 1) + (isDir ? '/' : '');
    if (prefix.length <= 155 && name.length <= 100) {
      return (prefix: prefix, name: name);
    }
    idx = trimmed.lastIndexOf('/', idx - 1);
  }
  return null;
}

String _asciiFallbackName(String path) {
  final buf = StringBuffer();
  for (final code in path.runes) {
    buf.write(code < 0x80 ? String.fromCharCode(code) : '_');
    if (buf.length >= 100) break;
  }
  final s = buf.toString();
  return s.isEmpty ? 'entry' : s;
}

List<int> _encodePaxRecord(String key, String value) {
  final body = utf8.encode(' $key=$value\n');
  var len = body.length + 1;
  while (true) {
    final lenBytes = ascii.encode('$len');
    final nextLen = lenBytes.length + body.length;
    if (nextLen == len) {
      return <int>[...lenBytes, ...body];
    }
    len = nextLen;
  }
}

Uint8List _buildUstarHeader({
  required String name,
  required String? prefix,
  required int mode,
  required int size,
  required int mtimeSeconds,
  required int typeFlag,
}) {
  final header = Uint8List(kTarBlockSize);
  _writeAscii(header, 0, 100, name);
  _writeOctal(header, 100, 8, mode & 0x1FF);
  _writeOctal(header, 108, 8, 0); // uid
  _writeOctal(header, 116, 8, 0); // gid
  if (size <= _kMaxOctalFileSize) {
    _writeOctal(header, 124, 12, size);
  } else {
    _writeBase256(header, 124, 12, size);
  }
  _writeOctal(header, 136, 12, mtimeSeconds < 0 ? 0 : mtimeSeconds);
  // Checksum placeholder: 8 ASCII spaces.
  for (var i = 148; i < 156; i++) {
    header[i] = 0x20;
  }
  header[156] = typeFlag;
  // magic: "ustar\0", version: "00"
  header[257] = 0x75; // u
  header[258] = 0x73; // s
  header[259] = 0x74; // t
  header[260] = 0x61; // a
  header[261] = 0x72; // r
  header[262] = 0x00;
  header[263] = 0x30; // 0
  header[264] = 0x30; // 0
  if (prefix != null && prefix.isNotEmpty) {
    _writeAscii(header, 345, 155, prefix);
  }

  var sum = 0;
  for (var i = 0; i < kTarBlockSize; i++) {
    sum += header[i];
  }
  final chkStr = sum.toRadixString(8).padLeft(6, '0');
  for (var i = 0; i < 6; i++) {
    header[148 + i] = chkStr.codeUnitAt(i);
  }
  header[154] = 0x00;
  header[155] = 0x20;
  return header;
}

void _writeAscii(Uint8List dst, int offset, int length, String value) {
  final bytes = utf8.encode(value);
  final copyLen = math.min(bytes.length, length);
  dst.setRange(offset, offset + copyLen, bytes);
}

void _writeOctal(Uint8List dst, int offset, int length, int value) {
  final digits = length - 1;
  final str = value.toRadixString(8).padLeft(digits, '0');
  final start = str.length > digits ? str.length - digits : 0;
  for (var i = 0; i < digits; i++) {
    dst[offset + i] = str.codeUnitAt(start + i);
  }
  dst[offset + digits] = 0;
}

void _writeBase256(Uint8List dst, int offset, int length, int value) {
  dst[offset] = 0x80;
  var v = value;
  for (var i = length - 1; i > 0; i--) {
    dst[offset + i] = v & 0xFF;
    v = v >> 8;
  }
}

int _paddingForSize(int size) {
  final rem = size % kTarBlockSize;
  return rem == 0 ? 0 : kTarBlockSize - rem;
}

bool _isAllZero(Uint8List block) {
  for (final b in block) {
    if (b != 0) return false;
  }
  return true;
}

void _verifyHeaderChecksum(Uint8List header) {
  final expected = _parseOctalField(header, 148, 8);
  var unsignedSum = 0;
  var signedSum = 0;
  for (var i = 0; i < kTarBlockSize; i++) {
    final byte = (i >= 148 && i < 156) ? 0x20 : header[i];
    unsignedSum += byte;
    signedSum += byte >= 128 ? byte - 256 : byte;
  }
  if (expected != unsignedSum && expected != signedSum) {
    throw const TarFormatException('Invalid tar header checksum.');
  }
}

int _parseTarSize(Uint8List header) {
  final first = header[124];
  if ((first & 0x80) != 0) {
    // GNU/POSIX base-256 big-endian integer.
    if ((first & 0x40) != 0) {
      throw const TarFormatException('Negative base-256 tar entry size.');
    }
    var value = first & 0x7F;
    for (var i = 125; i < 136; i++) {
      if (value > 0x007FFFFFFFFFFFFF) {
        throw const TarFormatException('Tar entry size overflows 64-bit integer.');
      }
      value = (value << 8) | header[i];
    }
    return value;
  }
  return _parseOctalField(header, 124, 12);
}

int _parseOctalField(Uint8List header, int offset, int length) {
  var i = offset;
  final end = offset + length;
  while (i < end && (header[i] == 0x20 || header[i] == 0x00)) {
    i++;
  }
  var value = 0;
  for (; i < end; i++) {
    final b = header[i];
    if (b == 0x00 || b == 0x20) break;
    if (b < 0x30 || b > 0x37) {
      throw const TarFormatException('Invalid octal number in tar header.');
    }
    value = value * 8 + (b - 0x30);
  }
  return value;
}

String _parseUstarName(Uint8List header) {
  final name = _decodeNullTerminatedUtf8(
    Uint8List.sublistView(header, 0, 100),
  );
  // Check POSIX ustar magic ("ustar\0"). GNU tar uses "ustar " and may store
  // atime/ctime bytes inside the prefix offset range.
  final isUstar = header[257] == 0x75 &&
      header[258] == 0x73 &&
      header[259] == 0x74 &&
      header[260] == 0x61 &&
      header[261] == 0x72 &&
      header[262] == 0x00;
  if (!isUstar) return name;
  final prefix = _decodeNullTerminatedUtf8(
    Uint8List.sublistView(header, 345, 500),
  );
  if (prefix.isEmpty) return name;
  return '$prefix/$name';
}

String _decodeNullTerminatedUtf8(Uint8List bytes) {
  var end = bytes.length;
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0) {
      end = i;
      break;
    }
  }
  return utf8.decode(Uint8List.sublistView(bytes, 0, end), allowMalformed: true);
}

Map<String, String> _parsePaxRecords(Uint8List data) {
  final result = <String, String>{};
  var offset = 0;
  while (offset < data.length) {
    final spaceIdx = _indexOfByte(data, 0x20, offset);
    if (spaceIdx <= offset) break;
    final lenStr = ascii.decode(Uint8List.sublistView(data, offset, spaceIdx));
    final recordLen = int.tryParse(lenStr);
    if (recordLen == null || recordLen <= 0 || offset + recordLen > data.length) {
      throw const TarFormatException('Invalid PAX extended header record.');
    }
    final recordEnd = offset + recordLen;
    if (data[recordEnd - 1] != 0x0A /* '\n' */) {
      throw const TarFormatException('PAX record missing trailing newline.');
    }
    final eqIdx = _indexOfByte(data, 0x3D /* '=' */, spaceIdx + 1, recordEnd - 1);
    if (eqIdx > spaceIdx + 1) {
      final key = utf8.decode(
        Uint8List.sublistView(data, spaceIdx + 1, eqIdx),
        allowMalformed: true,
      );
      final value = utf8.decode(
        Uint8List.sublistView(data, eqIdx + 1, recordEnd - 1),
        allowMalformed: true,
      );
      result[key] = value;
    }
    offset = recordEnd;
  }
  return result;
}

int? _parsePaxSize(String? raw) {
  if (raw == null) return null;
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed < 0) {
    throw const TarFormatException('Invalid PAX size value.');
  }
  return parsed;
}

int _indexOfByte(Uint8List data, int needle, int start, [int? end]) {
  final limit = end ?? data.length;
  for (var i = start; i < limit; i++) {
    if (data[i] == needle) return i;
  }
  return -1;
}

String _pathBasename(String path) => tarPathBasename(path);

/// Returns the final path segment, handling POSIX, Windows, and mixed
/// `/` and `\` separators.
String tarPathBasename(String path) {
  final idx = math.max(path.lastIndexOf('/'), path.lastIndexOf(r'\'));
  return idx >= 0 ? path.substring(idx + 1) : path;
}

int _unixSeconds(DateTime time) {
  final secs = time.toUtc().millisecondsSinceEpoch ~/ 1000;
  return secs < 0 ? 0 : secs;
}
