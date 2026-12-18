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
    required this.startOffset,
    required this.endOffset,
  });

  final String value;
  final bool isPureUnquoted;
  final bool hadUnquotedRedirection;
  final bool hadBackslashEscape;
  final int startOffset;
  final int endOffset;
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

/// Evaluates device tool calls against the configured [ApprovalMode],
/// capability switches, working-directory scope, and per-conversation grants.
///
/// ## Threat model (`confirm_risky`)
/// `confirm_risky` does **not** sandbox code execution inside the configured
/// working directory: allowlisted build tools (`make`, `npm run`, `./gradlew`,
/// `cargo`, `go`, and repo-local `git` config) may run project-defined code
/// inside `workingDirectory` because the model can already write files there
/// via `fs_write`.
///
/// It **does** guarantee:
/// 1. **No out-of-scope reads/writes**: `cwd`, explicit/relative path
///    arguments (checked via [PathScope], including symlinks), shell
///    redirections (except `2>&1`), and symlink-following traversal flags
///    (`grep -R`, `rg -L`, `ls -L`) cannot escape `workingDirectory` without
///    approval.
/// 2. **No destructive commands**: destructive commands and flags always ask.
/// 3. **No hidden execution injected from outside the project**: non-empty
///    `args.env`, any inline `KEY=VAL` env assignment prefix, path-qualified
///    executables outside `PATH` (except exact `./gradlew` / `gradlew.bat`),
///    wrappers/launchers, and non-table interpreters always ask.
class ApprovalPolicy {
  ApprovalPolicy({bool? isWindowsOverride})
      : _isWindowsOverride = isWindowsOverride;

  final bool? _isWindowsOverride;

  static final RegExp _envAssignmentPattern =
      RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)=.*$');
  static final RegExp _shortFlagsClusterPattern = RegExp(r'^-[A-Za-z]{2,}$');
  static final RegExp _pythonExecutablePattern =
      RegExp(r'^python(?:\d+(?:\.\d+)*)?$');
  static final RegExp _luaExecutablePattern =
      RegExp(r'^lua(?:jit|\d+(?:\.\d+)*)?$');
  static final RegExp _windowsDrivePattern = RegExp(r'^[a-zA-Z]:');
  static final RegExp _uriSchemePattern = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]+:');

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
    'dart',
  };

  /// Legacy entries present in the contract's `kDefaultCommandAllowlist` that
  /// are NOT part of the v1 built-in safe-command table and must not auto-run
  /// by default.
  static const Set<String> _legacyNonTableDefaults = <String>{
    'node',
    'python',
    'python3',
    'pip',
    'adb',
    'gradle',
    'cmake',
    'dotnet',
  };

  static const Set<String> _safeTableCommands = <String>{
    'git',
    'ls',
    'pwd',
    'cat',
    'head',
    'tail',
    'wc',
    'grep',
    'rg',
    'which',
    'echo',
    'flutter',
    'dart',
    'npm',
    './gradlew',
    'gradlew.bat',
    'gradlew',
    'cargo',
    'go',
    'make',
  };

  /// Safe read/utility commands added in v1 safe-command table that are absent
  /// from the contract file's `kDefaultCommandAllowlist`.
  static const Set<String> _v1BuiltInAdditions = <String>{
    'head',
    'tail',
    'wc',
    'grep',
    'rg',
    'which',
    'gradlew.bat',
    'gradlew',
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
    final baseLower = _stripWindowsExeSuffix(
      _executableBasename(executable).toLowerCase(),
    );
    return executable == '.' ||
        _wrapperOrLauncherExecutables.contains(baseLower) ||
        baseLower.startsWith('invoke-');
  }

  static bool _isInterpreter(String executable) {
    final baseLower = _stripWindowsExeSuffix(
      _executableBasename(executable).toLowerCase(),
    );
    return _shellExecutables.contains(baseLower) ||
        _otherInterpreters.contains(baseLower) ||
        _pythonExecutablePattern.hasMatch(baseLower) ||
        _luaExecutablePattern.hasMatch(baseLower);
  }

  static bool _isAlwaysDangerousExecutable(String executable) {
    final baseLower = _stripWindowsExeSuffix(
      _executableBasename(executable).toLowerCase(),
    );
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
    bool? isWindowsOverride,
  }) {
    if (command.contains('\n') || command.contains('\r')) {
      return ShellCommandAnalysis(
        isSimple: false,
        hasInlineInterpreterCode: false,
        segmentFirstTokens: extractAllCommandTokens(command),
        nonSimpleReason: 'Multiline shell commands require confirmation.',
      );
    }

    final isWin = isWindowsOverride ?? Platform.isWindows;
    final parsed = _tokenizeSegments(command, splitNewlines: false);
    final firstTokens = <String>[];
    final segmentArgsList = <List<String>>[];
    var hasDisallowedTokenChars = false;
    var hasWrapperOrLauncher = false;
    var hasInterpreter = false;
    var hasDangerousEnv = false;
    var hasUnsafePathArg = false;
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
        // Any inline env assignment prefix (e.g. FOO=1, MAKEFILES=..., GIT_*)
        // requires confirmation in confirm_risky (#48).
        hasDangerousEnv = true;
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
      segmentArgsList.add(rawArgs);

      if (_isInterpreter(firstWord)) {
        // `dart` is allowed only via its safe subcommands in the table
        // (`analyze`, `test`, `format`, `pub get`), never as a script runner.
        final baseLower = _stripWindowsExeSuffix(
          _executableBasename(firstWord).toLowerCase(),
        );
        if (baseLower != 'dart') {
          hasInterpreter = true;
        }
      }

      if (_hasUnsafePathArgument(
        rawArgs,
        effectiveCwd: effectiveCwd,
        workingDirectory: workingDirectory,
        isWin: isWin,
      )) {
        hasUnsafePathArg = true;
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
    } else if (hasInterpreter) {
      reason = 'Interpreter commands require confirmation.';
    } else if (hasUnsafePathArg) {
      reason = 'Path argument outside the working directory requires confirmation.';
    } else if (firstTokens.isEmpty) {
      reason = 'Empty shell command requires confirmation.';
    }

    return ShellCommandAnalysis(
      isSimple: reason == null,
      hasInlineInterpreterCode: hasInterpreter,
      segmentFirstTokens: firstTokens,
      nonSimpleReason: reason,
    );
  }

  static bool isSimpleShellCommand(
    String command, {
    String? effectiveCwd,
    String? workingDirectory,
    bool? isWindowsOverride,
  }) =>
      analyzeShellCommand(
        command,
        effectiveCwd: effectiveCwd,
        workingDirectory: workingDirectory,
        isWindowsOverride: isWindowsOverride,
      ).isSimple;

  PolicyDecision evaluate(
    DeviceToolCall call,
    DeviceControlSettings settings, {
    String? effectiveWorkingDirectory,
    bool? isWindowsOverride,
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

    final isWin = isWindowsOverride ?? _isWindowsOverride ?? Platform.isWindows;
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
          isWin: isWin,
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
    required bool isWin,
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
      case 'fs_transfer_download':
        final rawPathArg = call.args['path'];
        final rawPath = rawPathArg is String ? rawPathArg : '';
        final inside = rawPath.isNotEmpty &&
            effectiveWorkingDirectory != null &&
            PathScope.isWithinDirectory(
              rawPath,
              effectiveWorkingDirectory,
              baseDirectory: effectiveWorkingDirectory,
              isWindowsOverride: isWin,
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
        final rawEnv = call.args['env'];
        if (rawEnv != null && (rawEnv is! Map || rawEnv.isNotEmpty)) {
          return PolicyDecision.needsApproval(
            'Environment variable overrides require confirmation.',
            firstCommandToken: firstToken,
          );
        }

        if (containsDangerousPattern(command)) {
          return PolicyDecision.needsApproval(
            'Command matches a dangerous shell pattern.',
            firstCommandToken: firstToken,
          );
        }

        final resolvedCwd = _resolveContainedCwd(
          call,
          effectiveWorkingDirectory,
          isWin: isWin,
        );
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
          isWindowsOverride: isWin,
        );
        if (!analysis.isSimple || analysis.hasInlineInterpreterCode) {
          return PolicyDecision.needsApproval(
            analysis.nonSimpleReason ?? 'Command requires confirmation.',
            firstCommandToken: firstToken,
          );
        }

        final parsed = _tokenizeSegments(command, splitNewlines: false);
        final segments = parsed.segments.where((s) => s.tokens.isNotEmpty).toList();
        if (segments.isEmpty) {
          return PolicyDecision.needsApproval(
            'Empty shell command requires confirmation.',
            firstCommandToken: firstToken,
          );
        }

        final allSegmentsAllowed = segments.every((seg) {
          final cmdIdx = _firstCommandWordIndex(seg.tokens);
          if (cmdIdx == null) return false;
          final exe = seg.tokens[cmdIdx].value;
          final args = <String>[
            for (var i = cmdIdx + 1; i < seg.tokens.length; i++)
              if (!_isAllowedRedirectionToken(seg.tokens[i]))
                seg.tokens[i].value,
          ];
          return _isSegmentAllowedInConfirmRisky(
            call.conversationId,
            exe,
            args,
            settings,
            isWin: isWin,
          );
        });

        if (allSegmentsAllowed) {
          return PolicyDecision.allow(firstCommandToken: firstToken);
        }

        return PolicyDecision.needsApproval(
          'Command "${firstToken ?? command}" requires confirmation.',
          firstCommandToken: firstToken,
        );

      default:
        // Input tools, ui_action, and app_launch run freely in confirm_risky.
        return const PolicyDecision.allow();
    }
  }

  static bool _isExactProjectWrapper(String exe, {required bool isWin}) {
    if (exe == './gradlew' || exe == 'gradlew.bat') return true;
    if (isWin) {
      final low = exe.toLowerCase();
      return low == './gradlew' || low == 'gradlew.bat';
    }
    return false;
  }

  static bool _isBareExecutableName(String exe) {
    return !exe.contains('/') && !exe.contains(r'\') && !exe.contains(':');
  }

  bool _isSegmentAllowedInConfirmRisky(
    String conversationId,
    String exe,
    List<String> args,
    DeviceControlSettings settings, {
    required bool isWin,
  }) {
    // Only bare executable names (PATH lookup) and the explicit project-relative
    // Gradle wrappers (`./gradlew`, `gradlew.bat`) may auto-run (#49).
    final isProjectWrapper = _isExactProjectWrapper(exe, isWin: isWin);
    if (!isProjectWrapper && !_isBareExecutableName(exe)) {
      return false;
    }

    if (_isWrapperOrLauncher(exe) || _isAlwaysDangerousExecutable(exe)) {
      return false;
    }

    final baseRaw = _executableBasename(exe);
    final baseNormalized = isWin
        ? _stripWindowsExeSuffix(baseRaw.toLowerCase())
        : baseRaw;

    if (_isInterpreter(exe) && baseNormalized.toLowerCase() != 'dart') {
      return false;
    }

    final tableKey = _resolveTableKey(
      exe: exe,
      baseRaw: baseRaw,
      baseNormalized: baseNormalized,
      isWin: isWin,
    );

    if (tableKey != null) {
      // Built-in safe-command table entries MUST pass their structured rule;
      // chat grants and user allowlists never waive table restrictions.
      if (!_matchesSafeCommandTable(tableKey, args)) {
        return false;
      }
      if (_v1BuiltInAdditions.contains(tableKey)) {
        return true;
      }
      // For commands that also appear in kDefaultCommandAllowlist, honour
      // explicit user removals from Settings while supporting Windows
      // case/suffix normalization.
      return _allowlistContains(
            settings.commandAllowlist,
            exe: exe,
            isWin: isWin,
          ) ||
          _hasSessionGrantMatching(
            conversationId,
            exe: exe,
            isWin: isWin,
          );
    }

    // `dart` non-table invocations never fall back to user allowlist/grants.
    if (baseNormalized.toLowerCase() == 'dart') {
      return false;
    }

    // User-added allowlist entries (excluding legacy non-table defaults from
    // kDefaultCommandAllowlist) or exact plain chat grants.
    final isLegacyDefault = _legacyNonTableDefaults.contains(
      _stripWindowsExeSuffix(baseRaw.toLowerCase()),
    );
    if (!isLegacyDefault &&
        _allowlistContains(
          settings.commandAllowlist,
          exe: exe,
          isWin: isWin,
        )) {
      return true;
    }

    return _hasSessionGrantMatching(
      conversationId,
      exe: exe,
      isWin: isWin,
    );
  }

  static String? _resolveTableKey({
    required String exe,
    required String baseRaw,
    required String baseNormalized,
    required bool isWin,
  }) {
    if (exe == './gradlew' || (isWin && exe.toLowerCase() == './gradlew')) {
      return './gradlew';
    }
    if (exe == 'gradlew.bat' || (isWin && exe.toLowerCase() == 'gradlew.bat')) {
      return 'gradlew.bat';
    }
    if (!_isBareExecutableName(exe)) return null;
    final candidate = isWin ? baseNormalized : baseRaw;
    if (candidate == './gradlew' ||
        candidate == 'gradlew.bat' ||
        candidate == 'gradlew') {
      return null;
    }
    if (_safeTableCommands.contains(candidate)) {
      return candidate;
    }
    return null;
  }

  static bool _allowlistContains(
    List<String> allowlist, {
    required String exe,
    required bool isWin,
  }) {
    if (!isWin) {
      return allowlist.contains(exe);
    }
    final targetExe = _stripWindowsExeSuffix(exe.toLowerCase());
    for (final entry in allowlist) {
      if (_isExactProjectWrapper(exe, isWin: true) &&
          _isExactProjectWrapper(entry, isWin: true)) {
        if (entry.toLowerCase() == exe.toLowerCase() ||
            entry == './gradlew') {
          return true;
        }
      }
      if (!_isBareExecutableName(entry)) continue;
      final normEntry = _stripWindowsExeSuffix(entry.toLowerCase());
      if (normEntry == targetExe) {
        return true;
      }
    }
    return false;
  }

  bool _hasSessionGrantMatching(
    String conversationId, {
    required String exe,
    required bool isWin,
  }) {
    if (hasSessionGrant(conversationId, 'shell_exec', exe)) {
      return true;
    }
    if (isWin) {
      final grants = _sessionGrantsByConv[conversationId];
      if (grants == null || grants.isEmpty) return false;
      final targetExe = _stripWindowsExeSuffix(exe.toLowerCase());
      for (final g in grants) {
        if (g.tool != 'shell_exec' || g.firstToken == null) continue;
        final tok = g.firstToken!;
        if (!_isBareExecutableName(tok) &&
            !_isExactProjectWrapper(tok, isWin: true)) {
          continue;
        }
        if (_isWrapperOrLauncher(tok) ||
            _isInterpreter(tok) ||
            _isAlwaysDangerousExecutable(tok)) {
          continue;
        }
        final normTok = _stripWindowsExeSuffix(tok.toLowerCase());
        if (normTok == targetExe) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _matchesSafeCommandTable(String key, List<String> args) {
    switch (key) {
      case 'ls':
        return _validateArgsWithSpec(
          args,
          shortFlagChars: const {'l', 'a', 'A', 'h', '1', 't', 'r', 'S', 'd', 'F', 'R'},
          allowShortCluster: true,
          flags: const {
            '--all',
            '--almost-all',
            '--human-readable',
            '--classify',
            '--directory',
            '--reverse',
          },
        );
      case 'pwd':
        return _validateArgsWithSpec(
          args,
          flags: const {'-L', '-P'},
          allowPositional: false,
        );
      case 'cat':
        return _validateArgsWithSpec(
          args,
          shortFlagChars: const {'n', 'b', 's', 'E', 'T', 'v'},
          allowShortCluster: true,
          flags: const {'--number', '--number-nonblank', '--squeeze-blank'},
        );
      case 'head':
      case 'tail':
        return _validateArgsWithSpec(
          args,
          flags: const {'-q', '--quiet', '--silent', '-v', '--verbose'},
          intFlags: const {'-n', '--lines', '-c', '--bytes'},
          allowNumericShort: true,
        );
      case 'wc':
        return _validateArgsWithSpec(
          args,
          shortFlagChars: const {'l', 'w', 'c', 'm', 'L'},
          allowShortCluster: true,
          flags: const {
            '--lines',
            '--words',
            '--chars',
            '--bytes',
            '--max-line-length',
          },
        );
      case 'grep':
        return _validateArgsWithSpec(
          args,
          shortFlagChars: const {
            'i', 'v', 'n', 'H', 'h', 'l', 'L', 'c', 'q', 's', 'w', 'x', 'F',
            'E', 'o', 'r', 'I',
          },
          allowShortCluster: true,
          flags: const {
            '--line-number',
            '--ignore-case',
            '--invert-match',
            '--fixed-strings',
            '--extended-regexp',
            '--files-with-matches',
            '--count',
            '--recursive',
            '--color',
          },
          valueFlags: const {
            '-e',
            '--regexp',
            '--color',
            '--include',
            '--exclude',
            '--exclude-dir',
          },
          intFlags: const {'-m', '--max-count', '-A', '-B', '-C'},
        );
      case 'rg':
        return _validateArgsWithSpec(
          args,
          shortFlagChars: const {
            'i', 'v', 'n', 'H', 'h', 'l', 'c', 'q', 's', 'w', 'x', 'F', 'S',
            'u', 'o',
          },
          allowShortCluster: true,
          flags: const {
            '--line-number',
            '--no-heading',
            '--with-filename',
            '--no-filename',
            '--ignore-case',
            '--smart-case',
            '--fixed-strings',
            '--files-with-matches',
            '--files',
            '--count',
            '--hidden',
            '--no-ignore',
            '--json',
            '--vimgrep',
            '--color',
          },
          valueFlags: const {
            '-e',
            '--regexp',
            '-t',
            '--type',
            '-T',
            '--type-not',
            '-g',
            '--glob',
            '--color',
          },
          intFlags: const {'-m', '--max-count', '-d', '--max-depth', '-A', '-B', '-C'},
        );
      case 'which':
        return _validateArgsWithSpec(args, flags: const {'-a'});
      case 'echo':
        return _validateArgsWithSpec(args, flags: const {'-n'});
      case 'git':
        return _matchesGitSafeCommand(args);
      case 'flutter':
        return _matchesFlutterSafeCommand(args);
      case 'dart':
        return _matchesDartSafeCommand(args);
      case 'npm':
        return _matchesNpmSafeCommand(args);
      case './gradlew':
      case 'gradlew.bat':
      case 'gradlew':
        return _validateArgsWithSpec(
          args,
          flags: const {
            '--info',
            '--debug',
            '--stacktrace',
            '--offline',
            '--no-daemon',
            '--daemon',
            '--parallel',
            '--rerun-tasks',
            '-q',
            '--quiet',
            '-s',
            '-d',
          },
          valueFlags: const {'--console'},
          intFlags: const {'--max-workers'},
        );
      case 'cargo':
        if (args.isEmpty || args.first.startsWith('-')) return false;
        final sub = args.first;
        if (sub != 'build' && sub != 'test' && sub != 'check') return false;
        return _validateArgsWithSpec(
          args.sublist(1),
          flags: const {
            '--release',
            '--debug',
            '--all-targets',
            '--all-features',
            '--no-default-features',
            '--workspace',
            '--lib',
            '--bin',
            '--bins',
            '--tests',
            '--examples',
            '--offline',
            '--locked',
            '--frozen',
            '-q',
            '--quiet',
            '-v',
            '--verbose',
          },
          valueFlags: const {'--features', '-p', '--package', '--message-format', '--target'},
          intFlags: const {'-j', '--jobs'},
        );
      case 'go':
        if (args.isEmpty || args.first.startsWith('-')) return false;
        final sub = args.first;
        if (sub != 'build' && sub != 'test' && sub != 'vet') return false;
        return _validateArgsWithSpec(
          args.sublist(1),
          flags: const {'-v', '-race', '-short', '-json', '-cover'},
          valueFlags: const {'-run', '-bench', '-tags', '-mod'},
          intFlags: const {'-count', '-p'},
        );
      case 'make':
        return _validateArgsWithSpec(
          args,
          flags: const {
            '-n',
            '--just-print',
            '--dry-run',
            '-s',
            '--silent',
            '--quiet',
            '-B',
            '--always-make',
            '-k',
            '--keep-going',
          },
          intFlags: const {'-j', '--jobs'},
          rejectEqualsInPositional: true,
        );
      default:
        return false;
    }
  }

  static bool _matchesGitSafeCommand(List<String> args) {
    if (args.isEmpty || args.first.startsWith('-')) return false;
    final sub = args.first;
    final rest = args.sublist(1);
    switch (sub) {
      case 'status':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '-s',
            '--short',
            '-b',
            '--branch',
            '--porcelain',
            '-u',
            '--untracked-files',
            '--ignored',
            '-v',
            '--verbose',
            '--show-stash',
            '--ahead-behind',
            '--no-ahead-behind',
            '-uno',
            '-unormal',
            '-uall',
          },
          valueFlags: const {'--porcelain', '--untracked-files'},
        );
      case 'log':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--oneline',
            '--stat',
            '--numstat',
            '--shortstat',
            '--name-only',
            '--name-status',
            '--graph',
            '--decorate',
            '--no-decorate',
            '--all',
            '--branches',
            '--tags',
            '--remotes',
            '--first-parent',
            '--merges',
            '--no-merges',
            '--reverse',
            '--abbrev-commit',
            '-p',
            '--patch',
            '--no-ext-diff',
            '--no-textconv',
          },
          intFlags: const {'-n', '--max-count', '--skip', '-U', '--unified', '--abbrev'},
          valueFlags: const {
            '--since',
            '--after',
            '--until',
            '--before',
            '--author',
            '--committer',
            '--grep',
            '--format',
            '--pretty',
            '--date',
            '--decorate',
            '-S',
            '-G',
          },
        );
      case 'diff':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--stat',
            '--numstat',
            '--shortstat',
            '--name-only',
            '--name-status',
            '--cached',
            '--staged',
            '--check',
            '--summary',
            '--word-diff',
            '--color',
            '--no-color',
            '-w',
            '--ignore-all-space',
            '-b',
            '--ignore-space-change',
            '--no-ext-diff',
            '--no-textconv',
          },
          intFlags: const {'-U', '--unified', '--abbrev'},
          valueFlags: const {'--diff-filter', '--src-prefix', '--dst-prefix'},
        );
      case 'show':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--stat',
            '--numstat',
            '--shortstat',
            '--name-only',
            '--name-status',
            '--oneline',
            '--no-patch',
            '-s',
            '--abbrev-commit',
            '--no-ext-diff',
            '--no-textconv',
          },
          intFlags: const {'-U', '--unified', '--abbrev'},
          valueFlags: const {'--format', '--pretty', '--date'},
        );
      case 'branch':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--list',
            '-a',
            '--all',
            '-r',
            '--remotes',
            '-v',
            '--verbose',
            '-vv',
            '--merged',
            '--no-merged',
            '--contains',
            '--no-contains',
            '--show-current',
          },
          allowPositional: false,
        );
      case 'rev-parse':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--abbrev-ref',
            '--short',
            '--show-toplevel',
            '--git-dir',
            '--is-inside-work-tree',
            '--is-bare-repository',
            '--verify',
            '-q',
            '--quiet',
            '--symbolic',
            '--symbolic-full-name',
          },
          intFlags: const {'--short'},
          valueFlags: const {'--abbrev-ref'},
        );
      case 'ls-files':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '-s',
            '--stage',
            '-c',
            '--cached',
            '-m',
            '--modified',
            '-d',
            '--deleted',
            '-o',
            '--others',
            '-i',
            '--ignored',
            '-u',
            '--unmerged',
            '-k',
            '--killed',
            '--exclude-standard',
            '--full-name',
            '--error-unmatch',
          },
        );
      case 'remote':
        return _validateArgsWithSpec(
          rest,
          flags: const {'-v', '--verbose'},
          allowPositional: false,
          allowDoubleDash: false,
        );
      default:
        return false;
    }
  }

  static bool _matchesFlutterSafeCommand(List<String> args) {
    if (args.isEmpty || args.first.startsWith('-')) return false;
    final sub = args.first;
    final rest = args.sublist(1);
    switch (sub) {
      case 'test':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--no-pub',
            '--pub',
            '--coverage',
            '--update-goldens',
            '--machine',
            '-v',
            '--verbose',
          },
          valueFlags: const {
            '--reporter',
            '-r',
            '--name',
            '--plain-name',
            '--tags',
            '--exclude-tags',
          },
          intFlags: const {'--concurrency', '-j'},
        );
      case 'analyze':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--no-pub',
            '--pub',
            '--no-fatal-infos',
            '--no-fatal-warnings',
            '-v',
            '--verbose',
          },
        );
      case 'pub':
        if (rest.isEmpty || rest.first != 'get') return false;
        return _validateArgsWithSpec(
          rest.sublist(1),
          flags: const {'--offline', '--no-example', '-v', '--verbose'},
          allowPositional: false,
        );
      case 'build':
        if (rest.isEmpty || rest.first.startsWith('-')) return false;
        return _validateArgsWithSpec(
          rest.sublist(1),
          flags: const {
            '--debug',
            '--release',
            '--profile',
            '--no-pub',
            '--tree-shake-icons',
            '-v',
            '--verbose',
          },
          valueFlags: const {
            '--flavor',
            '--target',
            '-t',
            '--dart-define',
            '--build-name',
            '--split-debug-info',
          },
          intFlags: const {'--build-number'},
        );
      case 'doctor':
        return _validateArgsWithSpec(
          rest,
          flags: const {'-v', '--verbose'},
          allowPositional: false,
        );
      default:
        return false;
    }
  }

  static bool _matchesDartSafeCommand(List<String> args) {
    if (args.isEmpty || args.first.startsWith('-')) return false;
    final sub = args.first;
    final rest = args.sublist(1);
    switch (sub) {
      case 'analyze':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--fatal-infos',
            '--fatal-warnings',
            '--no-fatal-infos',
            '--no-fatal-warnings',
            '-v',
            '--verbose',
          },
        );
      case 'test':
        return _validateArgsWithSpec(
          rest,
          flags: const {'-v', '--verbose'},
          valueFlags: const {
            '--reporter',
            '-r',
            '--name',
            '-n',
            '--plain-name',
            '--platform',
            '-p',
            '--tags',
            '--exclude-tags',
          },
          intFlags: const {'--concurrency', '-j'},
        );
      case 'format':
        return _validateArgsWithSpec(
          rest,
          flags: const {'--set-exit-if-changed', '--fix'},
          valueFlags: const {'--output', '-o'},
          intFlags: const {'--line-length', '-l'},
        );
      case 'pub':
        if (rest.isEmpty || rest.first != 'get') return false;
        return _validateArgsWithSpec(
          rest.sublist(1),
          flags: const {'--offline', '--no-example', '-v', '--verbose'},
          allowPositional: false,
        );
      default:
        return false;
    }
  }

  static bool _matchesNpmSafeCommand(List<String> args) {
    if (args.isEmpty || args.first.startsWith('-')) return false;
    final sub = args.first;
    final rest = args.sublist(1);
    switch (sub) {
      case 'ci':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--offline',
            '--prefer-offline',
            '--no-audit',
            '--no-fund',
            '--silent',
            '--verbose',
          },
          valueFlags: const {'--loglevel'},
          allowPositional: false,
        );
      case 'install':
      case 'i':
        return _validateArgsWithSpec(
          rest,
          flags: const {
            '--offline',
            '--prefer-offline',
            '--no-audit',
            '--no-fund',
            '--save-dev',
            '-D',
            '--save-exact',
            '-E',
            '--silent',
            '--verbose',
          },
          valueFlags: const {'--loglevel'},
          allowPositional: false,
        );
      case 'test':
        return _validateArgsWithSpec(
          rest,
          flags: const {'--silent', '--verbose'},
        );
      case 'run':
        if (rest.isEmpty || rest.first.startsWith('-')) return false;
        return _validateArgsWithSpec(
          rest.sublist(1),
          flags: const {'--silent', '--if-present', '--verbose'},
          valueFlags: const {'--workspace', '-w'},
        );
      default:
        return false;
    }
  }

  static bool _validateArgsWithSpec(
    List<String> args, {
    Set<String> flags = const {},
    Set<String> valueFlags = const {},
    Set<String> intFlags = const {},
    Set<String> shortFlagChars = const {},
    bool allowShortCluster = false,
    bool allowDoubleDash = true,
    bool allowPositional = true,
    bool allowNumericShort = false,
    bool rejectEqualsInPositional = false,
  }) {
    var i = 0;
    var afterDoubleDash = false;
    while (i < args.length) {
      final arg = args[i];
      if (!afterDoubleDash && arg == '--') {
        if (!allowDoubleDash) return false;
        afterDoubleDash = true;
        i++;
        continue;
      }
      if (!afterDoubleDash && arg.startsWith('-') && arg.length > 1) {
        if (flags.contains(arg)) {
          i++;
          continue;
        }
        if (allowNumericShort && RegExp(r'^-\d+$').hasMatch(arg)) {
          i++;
          continue;
        }
        final eqIdx = arg.indexOf('=');
        if (eqIdx > 0) {
          final key = arg.substring(0, eqIdx);
          if (valueFlags.contains(key)) {
            i++;
            continue;
          }
          if (intFlags.contains(key) &&
              RegExp(r'^\d+$').hasMatch(arg.substring(eqIdx + 1))) {
            i++;
            continue;
          }
          return false;
        }
        if (valueFlags.contains(arg)) {
          if (i + 1 >= args.length) return false;
          i += 2;
          continue;
        }
        if (intFlags.contains(arg)) {
          if (i + 1 >= args.length ||
              !RegExp(r'^\d+$').hasMatch(args[i + 1])) {
            return false;
          }
          i += 2;
          continue;
        }
        var matchedAttached = false;
        for (final vf in intFlags) {
          if (!vf.startsWith('--') &&
              vf.length == 2 &&
              arg.startsWith(vf) &&
              RegExp(r'^\d+$').hasMatch(arg.substring(2))) {
            matchedAttached = true;
            break;
          }
        }
        if (matchedAttached) {
          i++;
          continue;
        }
        if (allowShortCluster &&
            !arg.startsWith('--') &&
            arg.substring(1).split('').every(shortFlagChars.contains)) {
          i++;
          continue;
        }
        return false;
      }
      if (!allowPositional) return false;
      if (rejectEqualsInPositional && arg.contains('=')) return false;
      i++;
    }
    return true;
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
    String? effectiveWorkingDirectory, {
    required bool isWin,
  }) {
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
      isWindowsOverride: isWin,
    )) {
      return null;
    }
    return PathScope.canonicalizePath(
      targetCwd,
      baseDirectory: effectiveWorkingDirectory,
      isWindowsOverride: isWin,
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
    var tokenStart = 0;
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

    void flushToken(int endOffset) {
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
          startOffset: tokenStart,
          endOffset: endOffset,
        ),
      );
      hasToken = false;
      isPureUnquoted = true;
      hadUnquotedRedirection = false;
      hadBackslashEscape = false;
    }

    void flushSegment(String? sep, int endOffset) {
      flushToken(endOffset);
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

    void markTokenStart(int idx) {
      if (!hasToken) {
        tokenStart = idx;
        hasToken = true;
      }
    }

    for (var i = 0; i < command.length; i++) {
      final ch = command[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        markTokenStart(i);
        isPureUnquoted = false;
        continue;
      }
      if (ch == r'\' && !inSingle) {
        escaped = true;
        hadBackslashEscape = true;
        markTokenStart(i);
        isPureUnquoted = false;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
        markTokenStart(i);
        isPureUnquoted = false;
        continue;
      }
      if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
        markTokenStart(i);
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
          markTokenStart(i);
          continue;
        }
        if (ch == '(' || ch == ')' || ch == '{' || ch == '}') {
          hasSubshellOrBraces = true;
          flushToken(i);
          continue;
        }
        if (ch == ';') {
          flushSegment(';', i);
          continue;
        }
        if (ch == '\n' || ch == '\r') {
          if (!splitNewlines) {
            hasDisallowedSyntax = true;
          }
          flushSegment('\n', i);
          continue;
        }
        if (ch == '|') {
          if (i + 1 < command.length && command[i + 1] == '|') {
            flushSegment('||', i);
            i++;
          } else {
            flushSegment('|', i);
          }
          continue;
        }
        if (ch == '&') {
          if (i + 1 < command.length && command[i + 1] == '&') {
            flushSegment('&&', i);
            i++;
            continue;
          }
          final nextIsGt = i + 1 < command.length && command[i + 1] == '>';
          final cur = buf.toString();
          final prevWasRedir = cur.endsWith('>') || cur.endsWith('<');
          if (nextIsGt || prevWasRedir) {
            hadUnquotedRedirection = true;
            buf.write(ch);
            markTokenStart(i);
            continue;
          }
          hasBackgroundAmpersand = true;
          flushSegment('&', i);
          continue;
        }
        if (ch == ' ' || ch == '\t') {
          flushToken(i);
          continue;
        }
      }

      buf.write(ch);
      markTokenStart(i);
    }

    flushSegment(null, command.length);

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

  /// Hardens safe `git` segments in [command] by disabling `core.fsmonitor`,
  /// `diff.external`, `--ext-diff`, and `--textconv` (#50). Returns the
  /// rewritten command and whether any git segment was hardened.
  static ({String command, bool hardened}) hardenGitCommand(String command) {
    if (command.contains('\n') || command.contains('\r')) {
      return (command: command, hardened: false);
    }
    final parsed = _tokenizeSegments(command, splitNewlines: false);
    final insertions = <({int offset, String text})>[];

    for (final seg in parsed.segments) {
      if (seg.tokens.isEmpty) continue;
      final cmdIdx = _firstCommandWordIndex(seg.tokens);
      if (cmdIdx == null) continue;
      // Do not touch segments that have inline env prefixes.
      if (seg.tokens.take(cmdIdx).any((t) => _envAssignmentPattern.hasMatch(t.value))) {
        continue;
      }
      final exeTok = seg.tokens[cmdIdx];
      final exe = exeTok.value;
      if (!_isBareExecutableName(exe)) continue;
      final baseLower = _stripWindowsExeSuffix(exe.toLowerCase());
      if (baseLower != 'git') continue;

      if (cmdIdx + 1 >= seg.tokens.length) continue;
      final subTok = seg.tokens[cmdIdx + 1];
      final sub = subTok.value;
      if (sub.startsWith('-')) continue;
      if (sub != 'status' &&
          sub != 'log' &&
          sub != 'diff' &&
          sub != 'show' &&
          sub != 'branch' &&
          sub != 'rev-parse' &&
          sub != 'ls-files' &&
          sub != 'remote') {
        continue;
      }

      insertions.add((
        offset: exeTok.endOffset,
        text: ' -c core.fsmonitor= -c diff.external=',
      ));
      if (sub == 'diff' || sub == 'show' || sub == 'log') {
        insertions.add((
          offset: subTok.endOffset,
          text: ' --no-ext-diff --no-textconv',
        ));
      }
    }

    if (insertions.isEmpty) {
      return (command: command, hardened: false);
    }
    insertions.sort((a, b) => b.offset.compareTo(a.offset));
    var out = command;
    for (final ins in insertions) {
      out = '${out.substring(0, ins.offset)}${ins.text}${out.substring(ins.offset)}';
    }
    return (command: out, hardened: true);
  }

  static bool _hasUnsafePathArgument(
    List<String> args, {
    required String? effectiveCwd,
    required String? workingDirectory,
    required bool isWin,
  }) {
    final candidates = <String>[];
    for (final arg in args) {
      if (arg.startsWith('-')) {
        final eqIdx = arg.indexOf('=');
        if (eqIdx >= 0) {
          candidates.add(arg.substring(eqIdx + 1));
        } else if (!arg.startsWith('--') && arg.length > 2) {
          final tail = arg.substring(2);
          if (tail.startsWith('/') ||
              tail.startsWith(r'\') ||
              tail.startsWith('~') ||
              _windowsDrivePattern.hasMatch(tail) ||
              _uriSchemePattern.hasMatch(tail) ||
              tail.split(RegExp(r'[/\\]')).contains('..')) {
            return true;
          }
        }
      } else {
        candidates.add(arg);
      }
    }

    for (final candidate in candidates) {
      if (candidate.isEmpty) continue;
      if (candidate.startsWith('~')) return true;
      if (candidate.startsWith('/') || candidate.startsWith(r'\')) return true;
      if (_windowsDrivePattern.hasMatch(candidate)) return true;
      if (_uriSchemePattern.hasMatch(candidate)) return true;
      if (candidate.split(RegExp(r'[/\\]')).contains('..')) return true;

      if (effectiveCwd == null ||
          effectiveCwd.isEmpty ||
          workingDirectory == null ||
          workingDirectory.isEmpty) {
        return true;
      }

      if (!PathScope.isWithinDirectory(
            candidate,
            effectiveCwd,
            baseDirectory: effectiveCwd,
            isWindowsOverride: isWin,
          ) ||
          !PathScope.isWithinDirectory(
            candidate,
            workingDirectory,
            baseDirectory: effectiveCwd,
            isWindowsOverride: isWin,
          )) {
        return true;
      }
    }
    return false;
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
      final baseLower = _stripWindowsExeSuffix(
        _executableBasename(currentCmd).toLowerCase(),
      );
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

  static String _stripWindowsExeSuffix(String lowerBase) {
    for (final ext in const ['.exe', '.cmd', '.bat']) {
      if (lowerBase.endsWith(ext)) {
        return lowerBase.substring(0, lowerBase.length - ext.length);
      }
    }
    return lowerBase;
  }

  static List<String> _normalizeSegmentWords(List<_ShellToken> tokens) {
    if (tokens.isEmpty) return const [];
    final cmdIdx = _firstCommandWordIndex(tokens);
    final rawWords = tokens.map((t) => t.value).toList();
    if (cmdIdx == null) return rawWords;

    final exeBase = _executableBasename(rawWords[cmdIdx]);
    final exeBaseLower = _stripWindowsExeSuffix(exeBase.toLowerCase());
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
    final exeLower = _stripWindowsExeSuffix(
      _executableBasename(unwrapped.command).toLowerCase(),
    );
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

    if (exeLower == 'tar') {
      for (final a in argsLower) {
        if (a == '--to-command' ||
            a.startsWith('--to-command=') ||
            a == '--checkpoint-action' ||
            a.startsWith('--checkpoint-action=') ||
            a == '--use-compress-program' ||
            a.startsWith('--use-compress-program=') ||
            a == '--rsh-command' ||
            a.startsWith('--rsh-command=') ||
            a == '-i') {
          // Note: tar -I is --use-compress-program (case-sensitive -I)
          if (a != '-i') return true;
        }
      }
      if (args.any((a) => a == '-I' || a.startsWith('-I'))) {
        return true;
      }
    }

    if (exeLower == 'rg') {
      for (final a in argsLower) {
        if (a == '--pre' ||
            a.startsWith('--pre=') ||
            a == '--pre-glob' ||
            a.startsWith('--pre-glob=') ||
            a == '--search-zip' ||
            a == '--follow' ||
            a == '-z' ||
            a == '--preprocessor' ||
            a.startsWith('--preprocessor=')) {
          return true;
        }
      }
      for (final a in args) {
        if (a == '-L' ||
            (a.startsWith('-') && !a.startsWith('--') && a.substring(1).contains('L'))) {
          return true;
        }
      }
    }

    if (exeLower == 'grep') {
      for (final a in argsLower) {
        if (a == '-f' ||
            a == '--file' ||
            a.startsWith('--file=') ||
            a == '--dereference-recursive' ||
            (a.startsWith('-') && !a.startsWith('--') && a.substring(1).contains('f'))) {
          return true;
        }
      }
      for (final a in args) {
        if (a == '-R' ||
            (a.startsWith('-') && !a.startsWith('--') && a.substring(1).contains('R'))) {
          return true;
        }
      }
    }

    if (exeLower == 'ls') {
      for (final a in argsLower) {
        if (a == '--dereference') return true;
      }
      for (final a in args) {
        if (a == '-L' ||
            (a.startsWith('-') && !a.startsWith('--') && a.substring(1).contains('L'))) {
          return true;
        }
      }
    }

    if (exeLower == 'cmake') {
      for (final a in args) {
        if (a == '-P' || a == '-E' || a.startsWith('-P') || a.startsWith('-E')) {
          return true;
        }
      }
    }

    if (exeLower == 'git') {
      for (final a in args) {
        if (a == '-c' ||
            a == '--exec-path' ||
            a.startsWith('--exec-path=') ||
            a == '--ext-diff' ||
            a == '--textconv' ||
            a == '--output' ||
            a.startsWith('--output=') ||
            a == '-O' ||
            a.startsWith('-O') ||
            a == '--open-files-in-pager' ||
            a.startsWith('--open-files-in-pager=')) {
          return true;
        }
      }
      final gitParsed = _extractGitSubcommand(args);
      final sub = gitParsed.subcommand;
      if (sub == 'config') return true;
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
