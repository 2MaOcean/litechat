import 'package:flutter/material.dart';
import 'package:provider/provider.dart' hide Provider;

import '../models.dart';
import '../state.dart';
import 'common.dart';
import 'sync_page.dart';
import 'workspace_page.dart';

class DrawerContent extends StatefulWidget {
  const DrawerContent({
    super.key,
    required this.onSelect,
    required this.onOpenSettings,
  });

  final void Function(String id) onSelect;
  final VoidCallback onOpenSettings;

  @override
  State<DrawerContent> createState() => _DrawerContentState();
}

class _DrawerContentState extends State<DrawerContent> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final theme = Theme.of(context);
    final convs = _query.trim().isEmpty
        ? controller.conversations
        : controller
              .searchConversations(_query)
              .map((e) => e.conversation)
              .toList();
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        theme.colorScheme.primary,
                        theme.colorScheme.tertiary,
                      ],
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.chat_bubble_rounded,
                    color: Colors.white,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'LiteChat',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '设置',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: widget.onOpenSettings,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () {
                  final conv = controller.createConversation();
                  widget.onSelect(conv.id);
                },
                icon: const Icon(Icons.add_rounded, size: 20),
                label: const Text('新对话'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: SizedBox(
              height: 38,
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: '搜索对话标题或内容',
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 34,
                    minHeight: 30,
                  ),
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.5),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '对话',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Expanded(
            child: convs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '还没有对话\n点击上方「新对话」开始',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                    itemCount: convs.length,
                    itemBuilder: (context, index) {
                      final conv = convs[index];
                      return _ConversationTile(
                        conversation: conv,
                        selected: controller.activeConversationId == conv.id,
                        onTap: () => widget.onSelect(conv.id),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const _SyncEntryPage(),
                        ),
                      );
                    },
                    icon: const Icon(Icons.sync_rounded, size: 18),
                    label: const Text('同步与数据'),
                  ),
                ),
                IconButton(
                  tooltip: '工作区文件',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.folder_copy_outlined, size: 20),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const WorkspacePage(),
                      ),
                    );
                  },
                ),
                if (controller.generating)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    required this.conversation,
    required this.selected,
    required this.onTap,
  });
  final Conversation conversation;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final theme = Theme.of(context);
    final generating = controller.isGenerating(conversation.id);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected
            ? theme.colorScheme.primaryContainer.withValues(alpha: 0.65)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 4, 9),
            child: Row(
              children: [
                if (conversation.pinned)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(
                      Icons.push_pin_rounded,
                      size: 13,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        conversation.title.isEmpty
                            ? '新对话'
                            : conversation.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (generating)
                            Padding(
                              padding: const EdgeInsets.only(right: 5),
                              child: SizedBox(
                                width: 10,
                                height: 10,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                ),
                              ),
                            ),
                          Flexible(
                            child: Text(
                              '${conversation.messages.length} 条 · ${_relativeTime(conversation.updatedAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: selected
                                    ? theme.colorScheme.onPrimaryContainer
                                          .withValues(alpha: 0.75)
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  icon: const Icon(Icons.more_horiz_rounded),
                  onPressed: () => _showConversationMenu(context, conversation),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _relativeTime(int ms) {
    final diff = DateTime.now().millisecondsSinceEpoch - ms;
    if (diff < 60 * 1000) return '刚刚';
    if (diff < 3600 * 1000) return '${diff ~/ 60000} 分钟前';
    if (diff < 86400 * 1000) return '${diff ~/ 3600000} 小时前';
    if (diff < 7 * 86400 * 1000) return '${diff ~/ 86400000} 天前';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.month}/${d.day}';
  }

  Future<void> _showConversationMenu(
    BuildContext context,
    Conversation conversation,
  ) async {
    final controller = context.read<ChatController>();
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                conversation.pinned
                    ? Icons.push_pin_outlined
                    : Icons.push_pin_rounded,
              ),
              title: Text(conversation.pinned ? '取消置顶' : '置顶'),
              onTap: () => Navigator.pop(ctx, 'pin'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: const Text('重命名'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.copy_all_rounded),
              title: const Text('复制对话'),
              subtitle: const Text('包含所有消息和分支，生成一条新对话'),
              onTap: () => Navigator.pop(ctx, 'duplicate'),
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('清空消息'),
              onTap: () => Navigator.pop(ctx, 'clear'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Colors.red),
              title: const Text('删除对话', style: TextStyle(color: Colors.red)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'pin':
        await controller.togglePin(conversation);
        break;
      case 'rename':
        final name = await textInputDialog(
          context,
          title: '重命名对话',
          initial: conversation.title,
          confirmText: '保存',
        );
        if (name != null) await controller.renameConversation(conversation, name);
        break;
      case 'duplicate':
        final copy = await controller.duplicateConversation(conversation);
        if (copy != null && context.mounted) {
          showToast(context, '已创建副本「${copy.title}」');
        }
        break;
      case 'clear':
        if (await confirmDialog(
          context,
          title: '清空消息',
          message: '确定清空这个对话中的全部消息吗？此操作会在同步时同步到其他设备。',
          confirmText: '清空',
          destructive: true,
        )) {
          await controller.clearConversation(conversation);
        }
        break;
      case 'delete':
        if (await confirmDialog(
          context,
          title: '删除对话',
          message: '确定删除「${conversation.title}」吗？它的所有分支消息都会被删除，并同步到其他设备。',
          confirmText: '删除',
          destructive: true,
        )) {
          await controller.deleteConversation(conversation);
        }
        break;
    }
  }
}

/// 抽屉底部「同步与数据」入口，实际内容复用设置页。
class _SyncEntryPage extends StatelessWidget {
  const _SyncEntryPage();
  @override
  Widget build(BuildContext context) {
    return const _SettingsRedirectPage();
  }
}

class _SettingsRedirectPage extends StatelessWidget {
  const _SettingsRedirectPage();
  @override
  Widget build(BuildContext context) {
    return const SettingsSyncPage();
  }
}
