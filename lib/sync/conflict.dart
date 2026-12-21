/// 同步冲突：同一对话在两台设备上都有新改动。
enum SyncConflictChoice {
  /// 用本地覆盖远程。
  useLocal,

  /// 用远程覆盖本地。
  useRemote,

  /// 两边都保留：把远程版本另存为一条新对话（“远程分支”），本地版本保持不变。
  fork,
}

class ConversationConflict {
  ConversationConflict({
    required this.conversationId,
    required this.title,
    required this.localUpdatedAt,
    required this.remoteUpdatedAt,
    required this.localPreview,
    required this.remotePreview,
    required this.localMessageCount,
    required this.remoteMessageCount,
    required this.localHash,
    required this.remoteHash,
  });

  final String conversationId;
  final String title;
  final int localUpdatedAt;
  final int remoteUpdatedAt;
  final String localPreview;
  final String remotePreview;
  final int localMessageCount;
  final int remoteMessageCount;

  /// 对话完整内容的哈希，用于判断“真的不同”而不是时间戳抖动。
  final String localHash;
  final String remoteHash;
}

/// 同步时发现需要用户决定的冲突。resolve 用用户选择继续完成同步。
class SyncConflictException implements Exception {
  SyncConflictException(this.conflicts, this.resolve, {this.isLan = false});

  final List<ConversationConflict> conflicts;

  /// 是否来自局域网同步（解决方式不同：走 resolve 推回主机）。
  final bool isLan;

  /// 传入“对话 id → 选择”，继续完成同步并返回结果。
  final Future<Object?> Function(Map<String, SyncConflictChoice> choices) resolve;

  @override
  String toString() =>
      '有 ${conflicts.length} 个对话在本地和云端同时被修改，需要选择保留哪一边';
}
