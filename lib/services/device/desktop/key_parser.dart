/// Canonical modifier keys supported across Linux, Windows, and macOS.
enum DesktopKeyModifier {
  ctrl('ctrl'),
  alt('alt'),
  shift('shift'),
  meta('meta');

  const DesktopKeyModifier(this.wire);
  final String wire;
}

/// Parsed key chord consisting of zero or more modifiers and a canonical key.
class ParsedKeyChord {
  const ParsedKeyChord({
    required this.modifiers,
    required this.key,
  });

  final List<DesktopKeyModifier> modifiers;
  final String key;

  Map<String, dynamic> toChannelArgs() => <String, dynamic>{
        'modifiers': modifiers.map((m) => m.wire).toList(),
        'key': key,
      };
}

/// Parses `input_key` strings such as `"ctrl+s"`, `"cmd+shift+enter"`, `"f5"`,
/// `"pageup"`, or `"+"`.
abstract final class DesktopKeyParser {
  static const Map<String, DesktopKeyModifier> _modifierAliases = {
    'ctrl': DesktopKeyModifier.ctrl,
    'control': DesktopKeyModifier.ctrl,
    'alt': DesktopKeyModifier.alt,
    'option': DesktopKeyModifier.alt,
    'opt': DesktopKeyModifier.alt,
    'shift': DesktopKeyModifier.shift,
    'meta': DesktopKeyModifier.meta,
    'super': DesktopKeyModifier.meta,
    'cmd': DesktopKeyModifier.meta,
    'command': DesktopKeyModifier.meta,
    'win': DesktopKeyModifier.meta,
    'windows': DesktopKeyModifier.meta,
  };

  static const Map<String, String> _namedKeyAliases = {
    'enter': 'enter',
    'return': 'enter',
    'tab': 'tab',
    'esc': 'esc',
    'escape': 'esc',
    'backspace': 'backspace',
    'bs': 'backspace',
    'delete': 'delete',
    'del': 'delete',
    'up': 'up',
    'arrowup': 'up',
    'arrow_up': 'up',
    'down': 'down',
    'arrowdown': 'down',
    'arrow_down': 'down',
    'left': 'left',
    'arrowleft': 'left',
    'arrow_left': 'left',
    'right': 'right',
    'arrowright': 'right',
    'arrow_right': 'right',
    'home': 'home',
    'end': 'end',
    'pageup': 'pageup',
    'page_up': 'pageup',
    'pgup': 'pageup',
    'prior': 'pageup',
    'pagedown': 'pagedown',
    'page_down': 'pagedown',
    'pgdn': 'pagedown',
    'next': 'pagedown',
    'space': 'space',
    'spacebar': 'space',
    'plus': '+',
    'minus': '-',
    'f1': 'f1',
    'f2': 'f2',
    'f3': 'f3',
    'f4': 'f4',
    'f5': 'f5',
    'f6': 'f6',
    'f7': 'f7',
    'f8': 'f8',
    'f9': 'f9',
    'f10': 'f10',
    'f11': 'f11',
    'f12': 'f12',
  };

  static const Set<String> canonicalNamedKeys = {
    'enter',
    'tab',
    'esc',
    'backspace',
    'delete',
    'up',
    'down',
    'left',
    'right',
    'home',
    'end',
    'pageup',
    'pagedown',
    'space',
    'f1',
    'f2',
    'f3',
    'f4',
    'f5',
    'f6',
    'f7',
    'f8',
    'f9',
    'f10',
    'f11',
    'f12',
  };

  static ParsedKeyChord parse(String raw) {
    if (raw.isEmpty) {
      throw const FormatException('Key chord cannot be empty.');
    }

    if (raw == ' ') {
      return const ParsedKeyChord(modifiers: [], key: 'space');
    }

    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Key chord cannot be whitespace-only.');
    }

    if (trimmed == '+') {
      return const ParsedKeyChord(modifiers: [], key: '+');
    }

    // Handle trailing `+` used as the key itself, e.g. `ctrl++` or `ctrl+shift++`.
    String chordPart = trimmed;
    bool trailingPlusKey = false;
    if (trimmed.endsWith('++')) {
      chordPart = trimmed.substring(0, trimmed.length - 1);
      trailingPlusKey = true;
    }

    final tokens = chordPart.split('+').map((t) => t.trim()).toList();
    if (tokens.any((t) => t.isEmpty)) {
      if (!(trailingPlusKey && tokens.isNotEmpty && tokens.last.isEmpty)) {
        throw FormatException('Invalid key chord syntax: "$raw".');
      }
    }

    final modifiers = <DesktopKeyModifier>[];
    String? keyToken;

    if (trailingPlusKey) {
      // Every non-empty token before the trailing `+` must be a modifier.
      for (final token in tokens) {
        if (token.isEmpty) continue;
        final mod = _modifierAliases[token.toLowerCase()];
        if (mod == null) {
          throw FormatException(
            'Unexpected non-modifier token "$token" before "+" in "$raw".',
          );
        }
        if (!modifiers.contains(mod)) {
          modifiers.add(mod);
        }
      }
      keyToken = '+';
    } else {
      for (var i = 0; i < tokens.length; i++) {
        final token = tokens[i];
        final lower = token.toLowerCase();
        final isLast = i == tokens.length - 1;
        final mod = _modifierAliases[lower];
        if (mod != null && !isLast) {
          if (!modifiers.contains(mod)) {
            modifiers.add(mod);
          }
          continue;
        }
        if (!isLast) {
          throw FormatException(
            'Unknown modifier "$token" in key chord "$raw".',
          );
        }
        if (mod != null) {
          throw FormatException(
            'Key chord "$raw" is missing a primary key after modifier "$token".',
          );
        }
        keyToken = token;
      }
    }

    if (keyToken == null || keyToken.isEmpty) {
      throw FormatException('Missing key in chord "$raw".');
    }

    final canonicalKey = _normalizeKey(keyToken);
    return ParsedKeyChord(
      modifiers: List<DesktopKeyModifier>.unmodifiable(modifiers),
      key: canonicalKey,
    );
  }

  static String _normalizeKey(String token) {
    final lower = token.toLowerCase();
    final named = _namedKeyAliases[lower];
    if (named != null) {
      return named;
    }
    if (token.runes.length == 1) {
      final rune = token.runes.first;
      // Normalize ASCII uppercase A-Z to lowercase so "ctrl+S" -> ctrl + s.
      if (rune >= 0x41 && rune <= 0x5A) {
        return String.fromCharCode(rune + 0x20);
      }
      if (rune == 0x20) {
        return 'space';
      }
      return token;
    }
    throw FormatException('Unsupported key name "$token".');
  }
}
