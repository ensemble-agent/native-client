import 'dart:convert';

typedef WorkspaceLink = ({String path, int? line});

final _externalScheme = RegExp(
  r'^(https?|mailto|tel|data|javascript|blob):',
  caseSensitive: false,
);
final _anyScheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:');
final _lineSuffix = RegExp(r':(\d+)(?:(?::\d+)|(?:-\d+))?$');
final _lineFragment = RegExp(r'^L?(\d+)', caseSensitive: false);
final _percentRun = RegExp(r'(?:%[0-9A-Fa-f]{2})+');

/// Decodes valid `%XX` runs and leaves anything else (a stray `%`) untouched.
String safePercentDecode(String value) =>
    value.replaceAllMapped(_percentRun, (m) {
      final run = m[0]!;
      try {
        return utf8.decode([
          for (var i = 1; i < run.length; i += 3)
            int.parse(run.substring(i, i + 2), radix: 16),
        ]);
      } on FormatException {
        return run;
      }
    });

/// Returns the workspace file a chat link points to, or null for other links.
/// An empty path means the workspace root.
WorkspaceLink? parseWorkspaceFileHref(String rawHref) {
  var href = rawHref.trim();
  if (href.startsWith('<') && href.endsWith('>')) {
    href = href.substring(1, href.length - 1).trim();
  }
  // The markdown parser percent-encodes `<...>` destinations.
  if (href.startsWith('%3C') && href.endsWith('%3E')) {
    href = href.substring(3, href.length - 3).trim();
  }
  if (href.isEmpty || href.startsWith('#') || href.startsWith('//')) return null;
  if (_externalScheme.hasMatch(href)) return null;

  var explicit = false;
  if (href.toLowerCase().startsWith('sandbox:')) {
    href = href.substring('sandbox:'.length);
    explicit = true;
  }
  if (href.toLowerCase().startsWith('file:')) {
    href = href
        .substring('file:'.length)
        .replaceFirst(RegExp(r'^//(localhost(?=/))?', caseSensitive: false), '');
    explicit = true;
  }

  int? line;
  // A '#' followed by a dot or slash is part of the name, not a fragment.
  final hash = href.lastIndexOf('#');
  if (hash >= 0 && !RegExp(r'[./]').hasMatch(href.substring(hash + 1))) {
    final match = _lineFragment.firstMatch(href.substring(hash + 1));
    if (match != null) line = int.tryParse(match[1]!);
    href = href.substring(0, hash);
  }

  if (!explicit &&
      (href.startsWith('/p/') ||
          href.startsWith('/share/') ||
          href.startsWith('/api/'))) {
    final query = href.indexOf('?');
    if (!href.startsWith('/api/') ||
        query < 0 ||
        !href.substring(0, query).endsWith('/files/download')) {
      return null;
    }
    for (final pair in href.substring(query + 1).split('&')) {
      if (!pair.startsWith('path=') || pair.length == 5) continue;
      final path = _clean(
        safePercentDecode(pair.substring(5).replaceAll('+', ' ')),
      );
      return path == null ? null : (path: path, line: line);
    }
    return null;
  }

  final suffix = _lineSuffix.firstMatch(href);
  if (suffix != null) {
    line ??= int.tryParse(suffix[1]!);
    href = href.substring(0, suffix.start);
  }
  if (!explicit && _anyScheme.hasMatch(href)) return null;

  final path = _clean(safePercentDecode(href));
  if (path == null) return null;
  return (path: path, line: line);
}

/// Workspace-relative form of [raw]; null if empty or escaping the workspace.
String? _clean(String raw) {
  var path = raw.trim().replaceAll('\\', '/');
  if (path == '/workspace' || path == '/workspace/') return '';
  if (path.startsWith('/workspace/')) {
    path = path.substring('/workspace/'.length);
  } else if (path.startsWith('/')) {
    return null;
  }
  final parts =
      path.split('/').where((p) => p.isNotEmpty && p != '.').toList();
  if (parts.isEmpty || parts.contains('..')) return null;
  return parts.join('/');
}
