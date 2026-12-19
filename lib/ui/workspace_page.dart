import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data.dart';
import '../models.dart';
import '../state.dart';
import 'common.dart';

class WorkspacePage extends StatelessWidget {
  const WorkspacePage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final files = [...controller.data.files]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return Scaffold(
      appBar: AppBar(
        title: const Text('工作区文件'),
        actions: [
          IconButton(
            tooltip: '新建文件',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _edit(context, controller, null),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '模型在对话中可以用简单的文件工具读出 / 写入这里的文本文件（files.json）。这些文件随对话一起加密同步。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Expanded(
            child: files.isEmpty
                ? EmptyState(
                    icon: Icons.folder_open_rounded,
                    title: '工作区是空的',
                    subtitle: '让模型帮你记笔记、写草稿，或手动新建一个文件',
                    action: FilledButton.icon(
                      onPressed: () => _edit(context, controller, null),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('新建文件'),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    itemCount: files.length,
                    itemBuilder: (context, i) => _FileCard(
                      file: files[i],
                      onTap: () => _edit(context, controller, files[i]),
                      onDelete: () => _delete(context, controller, files[i]),
                      onExport: () => _export(context, files[i]),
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
    WorkspaceFile? file,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => FileEditPage(file: file)),
    );
  }

  Future<void> _delete(
    BuildContext context,
    ChatController controller,
    WorkspaceFile file,
  ) async {
    final ok = await confirmDialog(
      context,
      title: '删除文件',
      message: '确定删除工作区文件「${file.path}」吗？',
      confirmText: '删除',
      destructive: true,
    );
    if (ok) await controller.deleteWorkspaceFile(file);
  }

  Future<void> _export(
    BuildContext context,
    WorkspaceFile file,
  ) async {
    final safeName = file.path.replaceAll('/', '_');
    try {
      final uri = await FilePicker.saveFile(
        fileName: safeName,
        bytes: Uint8List.fromList(utf8.encode(file.content)),
        mimeType: 'text/plain',
      );
      if (uri != null && context.mounted) {
        showToast(context, '已导出 $safeName');
      }
    } catch (e) {
      if (context.mounted) showToast(context, '导出失败：$e', error: true);
    }
  }
}

class _FileCard extends StatelessWidget {
  const _FileCard({
    required this.file,
    required this.onTap,
    required this.onDelete,
    required this.onExport,
  });
  final WorkspaceFile file;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = file.content.replaceAll('\n', ' ');
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.description_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.path,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (preview.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '${file.content.length} 字符',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'edit') onTap();
                  if (v == 'delete') onDelete();
                  if (v == 'export') onExport();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'export', child: Text('导出')),
                  PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class FileEditPage extends StatefulWidget {
  const FileEditPage({super.key, this.file});
  final WorkspaceFile? file;

  @override
  State<FileEditPage> createState() => _FileEditPageState();
}

class _FileEditPageState extends State<FileEditPage> {
  late final TextEditingController _path;
  late final TextEditingController _content;

  @override
  void initState() {
    super.initState();
    _path = TextEditingController(text: widget.file?.path ?? '');
    _content = TextEditingController(text: widget.file?.content ?? '');
  }

  @override
  void dispose() {
    _path.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final path = AppData.normalizePath(_path.text);
    if (path.isEmpty) {
      showToast(context, '请填写文件名', error: true);
      return;
    }
    if (_content.text.length > 200 * 1024) {
      showToast(context, '文件过大（上限 200KB）', error: true);
      return;
    }
    final controller = context.read<ChatController>();
    final existing = controller.data.fileByPath(path);
    if (widget.file != null && existing != null && existing.path != widget.file!.path) {
      if (existing.updatedAt > widget.file!.updatedAt) {
        final ok = await confirmDialog(
          context,
          title: '文件已存在',
          message: '「$path」当前内容更新，是否用当前编辑内容覆盖？',
          confirmText: '覆盖',
          destructive: true,
        );
        if (!ok) return;
      }
    }
    final file = widget.file?.clone() ?? WorkspaceFile(path: path, content: '');
    if (widget.file != null && widget.file!.path != path) {
      controller.data.files.removeWhere((f) => f.path == widget.file!.path);
    }
    file.path = path;
    file.content = _content.text;
    await controller.saveWorkspaceFile(file);
    if (mounted) {
      showToast(context, '已保存');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.file == null ? '新建文件' : '编辑文件'),
        actions: [
          TextButton(onPressed: _save, child: const Text('保存')),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          children: [
            TextField(
              controller: _path,
              decoration: const InputDecoration(
                labelText: '路径',
                hintText: 'notes/todo.md',
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: TextField(
                controller: _content,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5, height: 1.5),
                decoration: const InputDecoration(
                  hintText: '文件内容…',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
