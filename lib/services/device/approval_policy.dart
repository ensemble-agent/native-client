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

    if (!isAbsolutePath(path, isWindowsOverride: isWin)) {
      final base = (baseDirectory != null && baseDirectory.isNotEmpty)
          ? baseDirectory
          : Directory.current.path;
      path = base.endsWith('/') || base.endsWith(r'\')
          ? '$base$path'
          : '$base$sep$path';
    }

    return _canonicalizeAbsolute(path, isWin, depth: 0);
  }

  static bool isAbsolutePath(String path, {bool? isWindowsOverride}) {
    final isWin = isWindowsOverride ?? Platform.isWindows;
    return _isAbsolute(path, isWin);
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

class _ShellToken {
  const _ShellToken({
    required this.value,
    required this.isPureUnquoted,
    required this.hadUnquotedRedirection,
    required this.hadBackslashEscape,
  });

  final String value;
  final bool isPureUnquoted;
  final bool hadUnquotedRedirection;
  final bool hadBackslashEscape;
}

class _ShellSegment {
  const _ShellSegment({
    required this.tokens,
    this.separatorBefore,
    this.separatorAfter,
  });

  final List<_ShellToken> tokens;
  final String? separatorBefore;
  final String? separatorAfter;
}

class _TokenizeResult {
  const _TokenizeResult({
    required this.segments,
    required this.hasSubstitution,
    required this.hasSubshellOrBraces,
    required this.hasBackgroundAmpersand,
    required this.hasDisallowedRedirection,
    required this.hasDisallowedSyntax,
    required this.hasEmptySegment,
    required this.hasUnclosedQuote,
  });

  final List<_ShellSegment> segments;
  final bool hasSubstitution;
  final bool hasSubshellOrBraces;
  final bool hasBackgroundAmpersand;
  final bool hasDisallowedRedirection;
  final bool hasDisallowedSyntax;
  final bool hasEmptySegment;
  final bool hasUnclosedQuote;
}

class ShellCommandAnalysis {
  const ShellCommandAnalysis({
    required this.isSimple,
    required this.hasInlineInterpreterCode,
    required this.segmentFirstTokens,
    this.nonSimpleReason,
  });

  final bool isSimple;
  final bool hasInlineInterpreterCode;
  final List<String> segmentFirstTokens;
  final String? nonSimpleReason;
}

class ApprovalPolicy {
  static final RegExp _envAssignmentPattern =
      RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)=.*$');
  static final RegExp _shortFlagsClusterPattern = RegExp(r'^-[A-Za-z]{2,}$');
  static final RegExp _pythonExecutablePattern =
      RegExp(r'^python(?:\d+(?:\.\d+)*)?$');
  static final RegExp _luaExecutablePattern =
      RegExp(r'^lua(?:jit|\d+(?:\.\d+)*)?$');

  static const Set<String> _dangerousEnvVars = <String>{
    'PATH',
    'IFS',
    'ENV',
    'BASH_ENV',
    'CDPATH',
    'GLOBIGNORE',
    'NODE_OPTIONS',
    'NODE_PATH',
    'PERL5OPT',
    'RUBYOPT',
  };

  static const Set<String> _shellExecutables = <String>{
    'sh',
    'bash',
    'zsh',
    'dash',
    'ksh',
    'fish',
    'ash',
    'csh',
    'tcsh',
  };

  static const Set<String> _otherInterpreters = <String>{
    'node',
    'nodejs',
    'deno',
    'bun',
    'ruby',
    'perl',
    'php',
    'rscript',
    'osascript',
  };

  static const Set<String> _wrapperOrLauncherExecutables = <String>{
    'env',
    'command',
    'builtin',
    'exec',
    'nice',
    'nohup',
    'timeout',
    'time',
    'xargs',
    'find',
    'sudo',
    'doas',
    'su',
    'stdbuf',
    'setsid',
    'chroot',
    'watch',
    'parallel',
    'script',
    'busybox',
    'cmd',
    'start',
    'powershell',
    'pwsh',
    'start-process',
    'iex',
    'icm',
    'saps',
    'eval',
    'source',
    '.',
  };

  static const Set<String> _unwrapExecutables = <String>{
    'env',
    'command',
    'builtin',
    'exec',
    'nice',
    'nohup',
    'timeout',
    'time',
    'stdbuf',
    'setsid',
    'xargs',
  };

  static const Set<String> _alwaysDangerousExecutables = <String>{
    'sudo',
    'doas',
    'su',
    'shutdown',
    'reboot',
    'diskpart',
    'bcdedit',
    'format-volume',
    'mkfs',
  };

  static const Set<String> _dangerousOptionCommands = <String>{
    'rm',
    'rmdir',
    'chmod',
    'chown',
    'chgrp',
    'dd',
    'shred',
    'truncate',
    'mv',
    'kill',
    'pkill',
    'killall',
    'shutdown',
    'reboot',
    'mkfs',
  };

  static const Set<String> _powershellCommands = <String>{
    'remove-item',
    'format-volume',
    'powershell',
    'pwsh',
  };

  final Map<String, Set<_SessionGrantKey>> _sessionGrantsByConv = {};

  void grantForConversation(
    String conversationId,
    String tool,
    String? firstCommandToken,
  ) {
    final trimmed = firstCommandToken?.trim();
    if (tool == 'shell_exec') {
      // Missing/empty tokens, wrappers, interpreters, and always-dangerous
      // commands can never receive a chat grant.
      if (trimmed == null || trimmed.isEmpty) return;
      if (_isWrapperOrLauncher(trimmed) ||
          _isInterpreter(trimmed) ||
          _isAlwaysDangerousExecutable(trimmed)) {
        return;
      }
      _sessionGrantsByConv
          .putIfAbsent(conversationId, () => <_SessionGrantKey>{})
          .add(_SessionGrantKey(tool, trimmed));
      return;
    }

    final key = _SessionGrantKey(
      tool,
      trimmed != null && trimmed.isNotEmpty ? trimmed : null,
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
    final trimmed = firstCommandToken?.trim();
    if (tool == 'shell_exec') {
      if (trimmed == null || trimmed.isEmpty) return false;
      if (_isWrapperOrLauncher(trimmed) ||
          _isInterpreter(trimmed) ||
          _isAlwaysDangerousExecutable(trimmed)) {
        return false;
      }
      return grants.contains(_SessionGrantKey(tool, trimmed));
    }
    final token = trimmed != null && trimmed.isNotEmpty ? trimmed : null;
    return grants.contains(_SessionGrantKey(tool, token));
  }

  void clearConversationGrants(String conversationId) {
    _sessionGrantsByConv.remove(conversationId);
  }

  void clearAllGrants() {
    _sessionGrantsByConv.clear();
  }

  static bool _isWrapperOrLauncher(String executable) {
    final baseLower = _stripExeSuffix(_executableBasename(executable).toLowerCase());
    return executable == '.' ||
        _wrapperOrLauncherExecutables.contains(baseLower) ||
        baseLower.startsWith('invoke-');
  }

  static bool _isInterpreter(String executable) {
    final baseLower = _stripExeSuffix(_executableBasename(executable).toLowerCase());
    return _shellExecutables.contains(baseLower) ||
        _otherInterpreters.contains(baseLower) ||
        _pythonExecutablePattern.hasMatch(baseLower) ||
        _luaExecutablePattern.hasMatch(baseLower);
  }

  static bool _isAlwaysDangerousExecutable(String executable) {
    final baseLower = _stripExeSuffix(_executableBasename(executable).toLowerCase());
    return _alwaysDangerousExecutables.contains(baseLower) ||
        baseLower.startsWith('mkfs.');
  }

  /// Normalises a shell command for dangerous-pattern inspection:
  /// collapses line continuations, strips quotes/escapes, reduces segment
  /// executables to their basename, and expands combined POSIX short flags.
  static String normalizeShellCommand(String command) {
    final collapsed = command.replaceAll(RegExp(r'\\\r?\n'), '');
    final parsed = _tokenizeSegments(collapsed, splitNewlines: true);
    final parts = <String>[];

    for (var i = 0; i < parsed.segments.length; i++) {
      final seg = parsed.segments[i];
      if (i > 0 && seg.separatorBefore != null) {
        parts.add(seg.separatorBefore == '\n' ? ';' : seg.separatorBefore!);
      }
      final normWords = _normalizeSegmentWords(seg.tokens);
      if (normWords.isNotEmpty) {
        parts.add(normWords.join(' '));
      }
    }

    return parts.join(' ');
  }

  static bool containsDangerousPattern(String command) {
    final collapsed = command.replaceAll(RegExp(r'\\\r?\n'), '');
    for (final pattern in kDangerousShellPatterns) {
      if (pattern.hasMatch(collapsed)) return true;
    }

    final parsed = _tokenizeSegments(collapsed, splitNewlines: true);
    final normalizedParts = <String>[];

    for (var i = 0; i < parsed.segments.length; i++) {
      final seg = parsed.segments[i];
      if (i > 0 && seg.separatorBefore != null) {
        normalizedParts.add(
          seg.separatorBefore == '\n' ? ';' : seg.separatorBefore!,
        );
      }
      final normWords = _normalizeSegmentWords(seg.tokens);
      if (normWords.isNotEmpty) {
        normalizedParts.add(normWords.join(' '));
      }
      if (_isSegmentDangerous(normWords, seg.separatorBefore, seg.separatorAfter)) {
        return true;
      }
    }

    final normalized = normalizedParts.join(' ');
    for (final pattern in kDangerousShellPatterns) {
      if (pattern.hasMatch(normalized)) return true;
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
    final parsed = _tokenizeSegments(command, splitNewlines: true);
    final result = <String>[];
    for (final seg in parsed.segments) {
      final idx = _firstCommandWordIndex(seg.tokens);
      if (idx != null) {
        result.add(seg.tokens[idx].value);
      }
    }
    return result;
  }

  /// Returns true if the command contains unquoted command substitution
  /// (`$(...)` or backticks) or process substitution (`<(...)` / `>(...)`).
  static bool hasCommandSubstitution(String command) {
    return _tokenizeSegments(command, splitNewlines: false).hasSubstitution;
  }

  /// Analyses a shell command using the strict allowlist-shape rules for
  /// `confirm_risky`.
  static ShellCommandAnalysis analyzeShellCommand(
    String command, {
    String? effectiveCwd,
    String? workingDirectory,
  }) {
    if (command.contains('\n') || command.contains('\r')) {
      return ShellCommandAnalysis(
        isSimple: false,
        hasInlineInterpreterCode: false,
        segmentFirstTokens: extractAllCommandTokens(command),
        nonSimpleReason: 'Multiline shell commands require confirmation.',
      );
    }

    final parsed = _tokenizeSegments(command, splitNewlines: false);
    final firstTokens = <String>[];
    var hasDisallowedTokenChars = false;
    var hasWrapperOrLauncher = false;
    var hasDangerousEnv = false;
    var hasInvalidInterpreterUsage = false;
    var hasMissingSegmentCommand = false;

    for (final seg in parsed.segments) {
      if (seg.tokens.isEmpty) {
        if (parsed.segments.length > 1) {
          hasMissingSegmentCommand = true;
        }
        continue;
      }

      for (final tok in seg.tokens) {
        if (_hasDisallowedTokenChars(tok)) {
          hasDisallowedTokenChars = true;
        }
      }

      var cmdIdx = 0;
      while (cmdIdx < seg.tokens.length) {
        final tok = seg.tokens[cmdIdx];
        if (_isAllowedRedirectionToken(tok)) {
          cmdIdx++;
          continue;
        }
        final match = _envAssignmentPattern.firstMatch(tok.value);
        if (match == null) break;
        final varName = match.group(1)!.toUpperCase();
        if (_isDangerousEnvVar(varName)) {
          hasDangerousEnv = true;
        }
        cmdIdx++;
      }

      if (cmdIdx >= seg.tokens.length) {
        hasMissingSegmentCommand = true;
        continue;
      }

      final firstWord = seg.tokens[cmdIdx].value;
      firstTokens.add(firstWord);

      if (_isWrapperOrLauncher(firstWord)) {
        hasWrapperOrLauncher = true;
      }

      final rawArgs = <String>[
        for (var i = cmdIdx + 1; i < seg.tokens.length; i++)
          if (!_isAllowedRedirectionToken(seg.tokens[i])) seg.tokens[i].value,
      ];

      if (_isInterpreter(firstWord)) {
        if (!_isAllowedInterpreterInvocation(
          firstWord,
          rawArgs,
          effectiveCwd: effectiveCwd,
          workingDirectory: workingDirectory,
        )) {
          hasInvalidInterpreterUsage = true;
        }
      }
    }

    String? reason;
    if (parsed.hasUnclosedQuote) {
      reason = 'Unclosed quote or trailing escape requires confirmation.';
    } else if (parsed.hasSubstitution) {
      reason = 'Command or process substitution requires confirmation.';
    } else if (parsed.hasDisallowedRedirection) {
      reason = 'Shell input/output redirection requires confirmation.';
    } else if (parsed.hasBackgroundAmpersand) {
      reason = 'Background shell execution (&) requires confirmation.';
    } else if (parsed.hasSubshellOrBraces) {
      reason = 'Subshell parentheses or braces require confirmation.';
    } else if (parsed.hasDisallowedSyntax ||
        parsed.hasEmptySegment ||
        hasMissingSegmentCommand) {
      reason = 'Unsupported shell syntax requires confirmation.';
    } else if (hasDisallowedTokenChars) {
      reason = 'Shell expansions, globs, or escapes require confirmation.';
    } else if (hasDangerousEnv) {
      reason = 'Environment variable override requires confirmation.';
    } else if (hasWrapperOrLauncher) {
      reason = 'Wrapper and launcher commands require confirmation.';
    } else if (hasInvalidInterpreterUsage) {
      reason =
          'Interpreters require a relative script inside cwd without leading options.';
    } else if (firstTokens.isEmpty) {
      reason = 'Empty shell command requires confirmation.';
    }

    return ShellCommandAnalysis(
      isSimple: reason == null,
      hasInlineInterpreterCode: hasInvalidInterpreterUsage,
      segmentFirstTokens: firstTokens,
      nonSimpleReason: reason,
    );
  }

  static bool isSimpleShellCommand(
    String command, {
    String? effectiveCwd,
    String? workingDirectory,
  }) =>
      analyzeShellCommand(
        command,
        effectiveCwd: effectiveCwd,
        workingDirectory: workingDirectory,
      ).isSimple;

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

    final rawCommand = call.args['command'];
    final command =
        (call.tool == 'shell_exec' && rawCommand is String) ? rawCommand : '';
    final firstToken =
        call.tool == 'shell_exec' ? extractFirstCommandToken(command) : null;
    final workDir = _resolveEffectiveWorkDir(
      effectiveWorkingDirectory,
      settings.workingDirectory,
    );

    switch (settings.approvalMode) {
      case ApprovalMode.fullTrust:
        return PolicyDecision.allow(firstCommandToken: firstToken);

      case ApprovalMode.approveAll:
        if (call.tool == 'device_info') {
          return const PolicyDecision.allow();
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
          effectiveWorkingDirectory: workDir,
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
        final rawPathArg = call.args['path'];
        final rawPath = rawPathArg is String ? rawPathArg : '';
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

        final resolvedCwd = _resolveContainedCwd(call, effectiveWorkingDirectory);
        if (resolvedCwd == null) {
          return PolicyDecision.needsApproval(
            effectiveWorkingDirectory == null
                ? 'No working directory configured for shell_exec.'
                : 'Command working directory is outside the configured working directory.',
            firstCommandToken: firstToken,
          );
        }

        final analysis = analyzeShellCommand(
          command,
          effectiveCwd: resolvedCwd,
          workingDirectory: effectiveWorkingDirectory,
        );
        if (!analysis.isSimple || analysis.hasInlineInterpreterCode) {
          return PolicyDecision.needsApproval(
            analysis.nonSimpleReason ?? 'Command requires confirmation.',
            firstCommandToken: firstToken,
          );
        }

        final tokens = analysis.segmentFirstTokens;
        final allowlisted = tokens.isNotEmpty &&
            tokens.every((tok) {
              if (_isWrapperOrLauncher(tok) ||
                  _isAlwaysDangerousExecutable(tok)) {
                return false;
              }
              final base = _executableBasename(tok);
              final inAllowlist = settings.commandAllowlist.contains(tok) ||
                  settings.commandAllowlist.contains(base);
              if (_isInterpreter(tok)) {
                return inAllowlist;
              }
              return inAllowlist ||
                  hasSessionGrant(call.conversationId, 'shell_exec', tok);
            });

        if (allowlisted) {
          return PolicyDecision.allow(firstCommandToken: firstToken);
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

  static String? _resolveEffectiveWorkDir(
    String? effectiveWorkingDirectory,
    String? settingsWorkingDirectory,
  ) {
    final eff = effectiveWorkingDirectory?.trim();
    if (eff != null && eff.isNotEmpty) return eff;
    final fromSettings = settingsWorkingDirectory?.trim();
    if (fromSettings != null && fromSettings.isNotEmpty) return fromSettings;
    return null;
  }

  static String? _resolveContainedCwd(
    DeviceToolCall call,
    String? effectiveWorkingDirectory,
  ) {
    if (effectiveWorkingDirectory == null || effectiveWorkingDirectory.isEmpty) {
      return null;
    }
    final rawCwdArg = call.args['cwd'];
    if (rawCwdArg != null && rawCwdArg is! String) {
      return null;
    }
    final rawCwd = rawCwdArg is String ? rawCwdArg.trim() : '';
    final targetCwd = rawCwd.isEmpty ? effectiveWorkingDirectory : rawCwd;
    if (!PathScope.isWithinDirectory(
      targetCwd,
      effectiveWorkingDirectory,
      baseDirectory: effectiveWorkingDirectory,
    )) {
      return null;
    }
    return PathScope.canonicalizePath(
      targetCwd,
      baseDirectory: effectiveWorkingDirectory,
    );
  }

  static _TokenizeResult _tokenizeSegments(
    String command, {
    required bool splitNewlines,
  }) {
    final segments = <_ShellSegment>[];
    final currentTokens = <_ShellToken>[];
    final buf = StringBuffer();

    var hasToken = false;
    var isPureUnquoted = true;
    var hadUnquotedRedirection = false;
    var hadBackslashEscape = false;
    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    var hasSubstitution = false;
    var hasSubshellOrBraces = false;
    var hasBackgroundAmpersand = false;
    var hasDisallowedRedirection = false;
    var hasDisallowedSyntax = false;
    var hasEmptySegment = false;
    String? pendingSepBefore;

    void flushToken() {
      if (!hasToken) return;
      final val = buf.toString();
      buf.clear();
      if (hadUnquotedRedirection && !(isPureUnquoted && val == '2>&1')) {
        hasDisallowedRedirection = true;
      }
      currentTokens.add(
        _ShellToken(
          value: val,
          isPureUnquoted: isPureUnquoted,
          hadUnquotedRedirection: hadUnquotedRedirection,
          hadBackslashEscape: hadBackslashEscape,
        ),
      );
      hasToken = false;
      isPureUnquoted = true;
      hadUnquotedRedirection = false;
      hadBackslashEscape = false;
    }

    void flushSegment(String? sep) {
      flushToken();
      if (currentTokens.isEmpty && (sep != null || pendingSepBefore != null)) {
        hasEmptySegment = true;
      }
      segments.add(
        _ShellSegment(
          tokens: List<_ShellToken>.unmodifiable(currentTokens),
          separatorBefore: pendingSepBefore,
          separatorAfter: sep,
        ),
      );
      currentTokens.clear();
      pendingSepBefore = sep;
    }

    for (var i = 0; i < command.length; i++) {
      final ch = command[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        hasToken = true;
        isPureUnquoted = false;
        continue;
      }
      if (ch == r'\' && !inSingle) {
        escaped = true;
        hadBackslashEscape = true;
        hasToken = true;
        isPureUnquoted = false;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        hasToken = true;
        isPureUnquoted = false;
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        hasToken = true;
        isPureUnquoted = false;
        continue;
      }

      if (!inSingle) {
        if (ch == '`') {
          hasSubstitution = true;
        } else if (ch == r'$' && i + 1 < command.length) {
          final next = command[i + 1];
          if (next == '(') {
            hasSubstitution = true;
          } else if (!inDouble && (next == "'" || next == '"')) {
            hasDisallowedSyntax = true;
          }
        }
      }

      if (!inSingle && !inDouble) {
        if (ch == '<' || ch == '>') {
          if (i + 1 < command.length && command[i + 1] == '(') {
            hasSubstitution = true;
          }
          hadUnquotedRedirection = true;
          buf.write(ch);
          hasToken = true;
          continue;
        }
        if (ch == '(' || ch == ')' || ch == '{' || ch == '}') {
          hasSubshellOrBraces = true;
          flushToken();
          continue;
        }
        if (ch == ';') {
          flushSegment(';');
          continue;
        }
        if (ch == '\n' || ch == '\r') {
          if (!splitNewlines) {
            hasDisallowedSyntax = true;
          }
          flushSegment('\n');
          continue;
        }
        if (ch == '|') {
          if (i + 1 < command.length && command[i + 1] == '|') {
            i++;
            flushSegment('||');
          } else {
            flushSegment('|');
          }
          continue;
        }
        if (ch == '&') {
          if (i + 1 < command.length && command[i + 1] == '&') {
            i++;
            flushSegment('&&');
            continue;
          }
          final nextIsGt = i + 1 < command.length && command[i + 1] == '>';
          final cur = buf.toString();
          final prevWasRedir = cur.endsWith('>') || cur.endsWith('<');
          if (nextIsGt || prevWasRedir) {
            hadUnquotedRedirection = true;
            buf.write(ch);
            hasToken = true;
            continue;
          }
          hasBackgroundAmpersand = true;
          flushSegment('&');
          continue;
        }
        if (ch == ' ' || ch == '\t') {
          flushToken();
          continue;
        }
      }

      buf.write(ch);
      hasToken = true;
    }

    flushSegment(null);

    return _TokenizeResult(
      segments: segments,
      hasSubstitution: hasSubstitution,
      hasSubshellOrBraces: hasSubshellOrBraces,
      hasBackgroundAmpersand: hasBackgroundAmpersand,
      hasDisallowedRedirection: hasDisallowedRedirection,
      hasDisallowedSyntax: hasDisallowedSyntax,
      hasEmptySegment: hasEmptySegment,
      hasUnclosedQuote: inSingle || inDouble || escaped,
    );
  }

  static bool _hasDisallowedTokenChars(_ShellToken token) {
    if (token.hadBackslashEscape) return true;
    final val = token.value;
    return val.contains(r'$') ||
        val.contains('*') ||
        val.contains('?') ||
        val.contains('[') ||
        val.contains('~') ||
        val.contains('`');
  }

  static bool _isAllowedRedirectionToken(_ShellToken token) =>
      token.isPureUnquoted && token.value == '2>&1';

  static bool _isDangerousEnvVar(String upperVarName) {
    return _dangerousEnvVars.contains(upperVarName) ||
        upperVarName.startsWith('LD_') ||
        upperVarName.startsWith('DYLD_') ||
        upperVarName.startsWith('PYTHON');
  }

  static bool _isAllowedInterpreterInvocation(
    String executable,
    List<String> args, {
    required String? effectiveCwd,
    required String? workingDirectory,
  }) {
    if (args.isEmpty) return false;
    final scriptArg = args.first;
    if (scriptArg.isEmpty || scriptArg.startsWith('-')) return false;
    final baseLower =
        _stripExeSuffix(_executableBasename(executable).toLowerCase());
    if (baseLower == 'deno' && scriptArg == 'eval') return false;
    if (scriptArg == '.' ||
        scriptArg == '..' ||
        scriptArg.endsWith('/') ||
        scriptArg.endsWith(r'\')) {
      return false;
    }
    if (PathScope.isAbsolutePath(scriptArg)) return false;
    if (effectiveCwd == null || effectiveCwd.isEmpty) return false;
    if (workingDirectory == null || workingDirectory.isEmpty) return false;

    return PathScope.isWithinDirectory(
          scriptArg,
          effectiveCwd,
          baseDirectory: effectiveCwd,
        ) &&
        PathScope.isWithinDirectory(
          scriptArg,
          workingDirectory,
          baseDirectory: effectiveCwd,
        );
  }

  static int? _firstCommandWordIndex(List<_ShellToken> tokens) {
    for (var i = 0; i < tokens.length; i++) {
      if (_isAllowedRedirectionToken(tokens[i]) ||
          _envAssignmentPattern.hasMatch(tokens[i].value)) {
        continue;
      }
      return i;
    }
    return null;
  }

  static ({
    String command,
    List<String> args,
  }) _unwrapCommand(String command, List<String> args) {
    var currentCmd = command;
    var currentArgs = args;

    while (true) {
      final baseLower =
          _stripExeSuffix(_executableBasename(currentCmd).toLowerCase());
      if (!_unwrapExecutables.contains(baseLower)) {
        break;
      }

      var idx = 0;
      var skipNext = false;
      var sawDuration = false;
      var foundNext = false;

      while (idx < currentArgs.length) {
        final arg = currentArgs[idx];
        if (skipNext) {
          skipNext = false;
          idx++;
          continue;
        }
        if (arg == '--') {
          idx++;
          if (idx < currentArgs.length) {
            currentCmd = currentArgs[idx];
            currentArgs = currentArgs.sublist(idx + 1);
            foundNext = true;
          }
          break;
        }
        if (baseLower == 'env') {
          if (arg == '-a' ||
              arg == '--argv0' ||
              arg == '-u' ||
              arg == '--unset' ||
              arg == '-C' ||
              arg == '--chdir' ||
              arg == '-S' ||
              arg == '--split-string') {
            skipNext = true;
            idx++;
            continue;
          }
          if (_envAssignmentPattern.hasMatch(arg)) {
            idx++;
            continue;
          }
        } else if (baseLower == 'timeout') {
          if (arg == '-k' ||
              arg == '-s' ||
              arg == '--kill-after' ||
              arg == '--signal') {
            skipNext = true;
            idx++;
            continue;
          }
          if (!arg.startsWith('-') &&
              !sawDuration &&
              RegExp(r'^\d+(?:\.\d+)?[smhd]?$').hasMatch(arg)) {
            sawDuration = true;
            idx++;
            continue;
          }
        } else if (baseLower == 'nice') {
          if (arg == '-n' || arg == '--adjustment') {
            skipNext = true;
            idx++;
            continue;
          }
        } else if (baseLower == 'stdbuf') {
          if (arg == '-i' || arg == '-o' || arg == '-e') {
            skipNext = true;
            idx++;
            continue;
          }
        } else if (baseLower == 'xargs') {
          if (arg == '-I' ||
              arg == '-L' ||
              arg == '-n' ||
              arg == '-P' ||
              arg == '-d' ||
              arg == '-E' ||
              arg == '-a' ||
              arg == '-s') {
            skipNext = true;
            idx++;
            continue;
          }
        }

        if (arg.startsWith('-') && arg != '-') {
          idx++;
          continue;
        }

        currentCmd = arg;
        currentArgs = currentArgs.sublist(idx + 1);
        foundNext = true;
        break;
      }

      if (!foundNext) {
        break;
      }
    }

    return (command: currentCmd, args: currentArgs);
  }

  static String _executableBasename(String token) {
    final normalized = token.replaceAll(r'\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  static String _stripExeSuffix(String lowerBase) {
    return lowerBase.endsWith('.exe')
        ? lowerBase.substring(0, lowerBase.length - 4)
        : lowerBase;
  }

  static List<String> _normalizeSegmentWords(List<_ShellToken> tokens) {
    if (tokens.isEmpty) return const [];
    final cmdIdx = _firstCommandWordIndex(tokens);
    final rawWords = tokens.map((t) => t.value).toList();
    if (cmdIdx == null) return rawWords;

    final exeBase = _executableBasename(rawWords[cmdIdx]);
    final exeBaseLower = _stripExeSuffix(exeBase.toLowerCase());
    final isPsCommand = _powershellCommands.contains(exeBaseLower);

    final out = <String>[];
    var wrappedBaseReduced = false;
    final isWrapper = _unwrapExecutables.contains(exeBaseLower);

    for (var i = 0; i < rawWords.length; i++) {
      var w = rawWords[i];
      if (i == cmdIdx) {
        w = exeBase;
        out.add(w);
        continue;
      }
      if (isWrapper &&
          !wrappedBaseReduced &&
          i > cmdIdx &&
          w != '2>&1' &&
          !w.startsWith('-') &&
          !_envAssignmentPattern.hasMatch(w) &&
          !(exeBaseLower == 'timeout' &&
              RegExp(r'^\d+(?:\.\d+)?[smhd]?$').hasMatch(w))) {
        w = _executableBasename(w);
        wrappedBaseReduced = true;
      }
      if (!isPsCommand && _shortFlagsClusterPattern.hasMatch(w)) {
        for (var j = 1; j < w.length; j++) {
          out.add('-${w[j]}');
        }
      } else {
        out.add(w);
      }
    }
    return out;
  }

  static bool _hasDangerousOptionFlag(List<String> args) {
    for (final arg in args) {
      if (arg == '--') break;
      if (arg.startsWith('--')) return true;
      if (arg.startsWith('-') && arg.length > 1) {
        final flags = arg.substring(1);
        if (flags.contains('r') ||
            flags.contains('R') ||
            flags.contains('f')) {
          return true;
        }
      }
    }
    return false;
  }

  static ({String? subcommand, List<String> remainingArgs})
      _extractGitSubcommand(List<String> args) {
    var skipNext = false;
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (skipNext) {
        skipNext = false;
        continue;
      }
      if (arg == '-C' ||
          arg == '-c' ||
          arg == '--git-dir' ||
          arg == '--work-tree' ||
          arg == '--namespace' ||
          arg == '--super-prefix' ||
          arg == '--exec-path' ||
          arg == '--config-env') {
        skipNext = true;
        continue;
      }
      if (arg.startsWith('-')) continue;
      return (
        subcommand: arg.toLowerCase(),
        remainingArgs: args.sublist(i + 1),
      );
    }
    return (subcommand: null, remainingArgs: const []);
  }

  static bool _isSegmentDangerous(
    List<String> normWords,
    String? separatorBefore,
    String? separatorAfter,
  ) {
    if (normWords.isEmpty) return false;
    var cmdIdx = 0;
    while (cmdIdx < normWords.length &&
        (normWords[cmdIdx] == '2>&1' ||
            _envAssignmentPattern.hasMatch(normWords[cmdIdx]))) {
      cmdIdx++;
    }
    if (cmdIdx >= normWords.length) return false;

    final unwrapped = _unwrapCommand(
      normWords[cmdIdx],
      normWords.sublist(cmdIdx + 1),
    );
    final exeLower =
        _stripExeSuffix(_executableBasename(unwrapped.command).toLowerCase());
    final args = unwrapped.args;
    final argsLower = args.map((a) => a.toLowerCase()).toList();

    if (_alwaysDangerousExecutables.contains(exeLower) ||
        exeLower.startsWith('mkfs.')) {
      return true;
    }

    if (exeLower == 'eval' && args.isNotEmpty) {
      if (containsDangerousPattern(args.join(' '))) {
        return true;
      }
    }

    if (exeLower == 'find') {
      for (var i = 0; i < args.length; i++) {
        final low = argsLower[i];
        if (low == '-exec' ||
            low == '-execdir' ||
            low == '-ok' ||
            low == '-okdir') {
          final payload = <String>[];
          for (var j = i + 1; j < args.length; j++) {
            if (args[j] == ';' || args[j] == '+') break;
            payload.add(args[j]);
          }
          if (payload.isNotEmpty &&
              _isSegmentDangerous(payload, null, null)) {
            return true;
          }
        }
      }
    }

    if (separatorBefore == '|' && _shellExecutables.contains(exeLower)) {
      return true;
    }

    if ((exeLower == 'curl' || exeLower == 'wget') && separatorAfter == '|') {
      return true;
    }

    if (_dangerousOptionCommands.contains(exeLower) &&
        _hasDangerousOptionFlag(args)) {
      return true;
    }

    if (exeLower == 'git') {
      final gitParsed = _extractGitSubcommand(args);
      final sub = gitParsed.subcommand;
      if ((sub == 'push' || sub == 'reset' || sub == 'clean') &&
          _hasDangerousOptionFlag(gitParsed.remainingArgs)) {
        return true;
      }
    }

    if (exeLower == 'dd' && argsLower.any((a) => a.startsWith('if='))) {
      return true;
    }

    if (exeLower == 'remove-item' &&
        (argsLower.any((a) => a == '-recurse' || a.startsWith('--')))) {
      return true;
    }

    if (exeLower == 'reg' && argsLower.isNotEmpty && argsLower.first == 'delete') {
      return true;
    }

    if ((exeLower == 'del' || exeLower == 'rd' || exeLower == 'rmdir') &&
        argsLower.any((a) => a == '/s' || a.startsWith('/s/'))) {
      return true;
    }

    return false;
  }
}
