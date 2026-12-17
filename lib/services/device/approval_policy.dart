import 'dart:io';

import '../../models/device_protocol.dart';
import '../../state/device_control_controller.dart';

const Duration kDefaultApprovalTimeout = Duration(seconds: 120);

/// Case-insensitive regexes matching dangerous shell patterns that always
/// require explicit user confirmation in [ApprovalMode.confirmRisky].
final List<RegExp> kDangerousShellPatterns = <RegExp>[
  RegExp(r'\bsudo\b', caseSensitive: false),
  RegExp(r'(?:^|[\s;&|])su\s+', caseSensitive: false),
  RegExp(r'\bdoas\b', caseSensitive: false),
  RegExp(
    r'\brm\s+(?:-[a-z]*r[a-z]*f|-[a-z]*f[a-z]*r|-[a-z]*r[a-z]*\s+-[a-z]*f|-[a-z]*f[a-z]*\s+-[a-z]*r|--recursive\s+--force|--force\s+--recursive)\b',
    caseSensitive: false,
  ),
  RegExp(r'\bmkfs(?:\.[a-z0-9_+-]+)?\b', caseSensitive: false),
  RegExp(r'\bdd\b[^|;&\n]*\bif=', caseSensitive: false),
  RegExp(r'\bshutdown\b', caseSensitive: false),
  RegExp(r'\breboot\b', caseSensitive: false),
  RegExp(r':\s*\(\s*\)\s*\{', caseSensitive: false),
  RegExp(
    r'\|\s*(?:/[^\s|;&]+/)?(?:sh|bash|zsh|dash|ksh)\b',
    caseSensitive: false,
  ),
  RegExp(r'\bcurl\b[^|;\n]*\|', caseSensitive: false),
  RegExp(r'\bwget\b[^|;\n]*\|', caseSensitive: false),
  RegExp(
    r'\bchmod\s+(?:-[a-z]*R[a-z]*\s+777|777\s+-[a-z]*R[a-z]*)\b',
    caseSensitive: false,
  ),
  RegExp(r'\bchown\s+-[a-z]*R\b', caseSensitive: false),
  RegExp(r'>\s*/dev/sd[a-z0-9]*', caseSensitive: false),
  RegExp(r'\bRemove-Item\b[^\n;&|]*-Recurse\b', caseSensitive: false),
  RegExp(r'\bFormat-Volume\b', caseSensitive: false),
  RegExp(r'\breg\s+delete\b', caseSensitive: false),
  RegExp(r'\bdel\s+/s\b', caseSensitive: false),
  RegExp(r'\brd\s+/s\b', caseSensitive: false),
  RegExp(r'\bdiskpart\b', caseSensitive: false),
  RegExp(r'\bbcdedit\b', caseSensitive: false),
];

/// Canonicalises filesystem paths (resolving `..` and symlinks even for
/// not-yet-created descendants) and checks directory containment.
abstract final class PathScope {
  static String canonicalizePath(
    String rawPath, {
    String? baseDirectory,
    bool? isWindowsOverride,
  }) {
    final isWin = isWindowsOverride ?? Platform.isWindows;
    final sep = isWin ? r'\' : '/';
    var path = rawPath.trim();
    if (path.isEmpty) {
      path = baseDirectory ?? Directory.current.path;
    }

    if (!_isAbsolute(path, isWin)) {
      final base = (baseDirectory != null && baseDirectory.isNotEmpty)
          ? baseDirectory
          : Directory.current.path;
      path = base.endsWith('/') || base.endsWith(r'\')
          ? '$base$path'
          : '$base$sep$path';
    }

    return _canonicalizeAbsolute(path, isWin, depth: 0);
  }

  static bool isWithinDirectory(
    String candidatePath,
    String? rootDirectory, {
    String? baseDirectory,
    bool? isWindowsOverride,
  }) {
    if (rootDirectory == null || rootDirectory.trim().isEmpty) return false;
    final isWin = isWindowsOverride ?? Platform.isWindows;
    final sep = isWin ? r'\' : '/';

    final canonRoot = canonicalizePath(
      rootDirectory,
      isWindowsOverride: isWin,
    );
    final canonCandidate = canonicalizePath(
      candidatePath,
      baseDirectory: baseDirectory ?? canonRoot,
      isWindowsOverride: isWin,
    );

    final a = isWin ? canonCandidate.toLowerCase() : canonCandidate;
    final b = isWin ? canonRoot.toLowerCase() : canonRoot;
    if (a == b) return true;
    final prefix = b.endsWith(sep) ? b : '$b$sep';
    return a.startsWith(prefix);
  }

  static bool _isAbsolute(String path, bool isWin) {
    if (!isWin) return path.startsWith('/');
    if (path.startsWith(r'\\') || path.startsWith('//')) return true;
    return RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path);
  }

  static String _canonicalizeAbsolute(
    String absPath,
    bool isWin, {
    required int depth,
  }) {
    final parsed = _splitRoot(absPath, isWin);
    var root = parsed.root;
    final resolved = <String>[];
    final sep = isWin ? r'\' : '/';

    for (final seg in parsed.segments) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (resolved.isNotEmpty) {
          resolved.removeLast();
        }
        continue;
      }

      resolved.add(seg);
      final candidate = _joinRoot(root, resolved, sep);
      if (depth < 16) {
        final linkOrTarget = _resolveExistingOrLink(candidate, isWin, depth);
        if (linkOrTarget != null) {
          final reparsed = _splitRoot(linkOrTarget, isWin);
          root = reparsed.root;
          resolved
            ..clear()
            ..addAll(reparsed.segments);
        }
      }
    }

    return _joinRoot(root, resolved, sep);
  }

  static String? _resolveExistingOrLink(
    String candidate,
    bool isWin,
    int depth,
  ) {
    try {
      final type = FileSystemEntity.typeSync(candidate, followLinks: false);
      if (type == FileSystemEntityType.notFound) return null;
      if (type == FileSystemEntityType.link) {
        try {
          return File(candidate).resolveSymbolicLinksSync();
        } catch (_) {
          final rawTarget = Link(candidate).targetSync();
          final parent = File(candidate).parent.path;
          final nextAbs = _isAbsolute(rawTarget, isWin)
              ? rawTarget
              : (parent.endsWith('/') || parent.endsWith(r'\')
                  ? '$parent$rawTarget'
                  : '$parent${isWin ? r'\' : '/'}$rawTarget');
          return _canonicalizeAbsolute(nextAbs, isWin, depth: depth + 1);
        }
      }
      return File(candidate).resolveSymbolicLinksSync();
    } catch (_) {
      return null;
    }
  }

  static ({String root, List<String> segments}) _splitRoot(
    String absPath,
    bool isWin,
  ) {
    if (!isWin) {
      final parts = absPath.split('/').where((s) => s.isNotEmpty).toList();
      return (root: '/', segments: parts);
    }

    final normalized = absPath.replaceAll('/', r'\');
    if (normalized.startsWith(r'\\')) {
      final rest = normalized.substring(2).split(r'\').where((s) => s.isNotEmpty).toList();
      if (rest.length >= 2) {
        final root = '\\\\${rest[0]}\\${rest[1]}\\';
        return (root: root, segments: rest.sublist(2));
      }
      return (root: r'\\', segments: rest);
    }

    final driveMatch = RegExp(r'^([a-zA-Z]:)\\?(.*)$').firstMatch(normalized);
    if (driveMatch != null) {
      final drive = '${driveMatch.group(1)!.toUpperCase()}\\';
      final tail = driveMatch.group(2) ?? '';
      final parts = tail.split(r'\').where((s) => s.isNotEmpty).toList();
      return (root: drive, segments: parts);
    }

    final parts = normalized.split(r'\').where((s) => s.isNotEmpty).toList();
    return (root: r'\', segments: parts);
  }

  static String _joinRoot(String root, List<String> segments, String sep) {
    if (segments.isEmpty) return root;
    final prefix = root.endsWith(sep) ? root : '$root$sep';
    return '$prefix${segments.join(sep)}';
  }
}

enum PolicyOutcomeKind { allow, needsApproval, deny }

class PolicyDecision {
  const PolicyDecision._({
    required this.kind,
    this.errorCode,
    this.reason,
    this.firstCommandToken,
  });

  const PolicyDecision.allow({String? firstCommandToken})
      : this._(
          kind: PolicyOutcomeKind.allow,
          firstCommandToken: firstCommandToken,
        );

  const PolicyDecision.needsApproval(
    String reason, {
    String? firstCommandToken,
  }) : this._(
          kind: PolicyOutcomeKind.needsApproval,
          reason: reason,
          firstCommandToken: firstCommandToken,
        );

  const PolicyDecision.deny(DeviceErrorCode code, String reason)
      : this._(
          kind: PolicyOutcomeKind.deny,
          errorCode: code,
          reason: reason,
        );

  final PolicyOutcomeKind kind;
  final DeviceErrorCode? errorCode;
  final String? reason;
  final String? firstCommandToken;
}

class _SessionGrantKey {
  const _SessionGrantKey(this.tool, this.firstToken);

  final String tool;
  final String? firstToken;

  @override
  bool operator ==(Object other) =>
      other is _SessionGrantKey &&
      other.tool == tool &&
      other.firstToken == firstToken;

  @override
  int get hashCode => Object.hash(tool, firstToken);
}

class ApprovalPolicy {
  final Map<String, Set<_SessionGrantKey>> _sessionGrantsByConv = {};

  void grantForConversation(
    String conversationId,
    String tool,
    String? firstCommandToken,
  ) {
    final key = _SessionGrantKey(
      tool,
      firstCommandToken != null && firstCommandToken.isNotEmpty
          ? firstCommandToken
          : null,
    );
    _sessionGrantsByConv
        .putIfAbsent(conversationId, () => <_SessionGrantKey>{})
        .add(key);
  }

  bool hasSessionGrant(
    String conversationId,
    String tool,
    String? firstCommandToken,
  ) {
    final grants = _sessionGrantsByConv[conversationId];
    if (grants == null || grants.isEmpty) return false;
    final token = (firstCommandToken != null && firstCommandToken.isNotEmpty)
        ? firstCommandToken
        : null;
    if (grants.contains(_SessionGrantKey(tool, token))) return true;
    return grants.contains(_SessionGrantKey(tool, null));
  }

  void clearConversationGrants(String conversationId) {
    _sessionGrantsByConv.remove(conversationId);
  }

  void clearAllGrants() {
    _sessionGrantsByConv.clear();
  }

  static bool containsDangerousPattern(String command) {
    for (final pattern in kDangerousShellPatterns) {
      if (pattern.hasMatch(command)) return true;
    }
    return false;
  }

  /// Extracts the first executable token of the command, ignoring leading
  /// whitespace and simple `KEY=VAL` environment prefixes.
  static String? extractFirstCommandToken(String command) {
    final tokens = extractAllCommandTokens(command);
    return tokens.isEmpty ? null : tokens.first;
  }

  /// Extracts the first command token of every chained/piped segment in a
  /// shell command while respecting single/double quotes and backslash escapes.
  static List<String> extractAllCommandTokens(String command) {
    final segments = _splitUnquotedSegments(command);
    final result = <String>[];
    for (final seg in segments) {
      final tok = _firstWordSkippingEnv(seg);
      if (tok != null && tok.isNotEmpty) {
        result.add(tok);
      }
    }
    return result;
  }

  /// Returns true if the command contains unquoted command substitution
  /// (`$(...)` or backticks) or process substitution (`<(...)` / `>(...)`).
  static bool hasCommandSubstitution(String command) {
    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    for (var i = 0; i < command.length; i++) {
      final ch = command[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == r'\' && !inSingle) {
        escaped = true;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        continue;
      }
      if (!inSingle) {
        if (ch == '`') return true;
        if (ch == r'$' && i + 1 < command.length && command[i + 1] == '(') {
          return true;
        }
        if (!inDouble &&
            (ch == '<' || ch == '>') &&
            i + 1 < command.length &&
            command[i + 1] == '(') {
          return true;
        }
      }
    }
    return false;
  }

  PolicyDecision evaluate(
    DeviceToolCall call,
    DeviceControlSettings settings, {
    String? effectiveWorkingDirectory,
  }) {
    final descriptor = kDeviceToolCatalogue[call.tool];
    if (descriptor == null) {
      return PolicyDecision.deny(
        DeviceErrorCode.notSupported,
        'Unknown device tool: ${call.tool}',
      );
    }

    if (!settings.enabled) {
      return const PolicyDecision.deny(
        DeviceErrorCode.capabilityDisabled,
        'Remote device control is disabled on this device.',
      );
    }

    if (settings.capabilityEnabled[descriptor.capability] != true) {
      return PolicyDecision.deny(
        DeviceErrorCode.capabilityDisabled,
        'Capability "${descriptor.capability.wire}" is disabled.',
      );
    }

    final command = call.tool == 'shell_exec'
        ? (call.args['command']?.toString() ?? '')
        : '';
    final firstToken =
        call.tool == 'shell_exec' ? extractFirstCommandToken(command) : null;

    switch (settings.approvalMode) {
      case ApprovalMode.fullTrust:
        return PolicyDecision.allow(firstCommandToken: firstToken);

      case ApprovalMode.approveAll:
        if (call.tool == 'device_info') {
          return const PolicyDecision.allow();
        }
        if (call.tool == 'shell_exec') {
          if (containsDangerousPattern(command)) {
            return PolicyDecision.needsApproval(
              'Command matches a dangerous pattern.',
              firstCommandToken: firstToken,
            );
          }
          final hasSub = hasCommandSubstitution(command);
          final tokens = extractAllCommandTokens(command);
          final allGranted = !hasSub &&
              tokens.isNotEmpty &&
              tokens.every(
                (tok) => hasSessionGrant(call.conversationId, 'shell_exec', tok),
              );
          if (allGranted) {
            return PolicyDecision.allow(firstCommandToken: firstToken);
          }
          return PolicyDecision.needsApproval(
            'Approve all mode requires confirmation for ${call.tool}.',
            firstCommandToken: firstToken,
          );
        }
        if (hasSessionGrant(call.conversationId, call.tool, firstToken)) {
          return PolicyDecision.allow(firstCommandToken: firstToken);
        }
        return PolicyDecision.needsApproval(
          'Approve all mode requires confirmation for ${call.tool}.',
          firstCommandToken: firstToken,
        );

      case ApprovalMode.confirmRisky:
        return _evaluateConfirmRisky(
          call,
          descriptor,
          settings,
          command: command,
          firstToken: firstToken,
          effectiveWorkingDirectory: effectiveWorkingDirectory,
        );
    }
  }

  PolicyDecision _evaluateConfirmRisky(
    DeviceToolCall call,
    DeviceToolDescriptor descriptor,
    DeviceControlSettings settings, {
    required String command,
    required String? firstToken,
    required String? effectiveWorkingDirectory,
  }) {
    if (descriptor.risk == DeviceToolRisk.read) {
      return const PolicyDecision.allow();
    }

    switch (call.tool) {
      case 'fs_delete':
        if (hasSessionGrant(call.conversationId, call.tool, null)) {
          return const PolicyDecision.allow();
        }
        return const PolicyDecision.needsApproval(
          'Deleting files always requires confirmation.',
        );

      case 'app_install':
        if (hasSessionGrant(call.conversationId, call.tool, null)) {
          return const PolicyDecision.allow();
        }
        return const PolicyDecision.needsApproval(
          'Installing applications always requires confirmation.',
        );

      case 'fs_write':
      case 'fs_download':
        final rawPath = call.args['path']?.toString() ?? '';
        final inside = rawPath.isNotEmpty &&
            effectiveWorkingDirectory != null &&
            PathScope.isWithinDirectory(
              rawPath,
              effectiveWorkingDirectory,
              baseDirectory: effectiveWorkingDirectory,
            );
        if (inside) {
          return const PolicyDecision.allow();
        }
        if (hasSessionGrant(call.conversationId, call.tool, null)) {
          return const PolicyDecision.allow();
        }
        return PolicyDecision.needsApproval(
          '${call.tool} target is outside the configured working directory.',
        );

      case 'shell_exec':
        if (containsDangerousPattern(command)) {
          return PolicyDecision.needsApproval(
            'Command matches a dangerous shell pattern.',
            firstCommandToken: firstToken,
          );
        }

        final rawCwd = call.args['cwd']?.toString();
        final targetCwd = (rawCwd == null || rawCwd.trim().isEmpty)
            ? effectiveWorkingDirectory
            : rawCwd;
        final cwdInside = targetCwd != null &&
            effectiveWorkingDirectory != null &&
            PathScope.isWithinDirectory(
              targetCwd,
              effectiveWorkingDirectory,
              baseDirectory: effectiveWorkingDirectory,
            );

        final hasSub = hasCommandSubstitution(command);
        final tokens = extractAllCommandTokens(command);
        final allowlisted = !hasSub &&
            tokens.isNotEmpty &&
            tokens.every(
              (tok) =>
                  settings.commandAllowlist.contains(tok) ||
                  hasSessionGrant(call.conversationId, 'shell_exec', tok),
            );

        if (allowlisted && cwdInside) {
          return PolicyDecision.allow(firstCommandToken: firstToken);
        }

        if (!hasSub &&
            firstToken != null &&
            hasSessionGrant(call.conversationId, 'shell_exec', firstToken) &&
            tokens.length <= 1) {
          return PolicyDecision.allow(firstCommandToken: firstToken);
        }

        if (!cwdInside) {
          return PolicyDecision.needsApproval(
            'Command working directory is outside the configured working directory.',
            firstCommandToken: firstToken,
          );
        }
        return PolicyDecision.needsApproval(
          'Command "${firstToken ?? command}" is not in the allowlist.',
          firstCommandToken: firstToken,
        );

      default:
        // Input tools, ui_action, and app_launch run freely in confirm_risky.
        return const PolicyDecision.allow();
    }
  }

  static List<String> _splitUnquotedSegments(String command) {
    final segments = <String>[];
    final current = StringBuffer();
    var inSingle = false;
    var inDouble = false;
    var escaped = false;

    for (var i = 0; i < command.length; i++) {
      final ch = command[i];
      if (escaped) {
        current.write(ch);
        escaped = false;
        continue;
      }
      if (ch == r'\' && !inSingle) {
        current.write(ch);
        escaped = true;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        current.write(ch);
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        current.write(ch);
        continue;
      }
      if (!inSingle && !inDouble) {
        if (ch == ';' || ch == '\n' || ch == '\r') {
          segments.add(current.toString());
          current.clear();
          continue;
        }
        if (ch == '|' || ch == '&') {
          if (i + 1 < command.length && command[i + 1] == ch) {
            i++;
          }
          segments.add(current.toString());
          current.clear();
          continue;
        }
      }
      current.write(ch);
    }

    if (current.isNotEmpty) {
      segments.add(current.toString());
    }
    return segments;
  }

  static String? _firstWordSkippingEnv(String segment) {
    final words = _splitWords(segment);
    for (final w in words) {
      if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*=.*$').hasMatch(w)) {
        continue;
      }
      return w;
    }
    return null;
  }

  static List<String> _splitWords(String segment) {
    final words = <String>[];
    final buf = StringBuffer();
    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    var hasToken = false;

    for (var i = 0; i < segment.length; i++) {
      final ch = segment[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        hasToken = true;
        continue;
      }
      if (ch == r'\' && !inSingle) {
        escaped = true;
        hasToken = true;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        hasToken = true;
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        hasToken = true;
        continue;
      }
      if (!inSingle && !inDouble && (ch == ' ' || ch == '\t')) {
        if (hasToken) {
          words.add(buf.toString());
          buf.clear();
          hasToken = false;
        }
        continue;
      }
      buf.write(ch);
      hasToken = true;
    }

    if (hasToken) {
      words.add(buf.toString());
    }
    return words;
  }
}
