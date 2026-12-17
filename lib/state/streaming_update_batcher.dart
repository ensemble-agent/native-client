import 'package:flutter/scheduler.dart';
import '../models/ensemble_types.dart';

/// Queues high-frequency streaming WebSocket events (`turn_delta`,
/// `tool_call_update`, `acp_trace`) and applies them in a single coalesced
/// batch at most once per frame, updating only the affected message by index.
class StreamingUpdateBatcher {
  StreamingUpdateBatcher({
    void Function(void Function() callback)? scheduleFrame,
  }) : _scheduleFrame = scheduleFrame ?? _defaultScheduleFrame;

  final void Function(void Function() callback) _scheduleFrame;
  final List<_PendingStreamOp> _ops = [];
  bool _scheduled = false;
  void Function()? _onFlush;

  bool get hasPending => _ops.isNotEmpty;

  static void _defaultScheduleFrame(void Function() callback) {
    SchedulerBinding.instance.scheduleFrameCallback((_) => callback());
  }

  void enqueueTextDelta({
    required String messageId,
    required String deltaType,
    required String delta,
    required void Function() onFlush,
  }) {
    if (delta.isEmpty || messageId.isEmpty) return;
    _onFlush = onFlush;
    final normalizedType = deltaType == 'thought' ? 'thought' : 'text';
    if (_ops.isNotEmpty) {
      final last = _ops.last;
      if (last is _PendingDeltaOp &&
          last.messageId == messageId &&
          last.blockType == normalizedType) {
        last.buffer.write(delta);
        _ensureScheduled();
        return;
      }
    }
    _ops.add(_PendingDeltaOp(
      messageId: messageId,
      blockType: normalizedType,
      initialText: delta,
    ));
    _ensureScheduled();
  }

  void enqueueToolCallUpdate({
    required String messageId,
    required ToolCallItem toolCall,
    required void Function() onFlush,
  }) {
    if (messageId.isEmpty) return;
    _onFlush = onFlush;
    // Coalesce repeated updates to the same toolCallId in this frame.
    for (var i = _ops.length - 1; i >= 0; i--) {
      final op = _ops[i];
      if (op is _PendingToolCallOp &&
          op.messageId == messageId &&
          op.toolCall.toolCallId == toolCall.toolCallId) {
        op.toolCall = toolCall;
        _ensureScheduled();
        return;
      }
    }
    _ops.add(_PendingToolCallOp(messageId: messageId, toolCall: toolCall));
    _ensureScheduled();
  }

  void enqueueTraceEntry({
    required String messageId,
    required AcpTraceEntry entry,
    required void Function() onFlush,
  }) {
    if (messageId.isEmpty) return;
    _onFlush = onFlush;
    if (_ops.isNotEmpty) {
      final last = _ops.last;
      if (last is _PendingTraceOp && last.messageId == messageId) {
        last.entries.add(entry);
        _ensureScheduled();
        return;
      }
    }
    _ops.add(_PendingTraceOp(messageId: messageId, initialEntry: entry));
    _ensureScheduled();
  }

  void _ensureScheduled() {
    if (_scheduled) return;
    _scheduled = true;
    _scheduleFrame(() {
      _scheduled = false;
      _onFlush?.call();
    });
  }

  void clear() {
    _ops.clear();
    _scheduled = false;
  }

  /// Applies all queued operations to [messages], returning a new list only if
  /// at least one message was updated (updating affected messages in place).
  List<ChatMessage>? applyTo(List<ChatMessage> messages) {
    if (_ops.isEmpty) return null;
    final ops = List<_PendingStreamOp>.of(_ops);
    _ops.clear();
    _scheduled = false;

    if (messages.isEmpty) return null;

    // Group ops by messageId while preserving op order per message.
    final opsByMessage = <String, List<_PendingStreamOp>>{};
    for (final op in ops) {
      (opsByMessage[op.messageId] ??= []).add(op);
    }

    List<ChatMessage>? nextMessages;
    for (final entry in opsByMessage.entries) {
      final targetId = entry.key;
      final currentList = nextMessages ?? messages;
      var idx = -1;
      if (currentList.isNotEmpty && currentList.last.id == targetId) {
        idx = currentList.length - 1;
      } else {
        idx = currentList.indexWhere((m) => m.id == targetId);
      }
      if (idx < 0) continue;

      final updated = _applyOpsToMessage(currentList[idx], entry.value);
      nextMessages ??= List<ChatMessage>.of(messages);
      nextMessages[idx] = updated;
    }

    return nextMessages;
  }

  ChatMessage _applyOpsToMessage(
    ChatMessage message,
    List<_PendingStreamOp> ops,
  ) {
    var content = message.content;
    var thought = message.thought;
    List<MessageBlock>? blocks;
    List<ToolCallItem>? toolCalls;
    List<AcpTraceEntry>? trace;
    var seq = 0;

    for (final op in ops) {
      if (op is _PendingDeltaOp) {
        final delta = op.buffer.toString();
        if (delta.isEmpty) continue;
        blocks ??= List<MessageBlock>.of(message.blocks);
        if (blocks.isNotEmpty && blocks.last.type == op.blockType) {
          blocks[blocks.length - 1] =
              blocks.last.copyWith(text: blocks.last.text + delta);
        } else {
          blocks.add(MessageBlock(
            id: 'blk_${DateTime.now().microsecondsSinceEpoch}_${seq++}',
            type: op.blockType,
            text: delta,
          ));
        }
        if (op.blockType == 'thought') {
          thought = (thought ?? '') + delta;
        } else {
          content = content + delta;
        }
      } else if (op is _PendingToolCallOp) {
        toolCalls ??= List<ToolCallItem>.of(message.toolCalls);
        final tc = op.toolCall;
        final tcIdx = toolCalls.indexWhere((t) => t.toolCallId == tc.toolCallId);
        if (tcIdx >= 0) {
          toolCalls[tcIdx] = tc;
        } else {
          toolCalls.add(tc);
        }
        blocks ??= List<MessageBlock>.of(message.blocks);
        final hasBlock = blocks.any(
          (b) => b.type == 'tool_call' && b.toolCallId == tc.toolCallId,
        );
        if (!hasBlock) {
          blocks.add(MessageBlock(
            id: 'blk_tc_${tc.toolCallId}',
            type: 'tool_call',
            toolCallId: tc.toolCallId,
          ));
        }
      } else if (op is _PendingTraceOp) {
        trace ??= List<AcpTraceEntry>.of(message.trace);
        trace.addAll(op.entries);
      }
    }

    return message.copyWith(
      content: content,
      thought: thought,
      blocks: blocks,
      toolCalls: toolCalls,
      trace: trace,
    );
  }
}

sealed class _PendingStreamOp {
  _PendingStreamOp(this.messageId);
  final String messageId;
}

class _PendingDeltaOp extends _PendingStreamOp {
  _PendingDeltaOp({
    required String messageId,
    required this.blockType,
    required String initialText,
  })  : buffer = StringBuffer(initialText),
        super(messageId);

  final String blockType;
  final StringBuffer buffer;
}

class _PendingToolCallOp extends _PendingStreamOp {
  _PendingToolCallOp({
    required String messageId,
    required this.toolCall,
  }) : super(messageId);

  ToolCallItem toolCall;
}

class _PendingTraceOp extends _PendingStreamOp {
  _PendingTraceOp({
    required String messageId,
    required AcpTraceEntry initialEntry,
  })  : entries = [initialEntry],
        super(messageId);

  final List<AcpTraceEntry> entries;
}
