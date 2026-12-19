import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../state.dart';
import 'common.dart';

class MemoryPage extends StatefulWidget {
  const MemoryPage({super.key});

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final all = [...controller.data.memories]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final items = _query.isEmpty
        ? all
        : all
              .where(
                (m) =>
                    m.content.toLowerCase().contains(_query.toLowerCase()) ||
                    m.tags.any(
                      (t) => t.toLowerCase().contains(_query.toLowerCase()),
                    ),
              )
              .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('长期记忆'),
        actions: [
          IconButton(
            tooltip: '添加记忆',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _edit(context, controller, null),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              decoration: const InputDecoration(
                hintText: '搜索记忆…',
                prefixIcon: Icon(Icons.search_rounded),
              ),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '共 ${controller.data.memories.length} 条，保存在 memory.json；对话中模型可以通过记忆工具增删改，开关在对话设置里。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Expanded(
            child: items.isEmpty
                ? EmptyState(
                    icon: Icons.memory_rounded,
                    title: controller.data.memories.isEmpty
                        ? '还没有记忆'
                        : '没有匹配的记忆',
                    subtitle: controller.data.memories.isEmpty
                        ? '在对话中让模型记住你的偏好，或手动添加一条'
                        : '换个关键词试试',
                    action: controller.data.memories.isEmpty
                        ? FilledButton.icon(
                            onPressed: () => _edit(context, controller, null),
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('添加记忆'),
                          )
                        : null,
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    itemCount: items.length,
                    itemBuilder: (context, i) => _MemoryCard(
                      item: items[i],
                      onEdit: () => _edit(context, controller, items[i]),
                      onDelete: () => _delete(context, controller, items[i]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    ChatController controller,
    MemoryItem? item,
  ) async {
    final text = await textInputDialog(
      context,
      title: item == null ? '添加记忆' : '编辑记忆',
      initial: item?.content ?? '',
      maxLines: 6,
      requiredField: true,
      hint: '要长期记住的内容…',
    );
    if (text == null || text.trim().isEmpty) return;
    final memory = item?.clone() ?? MemoryItem(id: newId(), content: '');
    final existed = controller.data.memories.any((m) => m.id == memory.id);
    memory.content = text.trim();
    if (!existed) memory.createdAt = nowMs();
    await controller.saveMemoryItem(memory);
    if (context.mounted) showToast(context, '已保存');
  }

  Future<void> _delete(
    BuildContext context,
    ChatController controller,
    MemoryItem item,
  ) async {
    final ok = await confirmDialog(
      context,
      title: '删除记忆',
      message: '确定删除这条记忆吗？删除会同步到其他设备。',
      confirmText: '删除',
      destructive: true,
    );
    if (ok) await controller.deleteMemoryItem(item);
  }
}

class _MemoryCard extends StatelessWidget {
  const _MemoryCard({required this.item, required this.onEdit, required this.onDelete});
  final MemoryItem item;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.content, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  children: [
                    for (final t in item.tags) Pill('#$t'),
                    Text(
                      _formatTime(item.updatedAt),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (v) => v == 'edit' ? onEdit() : onDelete(),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('编辑')),
              PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ],
      ),
    );
  }

  String _formatTime(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }
}
