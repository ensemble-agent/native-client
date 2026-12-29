import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/workspace_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sortThinkingLevels enforces canonical effort order', () {
    expect(
      sortThinkingLevels([
        ThinkingLevel.low,
        ThinkingLevel.medium,
        ThinkingLevel.high,
        ThinkingLevel.minimal,
      ]),
      [
        ThinkingLevel.minimal,
        ThinkingLevel.low,
        ThinkingLevel.medium,
        ThinkingLevel.high,
      ],
    );
    expect(
      sortThinkingLevels([
        ThinkingLevel.max,
        ThinkingLevel.high,
        ThinkingLevel.low,
        ThinkingLevel.off,
        ThinkingLevel.xhigh,
        ThinkingLevel.minimal,
        ThinkingLevel.medium,
        ThinkingLevel.low,
      ]),
      thinkingLevelOrder,
    );
  });

  test('HY branding, hy3/hy4 detection, and opencode-go unwrapping', () {
    expect(inferModelIconKey('opencode/hy4-flash-free'), ModelIconKey.hunyuan);
    expect(inferModelIconKey('opencode-go/hy4'), ModelIconKey.hunyuan);
    expect(inferModelIconKey('ocg/hy3'), ModelIconKey.hunyuan);
    expect(inferModelIconKey('tencent/hunyuan-large'), ModelIconKey.hunyuan);
    expect(inferModelIconKey('gemini-4-hydrogen'), ModelIconKey.gemini);

    const hyModel = UserModelOption(
      id: 'np/tencent/hy4-flash:free',
      displayName: 'HY4 Flash',
      iconKey: ModelIconKey.hunyuan,
      providerGroup: 'OpenCode Go',
    );
    final hyGroup = resolveModelProviderGroup(hyModel);
    expect(hyGroup.key, 'hunyuan');
    expect(hyGroup.label, 'HY');

    const dsModel = UserModelOption(
      id: 'opencode-go/deepseek-r1',
      displayName: 'DeepSeek R1',
      iconKey: ModelIconKey.deepseek,
      providerGroup: 'OpenCode',
    );
    final dsGroup = resolveModelProviderGroup(dsModel);
    expect(dsGroup.key, 'deepseek');
    expect(dsGroup.label, 'DeepSeek');

    const customGroupModel = UserModelOption(
      id: 'custom/foo',
      displayName: 'Foo',
      iconKey: ModelIconKey.spark,
      providerGroup: 'My Gateway',
    );
    expect(resolveModelProviderGroup(customGroupModel).order, 500);
  });

  test('detectMimeType recognizes ico, avif, and bmp images', () {
    expect(detectMimeType('favicon.ico'), 'image/x-icon');
    expect(detectMimeType('photo.avif'), 'image/avif');
    expect(detectMimeType('bitmap.bmp'), 'image/bmp');
  });

  test('parseWorkspaceFileHref rejects non-workspace absolute paths', () {
    expect(parseWorkspaceFileHref('/etc/passwd'), isNull);
    expect(parseWorkspaceFileHref('/root/.ssh/id_rsa'), isNull);
    expect(parseWorkspaceFileHref('/workspace/src/app.dart')?.path, 'src/app.dart');
  });

  test('BrowserSessionState parses running and stopped states', () {
    final stopped = BrowserSessionState.stopped('c1');
    expect(stopped.status, 'stopped');
    expect(stopped.isRunning, isFalse);

    final running = BrowserSessionState.fromJson({
      'conversationId': 'c1',
      'status': 'running',
      'url': 'https://example.com',
      'agentActive': true,
      'currentTool': 'browser_navigate',
      'idleTimeoutMinutes': 15,
    });
    expect(running.isRunning, isTrue);
    expect(running.agentActive, isTrue);
    expect(running.currentTool, 'browser_navigate');
    expect(running.url, 'https://example.com');
  });
}
