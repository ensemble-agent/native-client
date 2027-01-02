const int kDeviceProtocolVersion = 1;

enum DevicePlatform {
  linux('linux'),
  windows('windows'),
  macos('macos'),
  android('android');

  const DevicePlatform(this.wire);
  final String wire;

  static DevicePlatform? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum DeviceCapability {
  shell('shell'),
  files('files'),
  screen('screen'),
  input('input'),
  uiTree('uiTree'),
  apps('apps'),
  info('info');

  const DeviceCapability(this.wire);
  final String wire;

  static DeviceCapability? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum ApprovalMode {
  confirmRisky('confirm_risky'),
  approveAll('approve_all'),
  fullTrust('full_trust');

  const ApprovalMode(this.wire);
  final String wire;

  static ApprovalMode? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum DeviceErrorCode {
  deniedByUser('denied_by_user'),
  capabilityDisabled('capability_disabled'),
  notSupported('not_supported'),
  invalidArgs('invalid_args'),
  timeout('timeout'),
  cancelled('cancelled'),
  executionFailed('execution_failed'),
  deviceOffline('device_offline'),
  outsideScope('outside_scope'),
  alreadyExists('already_exists');

  const DeviceErrorCode(this.wire);
  final String wire;

  static DeviceErrorCode? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

enum DeviceToolRisk {
  read('read'),
  write('write'),
  dangerous('dangerous');

  const DeviceToolRisk(this.wire);
  final String wire;

  static DeviceToolRisk? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

class DeviceToolDescriptor {
  const DeviceToolDescriptor({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.capability,
    required this.risk,
  });

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
  final DeviceCapability capability;
  final DeviceToolRisk risk;

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'inputSchema': inputSchema,
        'capability': capability.wire,
        'risk': risk.wire,
      };

  factory DeviceToolDescriptor.fromJson(Map<String, dynamic> json) {
    final rawSchema = json['inputSchema'];
    return DeviceToolDescriptor(
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      inputSchema:
          rawSchema is Map ? Map<String, dynamic>.from(rawSchema) : const {},
      capability:
          DeviceCapability.parse(json['capability']) ?? DeviceCapability.info,
      risk: DeviceToolRisk.parse(json['risk']) ?? DeviceToolRisk.read,
    );
  }
}

class DeviceToolCall {
  const DeviceToolCall({
    required this.requestId,
    required this.deviceId,
    required this.conversationId,
    required this.tool,
    this.args = const {},
    this.timeoutMs = 120000,
  });

  final String requestId;
  final String deviceId;
  final String conversationId;
  final String tool;
  final Map<String, dynamic> args;
  final int timeoutMs;

  Map<String, dynamic> toJson() => {
        'requestId': requestId,
        'deviceId': deviceId,
        'conversationId': conversationId,
        'tool': tool,
        'args': args,
        'timeoutMs': timeoutMs,
      };

  factory DeviceToolCall.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['args'];
    return DeviceToolCall(
      requestId: json['requestId']?.toString() ?? '',
      deviceId: json['deviceId']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      tool: json['tool']?.toString() ?? '',
      args: rawArgs is Map ? Map<String, dynamic>.from(rawArgs) : const {},
      timeoutMs: (json['timeoutMs'] as num?)?.toInt() ?? 120000,
    );
  }
}

class DeviceToolContent {
  const DeviceToolContent.text(String this.text)
      : type = 'text',
        mimeType = null,
        data = null;

  const DeviceToolContent.image({
    required String this.data,
    String this.mimeType = 'image/jpeg',
  })  : type = 'image',
        text = null;

  final String type;
  final String? text;
  final String? mimeType;
  final String? data;

  bool get isText => type == 'text';
  bool get isImage => type == 'image';

  Map<String, dynamic> toJson() {
    if (isImage) {
      return {
        'type': 'image',
        'mimeType': mimeType ?? 'image/jpeg',
        'data': data ?? '',
      };
    }
    return {
      'type': 'text',
      'text': text ?? '',
    };
  }

  factory DeviceToolContent.fromJson(Map<String, dynamic> json) {
    final type = json['type']?.toString();
    if (type == 'image') {
      return DeviceToolContent.image(
        data: json['data']?.toString() ?? '',
        mimeType: json['mimeType']?.toString() ?? 'image/jpeg',
      );
    }
    return DeviceToolContent.text(json['text']?.toString() ?? '');
  }
}

class DeviceToolError {
  const DeviceToolError({
    required this.code,
    required this.message,
  });

  final DeviceErrorCode code;
  final String message;

  Map<String, dynamic> toJson() => {
        'code': code.wire,
        'message': message,
      };

  factory DeviceToolError.fromJson(Map<String, dynamic> json) {
    return DeviceToolError(
      code:
          DeviceErrorCode.parse(json['code']) ?? DeviceErrorCode.executionFailed,
      message: json['message']?.toString() ?? '',
    );
  }
}

class DeviceToolResult {
  const DeviceToolResult({
    this.requestId,
    required this.ok,
    this.content = const [],
    this.meta,
    this.error,
  });

  factory DeviceToolResult.ok({
    List<DeviceToolContent> content = const [],
    Map<String, dynamic>? meta,
    String? requestId,
  }) =>
      DeviceToolResult(
        requestId: requestId,
        ok: true,
        content: content,
        meta: meta,
      );

  factory DeviceToolResult.text(
    String text, {
    Map<String, dynamic>? meta,
    String? requestId,
  }) =>
      DeviceToolResult(
        requestId: requestId,
        ok: true,
        content: [DeviceToolContent.text(text)],
        meta: meta,
      );

  factory DeviceToolResult.error(
    DeviceErrorCode code,
    String message, {
    Map<String, dynamic>? meta,
    String? requestId,
  }) =>
      DeviceToolResult(
        requestId: requestId,
        ok: false,
        content: const [],
        meta: meta,
        error: DeviceToolError(code: code, message: message),
      );

  final String? requestId;
  final bool ok;
  final List<DeviceToolContent> content;
  final Map<String, dynamic>? meta;
  final DeviceToolError? error;

  DeviceToolResult withRequestId(String requestId) => DeviceToolResult(
        requestId: requestId,
        ok: ok,
        content: content,
        meta: meta,
        error: error,
      );

  Map<String, dynamic> toJson() => {
        if (requestId != null && requestId!.isNotEmpty) 'requestId': requestId,
        'ok': ok,
        'content': content.map((c) => c.toJson()).toList(),
        if (meta != null) 'meta': meta,
        if (!ok && error != null) 'error': error!.toJson(),
      };

  factory DeviceToolResult.fromJson(Map<String, dynamic> json) {
    final rawContent = json['content'] as List?;
    final rawMeta = json['meta'];
    final rawError = json['error'];
    return DeviceToolResult(
      requestId: json['requestId']?.toString(),
      ok: json['ok'] as bool? ?? false,
      content: rawContent == null
          ? const []
          : rawContent
              .whereType<Map>()
              .map(
                (e) => DeviceToolContent.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList(),
      meta: rawMeta is Map ? Map<String, dynamic>.from(rawMeta) : null,
      error: rawError is Map
          ? DeviceToolError.fromJson(Map<String, dynamic>.from(rawError))
          : null,
    );
  }
}

/// Static builders for every client -> server WebSocket message.
abstract final class DeviceMessages {
  static Map<String, dynamic> register({
    required String deviceId,
    required String name,
    required DevicePlatform platform,
    required Map<DeviceCapability, bool> capabilities,
    required List<DeviceToolDescriptor> tools,
    required ApprovalMode approvalMode,
    int protocolVersion = kDeviceProtocolVersion,
  }) =>
      {
        'type': 'device_register',
        'protocolVersion': protocolVersion,
        'deviceId': deviceId,
        'name': name,
        'platform': platform.wire,
        'capabilities': {
          for (final entry in capabilities.entries) entry.key.wire: entry.value,
        },
        'tools': tools.map((t) => t.toJson()).toList(),
        'approvalMode': approvalMode.wire,
      };

  static Map<String, dynamic> unregister({
    required String deviceId,
  }) =>
      {
        'type': 'device_unregister',
        'deviceId': deviceId,
      };

  static Map<String, dynamic> attach({
    required String deviceId,
    required String conversationId,
  }) =>
      {
        'type': 'device_attach',
        'deviceId': deviceId,
        'conversationId': conversationId,
      };

  static Map<String, dynamic> detach({
    required String deviceId,
    required String conversationId,
  }) =>
      {
        'type': 'device_detach',
        'deviceId': deviceId,
        'conversationId': conversationId,
      };

  static Map<String, dynamic> toolOutput({
    required String requestId,
    required String stream,
    required String chunk,
  }) =>
      {
        'type': 'device_tool_output',
        'requestId': requestId,
        'stream': stream,
        'chunk': chunk,
      };

  static Map<String, dynamic> toolApprovalWait({
    required String requestId,
  }) =>
      {
        'type': 'device_tool_approval_wait',
        'requestId': requestId,
      };

  static Map<String, dynamic> toolApprovalResume({
    required String requestId,
  }) =>
      {
        'type': 'device_tool_approval_resume',
        'requestId': requestId,
      };

  static Map<String, dynamic> toolResult({
    required String requestId,
    required DeviceToolResult result,
  }) {
    final map = result.withRequestId(requestId).toJson();
    map['type'] = 'device_tool_result';
    return map;
  }
}

/// Canonical tool descriptors keyed by tool name.
const Map<String, DeviceToolDescriptor> kDeviceToolCatalogue = {
  'device_info': DeviceToolDescriptor(
    name: 'device_info',
    description:
        'Return OS, version, architecture, hostname, screen size(s), working directory, shell, and available tools.',
    capability: DeviceCapability.info,
    risk: DeviceToolRisk.read,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
      'additionalProperties': false,
    },
  ),
  'shell_exec': DeviceToolDescriptor(
    name: 'shell_exec',
    description: 'Execute a shell command on the device and stream output.',
    capability: DeviceCapability.shell,
    risk: DeviceToolRisk.dangerous,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'command': <String, dynamic>{
          'type': 'string',
          'description': 'Shell command to execute.',
        },
        'cwd': <String, dynamic>{
          'type': 'string',
          'description': 'Optional working directory.',
        },
        'timeoutMs': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'description': 'Optional timeout in milliseconds.',
        },
        'env': <String, dynamic>{
          'type': 'object',
          'additionalProperties': <String, dynamic>{'type': 'string'},
          'description': 'Optional environment variables.',
        },
      },
      'required': <String>['command'],
      'additionalProperties': false,
    },
  ),
  'fs_list': DeviceToolDescriptor(
    name: 'fs_list',
    description: 'List files and directories at the given path.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.read,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
        'depth': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'default': 1,
        },
      },
      'required': <String>['path'],
      'additionalProperties': false,
    },
  ),
  'fs_read': DeviceToolDescriptor(
    name: 'fs_read',
    description: 'Read a file as UTF-8 text or base64.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.read,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
        'offset': <String, dynamic>{'type': 'integer', 'minimum': 0},
        'length': <String, dynamic>{'type': 'integer', 'minimum': 1},
        'encoding': <String, dynamic>{
          'type': 'string',
          'enum': <String>['utf8', 'base64'],
          'default': 'utf8',
        },
      },
      'required': <String>['path'],
      'additionalProperties': false,
    },
  ),
  'fs_write': DeviceToolDescriptor(
    name: 'fs_write',
    description: 'Write UTF-8 text or base64 content to a file.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
        'content': <String, dynamic>{'type': 'string'},
        'encoding': <String, dynamic>{
          'type': 'string',
          'enum': <String>['utf8', 'base64'],
          'default': 'utf8',
        },
        'append': <String, dynamic>{'type': 'boolean', 'default': false},
        'mkdirs': <String, dynamic>{'type': 'boolean', 'default': true},
      },
      'required': <String>['path', 'content'],
      'additionalProperties': false,
    },
  ),
  'fs_delete': DeviceToolDescriptor(
    name: 'fs_delete',
    description: 'Delete a file or directory.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.dangerous,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
        'recursive': <String, dynamic>{'type': 'boolean', 'default': false},
      },
      'required': <String>['path'],
      'additionalProperties': false,
    },
  ),
  'fs_download': DeviceToolDescriptor(
    name: 'fs_download',
    description: 'Download an HTTP(S) URL to a local path.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'url': <String, dynamic>{'type': 'string'},
        'path': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['url', 'path'],
      'additionalProperties': false,
    },
  ),
  'fs_transfer_download': DeviceToolDescriptor(
    name: 'fs_transfer_download',
    description:
        'Download a file or tar archive from the Ensemble server transfer endpoint to a local path.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'url': <String, dynamic>{'type': 'string'},
        'path': <String, dynamic>{'type': 'string'},
        'kind': <String, dynamic>{
          'type': 'string',
          'enum': <String>['file', 'tar'],
        },
        'overwrite': <String, dynamic>{'type': 'boolean'},
        'maxBytes': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
        },
      },
      'required': <String>['url', 'path', 'kind', 'overwrite', 'maxBytes'],
      'additionalProperties': false,
    },
  ),
  'fs_transfer_upload': DeviceToolDescriptor(
    name: 'fs_transfer_upload',
    description:
        'Upload a local file or directory (as a tar archive) to the Ensemble server transfer endpoint.',
    capability: DeviceCapability.files,
    risk: DeviceToolRisk.read,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'url': <String, dynamic>{'type': 'string'},
        'path': <String, dynamic>{'type': 'string'},
        'maxBytes': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
        },
      },
      'required': <String>['url', 'path', 'maxBytes'],
      'additionalProperties': false,
    },
  ),
  'screen_capture': DeviceToolDescriptor(
    name: 'screen_capture',
    description: 'Capture a screenshot (JPEG) of a display.',
    capability: DeviceCapability.screen,
    risk: DeviceToolRisk.read,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'display': <String, dynamic>{
          'type': 'integer',
          'minimum': 0,
          'default': 0,
        },
        'maxWidth': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'default': 1600,
        },
      },
      'additionalProperties': false,
    },
  ),
  'input_click': DeviceToolDescriptor(
    name: 'input_click',
    description: 'Click at coordinates in the most recent screen_capture space.',
    capability: DeviceCapability.input,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'x': <String, dynamic>{'type': 'number'},
        'y': <String, dynamic>{'type': 'number'},
        'button': <String, dynamic>{
          'type': 'string',
          'enum': <String>['left', 'right', 'middle'],
          'default': 'left',
        },
        'count': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'default': 1,
        },
      },
      'required': <String>['x', 'y'],
      'additionalProperties': false,
    },
  ),
  'input_type': DeviceToolDescriptor(
    name: 'input_type',
    description: 'Type text using keyboard input.',
    capability: DeviceCapability.input,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'text': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['text'],
      'additionalProperties': false,
    },
  ),
  'input_key': DeviceToolDescriptor(
    name: 'input_key',
    description:
        'Send a key or key chord (e.g. "ctrl+s", "enter", or Android "back"|"home"|"recents").',
    capability: DeviceCapability.input,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'keys': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['keys'],
      'additionalProperties': false,
    },
  ),
  'input_scroll': DeviceToolDescriptor(
    name: 'input_scroll',
    description: 'Scroll at coordinates in the most recent screen_capture space.',
    capability: DeviceCapability.input,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'x': <String, dynamic>{'type': 'number'},
        'y': <String, dynamic>{'type': 'number'},
        'dx': <String, dynamic>{'type': 'number'},
        'dy': <String, dynamic>{'type': 'number'},
      },
      'required': <String>['x', 'y', 'dx', 'dy'],
      'additionalProperties': false,
    },
  ),
  'input_drag': DeviceToolDescriptor(
    name: 'input_drag',
    description:
        'Drag between two points in the most recent screen_capture space.',
    capability: DeviceCapability.input,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'x1': <String, dynamic>{'type': 'number'},
        'y1': <String, dynamic>{'type': 'number'},
        'x2': <String, dynamic>{'type': 'number'},
        'y2': <String, dynamic>{'type': 'number'},
        'durationMs': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'default': 300,
        },
      },
      'required': <String>['x1', 'y1', 'x2', 'y2'],
      'additionalProperties': false,
    },
  ),
  'ui_tree': DeviceToolDescriptor(
    name: 'ui_tree',
    description: 'Inspect the accessibility UI node hierarchy.',
    capability: DeviceCapability.uiTree,
    risk: DeviceToolRisk.read,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'maxDepth': <String, dynamic>{
          'type': 'integer',
          'minimum': 1,
          'default': 25,
        },
        'packageName': <String, dynamic>{'type': 'string'},
      },
      'additionalProperties': false,
    },
  ),
  'ui_action': DeviceToolDescriptor(
    name: 'ui_action',
    description: 'Perform an accessibility action on a UI node.',
    capability: DeviceCapability.uiTree,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'nodeId': <String, dynamic>{'type': 'string'},
        'action': <String, dynamic>{
          'type': 'string',
          'enum': <String>[
            'click',
            'long_click',
            'set_text',
            'scroll_forward',
            'scroll_backward',
            'focus',
          ],
        },
        'text': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['nodeId', 'action'],
      'additionalProperties': false,
    },
  ),
  'app_launch': DeviceToolDescriptor(
    name: 'app_launch',
    description:
        'Launch an application or URL (Android package name/URL; desktop executable/command/URL).',
    capability: DeviceCapability.apps,
    risk: DeviceToolRisk.write,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'target': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['target'],
      'additionalProperties': false,
    },
  ),
  'app_install': DeviceToolDescriptor(
    name: 'app_install',
    description: 'Install an application package (Android APK path).',
    capability: DeviceCapability.apps,
    risk: DeviceToolRisk.dangerous,
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['path'],
      'additionalProperties': false,
    },
  ),
};
