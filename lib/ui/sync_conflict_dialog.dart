import 'package:flutter/material.dart';

import '../sync/conflict.dart';
import '../state.dart';

/// 弹出冲突选择对话框：每个对话可选“用自己的覆盖远程”“用远程覆盖自己”或“创建分支”。
Future<void> showSyncConflictDialog(
  BuildContext context,
  ChatController controller,
  SyncConflictException conflict,
) async {
  final choices = <String, SyncConflictChoice>{
    for (final c in conflict.conflicts) c.conversationId: SyncConflictChoice.fork,
  };
  final applied = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: const Text('同步冲突'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '以下对话在两台设备上都有修改。请为每个对话选择保留方式；'
                  '选择“创建分支”会把远程版本另存为一条新对话，两边都保留。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final c in conflict.conflicts)
                        _ConflictCard(
                          conflict: c,
                          value: choices[c.conversationId]!,
                          onChanged: (v) => setState(
                            () => choices[c.conversationId] = v,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('稍后处理'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('应用并同步'),
            ),
          ],
        );
      },
    ),
  );
  if (applied != true) {
    // 稍后处理：清除待处理冲突，并让后台自动同步暂时不再反复弹窗；
    // 用户手动同步时仍会重新检测。
    controller.pendingSyncConflict = null;
    controller.suppressAutoConflictDialog = true;
    return;
  }
  if (!context.mounted) return;
  final result = await controller.resolveSyncConflicts(choices);
  if (!context.mounted) return;
  if (result != null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(result.describe())),
    );
  } else if (controller.lastSyncMessage != null) {
    // 局域网冲突解决后返回的是文字结果。
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(controller.lastSyncMessage!)),
    );
    controller.lastSyncMessage = null;
  } else if (controller.errorMessage != null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(controller.errorMessage!)),
    );
    controller.errorMessage = null;
  } else if (controller.pendingSyncConflict != null) {
    await showSyncConflictDialog(
      context,
      controller,
      controller.pendingSyncConflict!,
    );
  }
}

class _ConflictCard extends StatelessWidget {
  const _ConflictCard({
    required this.conflict,
    required this.value,
    required this.onChanged,
  });

  final ConversationConflict conflict;
  final SyncConflictChoice value;
  final ValueChanged<SyncConflictChoice> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              conflict.title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            _SideRow(
              label: '本地',
              count: conflict.localMessageCount,
              preview: conflict.localPreview,
            ),
            const SizedBox(height: 4),
            _SideRow(
              label: '云端',
              count: conflict.remoteMessageCount,
              preview: conflict.remotePreview,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 2,
              children: [
                ChoiceChip(
                  label: const Text('用自己的覆盖远程'),
                  selected: value == SyncConflictChoice.useLocal,
                  onSelected: (_) => onChanged(SyncConflictChoice.useLocal),
                ),
                ChoiceChip(
                  label: const Text('用远程覆盖自己'),
                  selected: value == SyncConflictChoice.useRemote,
                  onSelected: (_) => onChanged(SyncConflictChoice.useRemote),
                ),
                ChoiceChip(
                  label: const Text('创建分支'),
                  selected: value == SyncConflictChoice.fork,
                  onSelected: (_) => onChanged(SyncConflictChoice.fork),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SideRow extends StatelessWidget {
  const _SideRow({
    required this.label,
    required this.count,
    required this.preview,
  });
  final String label;
  final int count;
  final String preview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 36,
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            '$count 条消息 · $preview',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}
