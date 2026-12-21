import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../attachments.dart';
import '../data.dart';
import '../models.dart';
import '../state.dart';
import '../voice.dart';
import '../workspace_files.dart';
import 'common.dart';

/// 工作区：一个随同步包加密同步的小型文件空间。
///
/// - 文本文件（txt / log / 无扩展名 / md / json 等）可直接新建和编辑
/// - 图片、音频、视频、PDF 等二进制文件 ≤10MB 也可以上传，并和对话一起同步
/// - 模型可以通过文件工具读写文本文件；二进制文件可发送到对话给模型查看
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({super.key});

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  String _folder = '';
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final theme = Theme.of(context);
    final folders = controller.data.allFolderPaths();
    final allFiles = controller.data.files;
    final files = allFiles
        .where((f) {
          if (_folder.isEmpty) return true;
          return f.path.startsWith('$_folder/');
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final crumbs = _folder.isEmpty ? <String>[] : _folder.split('/');
    return Scaffold(
      appBar: AppBar(
        title: const Text('工作区'),
        actions: [
          PopupMenuButton<String>(
            tooltip: '添加',
            icon: const Icon(Icons.add_rounded),
            onSelected: (v) => _onAdd(v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'text', child: Text('新建文本文件')),
              PopupMenuItem(value: 'folder', child: Text('新建文件夹')),
              PopupMenuItem(value: 'upload', child: Text('上传文件（≤10MB）')),
              PopupMenuItem(value: 'photo', child: Text('拍照上传')),
              PopupMenuItem(value: 'video', child: Text('拍摄视频')),
              PopupMenuItem(value: 'record', child: Text('录音（保存到工作区）')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _Crumb(
                        label: '根目录',
                        onTap: () => setState(() => _folder = ''),
                      ),
                      for (var i = 0; i < crumbs.length; i++) ...[
                        const Icon(Icons.chevron_right_rounded, size: 16),
                        _Crumb(
                          label: crumbs[i],
                          onTap: () => setState(
                            () => _folder = crumbs.sublist(0, i + 1).join('/'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '共 ${allFiles.length} 个文件 · ${_formatBytes(allFiles.fold<int>(0, (s, f) => s + f.size))}。'
                '文本文件可供 AI 读写；≤10MB 的文件随同步包一起加密同步。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _buildList(context, controller, folders, files),
          ),
        ],
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    ChatController controller,
    List<String> allFolders,
    List<WorkspaceFile> files,
  ) {
    final listedFolders = _childFolders(allFolders)
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final listedFiles = files
        .where((f) => _parentPath(f.path) == _folder)
        .toList()
      ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    if (listedFolders.isEmpty && listedFiles.isEmpty) {
      return EmptyState(
        icon: Icons.folder_open_rounded,
        title: _folder.isEmpty ? '工作区是空的' : '这个文件夹是空的',
        subtitle: '点右上角「+」新建文本文件、上传文件，或拍照 / 录视频放入这里',
        action: FilledButton.icon(
          onPressed: () => _onAdd('upload'),
          icon: const Icon(Icons.upload_file_rounded),
          label: const Text('上传文件'),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
      children: [
        for (final dir in listedFolders)
          _FolderTile(
            path: dir,
            onTap: () => setState(() => _folder = dir),
            onRename: () => _renameFolder(controller, dir),
            onDelete: () => _deleteFolder(controller, dir),
          ),
        for (final file in listedFiles)
          _FileCard(
            file: file,
            onTap: () => _openFile(controller, file),
            onRename: () => _renameFile(controller, file),
            onDelete: () => _deleteFile(controller, file),
            onExport: () => _exportFile(file),
            onSend: () => _sendToConversation(file),
          ),
      ],
    );
  }

  List<String> _childFolders(List<String> folders) {
    return folders.where((f) {
      if (_folder.isEmpty) return !f.contains('/');
      if (!f.startsWith('$_folder/')) return false;
      return !f.substring(_folder.length + 1).contains('/');
    }).toList();
  }

  String _parentPath(String path) {
    final idx = path.lastIndexOf('/');
    return idx <= 0 ? '' : path.substring(0, idx);
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _onAdd(String action) async {
    switch (action) {
      case 'text':
        await _newTextFile();
      case 'folder':
        await _newFolder();
      case 'upload':
        await _uploadFile();
      case 'photo':
        await _captureMedia(photo: true);
      case 'video':
        await _captureMedia(photo: false);
      case 'record':
        await _recordAudio();
    }
  }

  String _targetPath(String name) {
    final clean = AppData.normalizePath(name);
    return _folder.isEmpty ? clean : '$_folder/$clean';
  }

  Future<void> _newTextFile() async {
    final name = await textInputDialog(
      context,
      title: '新建文本文件',
      description: '文件名可带扩展名（例如 notes/待办.md、app.log），也可以不写扩展名。',
      hint: 'todo.txt',
      requiredField: true,
      confirmText: '创建',
    );
    if (name == null || !mounted) return;
    final path = _targetPath(name);
    final controller = context.read<ChatController>();
    if (controller.data.fileByPath(path) != null) {
      if (!await confirmDialog(
        context,
        title: '文件已存在',
        message: '「$path」已存在，是否打开编辑？',
        confirmText: '打开',
      )) {
        return;
      }
      if (!mounted) return;
      final existing = controller.data.fileByPath(path);
      if (existing != null) await _openFile(controller, existing);
      return;
    }
    final file = WorkspaceFile(path: path, content: '', mime: 'text/plain');
    await controller.saveWorkspaceFile(file);
    if (!mounted) return;
    await _openFile(controller, controller.data.fileByPath(path) ?? file);
  }

  Future<void> _newFolder() async {
    final name = await textInputDialog(
      context,
      title: '新建文件夹',
      description: '可以输入多层路径，例如 notes/2026。',
      hint: '文件夹名',
      requiredField: true,
      confirmText: '创建',
    );
    if (name == null || !mounted) return;
    final path = _targetPath(name);
    if (path.isEmpty) return;
    final controller = context.read<ChatController>();
    if (controller.data.fileByPath(path) != null) {
      showToast(context, '已存在同名文件', error: true);
      return;
    }
    await controller.createWorkspaceFolder(path);
    if (mounted) showToast(context, '已创建文件夹 $path/');
  }

  Future<void> _uploadFile() async {
    final controller = context.read<ChatController>();
    try {
      final picked = await FilePicker.pickFiles(
        dialogTitle: '选择要放入工作区的文件（单个上限 10MB）',
      );
      if (picked.isEmpty || !mounted) return;
      setState(() => _busy = true);
      var added = 0;
      final skipped = <String>[];
      for (final f in picked) {
        try {
          final bytes = await f.readAsBytes();
          final path = _targetPath(f.name);
          final file = workspaceFileFromBytes(
            path: path,
            bytes: bytes,
            originalName: f.name,
          );
          await controller.saveWorkspaceFile(file);
          added++;
        } catch (e) {
          skipped.add('${f.name}: $e');
        }
      }
      if (!mounted) return;
      setState(() => _busy = false);
      if (added > 0) showToast(context, '已添加 $added 个文件');
      if (skipped.isNotEmpty) {
        showToast(context, skipped.join('\n'), error: true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showToast(context, '上传失败：$e', error: true);
      }
    }
  }

  Future<void> _captureMedia({required bool photo}) async {
    final controller = context.read<ChatController>();
    try {
      setState(() => _busy = true);
      // 直接从系统相机拍照 / 录像（image_picker），不是从相册选。
      final bytes = photo
          ? await _capturePhotoBytes()
          : await _captureVideoBytes();
      if (bytes == null || !mounted) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final ext = photo ? 'jpg' : 'mp4';
      final path = _targetPath(
        '现场${photo ? '照片' : '视频'}-${nowMs()}.$ext',
      );
      final file = workspaceFileFromBytes(
        path: path,
        bytes: bytes,
        originalName: '现场${photo ? '照片' : '视频'}.$ext',
      );
      await controller.saveWorkspaceFile(file);
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(context, '已保存到工作区：$path');
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showToast(context, '${photo ? '拍照' : '拍摄视频'}失败：$e', error: true);
      }
    }
  }

  Future<List<int>?> _capturePhotoBytes() async {
    final picker = ImagePicker();
    final x = await picker.pickImage(
      source: ImageSource.camera,
      imageQuality: 88,
      maxWidth: 2048,
      maxHeight: 2048,
    );
    if (x == null) return null;
    return x.readAsBytes();
  }

  Future<List<int>?> _captureVideoBytes() async {
    final picker = ImagePicker();
    final x = await picker.pickVideo(
      source: ImageSource.camera,
      maxDuration: const Duration(seconds: 15),
    );
    if (x == null) return null;
    return x.readAsBytes();
  }

  /// 现场录音并保存到工作区（WAV）。
  Future<void> _recordAudio() async {
    final controller = context.read<ChatController>();
    if (!await sharedVoice.hasMicrophone()) {
      if (mounted) showToast(context, '没有麦克风权限，请在系统设置中允许', error: true);
      return;
    }
    await sharedVoice.stopSpeaking();
    try {
      await sharedVoice.startRecording();
    } catch (e) {
      if (mounted) showToast(context, '录音失败：$e', error: true);
      return;
    }
    if (!mounted) return;
    // 用 ValueNotifier + 定时器实时刷新录音秒数。
    final elapsed = ValueNotifier<int>(0);
    final ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      elapsed.value = sharedVoice.recordSeconds;
    });
    bool? stop;
    try {
      stop = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('正在录音'),
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.fiber_manual_record, color: Colors.red),
              const SizedBox(width: 10),
              ValueListenableBuilder<int>(
                valueListenable: elapsed,
                builder: (_, value, __) => Text('已录制 $value 秒'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('停止并保存到工作区'),
            ),
          ],
        ),
      );
    } finally {
      ticker.cancel();
      elapsed.dispose();
    }
    final path = await sharedVoice.stopRecording(discard: stop != true);
    if (stop != true || path == null || !mounted) return;
    try {
      final bytes = await File(path).readAsBytes();
      final target = _targetPath('录音-${nowMs()}.wav');
      final file = workspaceFileFromBytes(
        path: target,
        bytes: bytes,
        mime: 'audio/wav',
        originalName: '录音.wav',
      );
      await controller.saveWorkspaceFile(file);
      if (mounted) showToast(context, '已保存录音到工作区：$target');
    } catch (e) {
      if (mounted) showToast(context, '保存录音失败：$e', error: true);
    }
  }

  Future<void> _openFile(ChatController controller, WorkspaceFile file) async {
    if (file.isBinary) {
      await _previewBinary(controller, file);
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => FileEditPage(file: file)),
    );
  }

  Future<void> _previewBinary(
    ChatController controller,
    WorkspaceFile file,
  ) async {
    final bytes = base64Decode(file.dataBase64);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: Text(file.path, maxLines: 2, overflow: TextOverflow.ellipsis),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (file.isImage)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  )
                else if (file.isAudio)
                  const Row(
                    children: [
                      Icon(Icons.audiotrack_rounded),
                      SizedBox(width: 8),
                      Text('音频文件（可发送到对话，由支持音频的模型转写）'),
                    ],
                  )
                else if (file.isVideo)
                  const Row(
                    children: [
                      Icon(Icons.videocam_outlined),
                      SizedBox(width: 8),
                      Text('视频文件（可发送到对话；模型无法直接解析视频画面）'),
                    ],
                  )
                else
                  const Row(
                    children: [
                      Icon(Icons.insert_drive_file_outlined),
                      SizedBox(width: 8),
                      Text('二进制文件'),
                    ],
                  ),
                const SizedBox(height: 10),
                Text(
                  '${file.mime.isEmpty ? workspaceMimeForName(file.path) : file.mime}'
                  ' · ${_formatBytes(file.size)}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _sendToConversation(file);
              },
              child: const Text('发送到对话'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _sendToConversation(WorkspaceFile file) async {
    final controller = context.read<ChatController>();
    final attachment = workspaceFileAsAttachment(file);
    if (attachment == null || !mounted) return;
    if (attachment.size > maxAttachmentBytes) {
      showToast(
        context,
        '文件超过聊天附件 ${maxAttachmentBytes ~/ 1024 ~/ 1024}MB 上限，'
        '可导出后在对话里用附件按钮发送',
        error: true,
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _SendToConversationPage(attachment: attachment),
      ),
    );
    // 返回后不自动发送；用户可在对话页选择。
    controller.errorMessage = null;
  }

  Future<void> _exportFile(WorkspaceFile file) async {
    final safeName = file.path.split('/').last;
    try {
      final bytes = file.isBinary
          ? base64Decode(file.dataBase64)
          : Uint8List.fromList(utf8.encode(file.content));
      final uri = await FilePicker.saveFile(
        fileName: safeName,
        bytes: bytes,
        mimeType: file.mime.isEmpty
            ? workspaceMimeForName(file.path)
            : file.mime,
      );
      if (uri != null && mounted) {
        showToast(context, '已导出 $safeName');
      }
    } catch (e) {
      if (mounted) showToast(context, '导出失败：$e', error: true);
    }
  }

  Future<void> _renameFile(
    ChatController controller,
    WorkspaceFile file,
  ) async {
    final name = await textInputDialog(
      context,
      title: '重命名文件',
      initial: file.path.split('/').last,
      requiredField: true,
      confirmText: '重命名',
    );
    if (name == null || !mounted) return;
    try {
      await controller.renameWorkspaceFile(file, name);
      if (mounted) showToast(context, '已重命名');
    } catch (e) {
      if (mounted) showToast(context, '$e', error: true);
    }
  }

  Future<void> _deleteFile(
    ChatController controller,
    WorkspaceFile file,
  ) async {
    final ok = await confirmDialog(
      context,
      title: '删除文件',
      message: '确定删除「${file.path}」吗？',
      confirmText: '删除',
      destructive: true,
    );
    if (ok) await controller.deleteWorkspaceFile(file);
  }

  Future<void> _renameFolder(ChatController controller, String dir) async {
    final name = await textInputDialog(
      context,
      title: '重命名文件夹',
      initial: dir.split('/').last,
      description: '文件夹内的所有文件和子文件夹会一起改名。',
      requiredField: true,
      confirmText: '重命名',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final parent = _parentPath(dir);
    final target = AppData.normalizePath(
      parent.isEmpty ? name : '$parent/$name',
    );
    try {
      await controller.renameWorkspaceFolder(dir, target);
      if (mounted) showToast(context, '已重命名 $target/');
    } catch (e) {
      if (mounted) showToast(context, '$e', error: true);
    }
  }

  Future<void> _deleteFolder(ChatController controller, String dir) async {
    final count = controller.data.files
        .where((f) => f.path.startsWith('$dir/'))
        .length;
    final ok = await confirmDialog(
      context,
      title: '删除文件夹',
      message: count == 0
          ? '确定删除空文件夹「$dir/」吗？'
          : '确定删除「$dir/」及其中的 $count 个文件吗？',
      confirmText: '删除',
      destructive: true,
    );
    if (!ok) return;
    await controller.deleteWorkspaceFolder(dir);
    if (mounted) showToast(context, '已删除文件夹 $dir/');
  }
}

class _Crumb extends StatelessWidget {
  const _Crumb({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile({
    required this.path,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });
  final String path;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                Icons.folder_rounded,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${path.split('/').last}/',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'open') onTap();
                  if (v == 'rename') onRename();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'open', child: Text('打开')),
                  PopupMenuItem(value: 'rename', child: Text('重命名')),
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

class _FileCard extends StatelessWidget {
  const _FileCard({
    required this.file,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
    required this.onExport,
    required this.onSend,
  });
  final WorkspaceFile file;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback onExport;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = file.isBinary
        ? '${file.mime.isEmpty ? workspaceMimeForName(file.path) : file.mime}'
              ' · ${_WorkspacePageState._formatBytes(file.size)}'
        : file.content.replaceAll('\n', ' ');
    final icon = file.isImage
        ? Icons.image_outlined
        : file.isAudio
        ? Icons.audiotrack_rounded
        : file.isVideo
        ? Icons.videocam_outlined
        : file.isBinary
        ? Icons.insert_drive_file_outlined
        : Icons.description_outlined;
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
              if (file.isImage && file.dataBase64.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.memory(
                    base64Decode(file.dataBase64),
                    width: 42,
                    height: 42,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        Icon(icon, size: 20, color: theme.colorScheme.primary),
                  ),
                )
              else
                Icon(icon, size: 20, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.path.split('/').last,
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
                        file.isBinary
                            ? _WorkspacePageState._formatBytes(file.size)
                            : '${file.content.length} 字符',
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
                  if (v == 'send') onSend();
                  if (v == 'rename') onRename();
                  if (v == 'delete') onDelete();
                  if (v == 'export') onExport();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'send', child: Text('发送到对话')),
                  PopupMenuItem(value: 'rename', child: Text('重命名')),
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
    if (utf8.encode(_content.text).length > maxWorkspaceFileBytes) {
      showToast(context, '文件过大（工作区上限 10MB）', error: true);
      return;
    }
    final controller = context.read<ChatController>();
    final existing = controller.data.fileByPath(path);
    if (existing != null && existing.isBinary) {
      showToast(context, '目标路径已有二进制文件，不能覆盖成文本', error: true);
      return;
    }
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
      controller.data.tombstones.markDeleted('files', widget.file!.path, nowMs());
    }
    file.path = path;
    file.content = _content.text;
    file.dataBase64 = '';
    file.mime = 'text/plain';
    await controller.saveWorkspaceFile(file);
    if (mounted) {
      showToast(context, '已保存');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wordCount = _content.text.length;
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
                onChanged: (_) => setState(() {}),
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5, height: 1.5),
                decoration: const InputDecoration(
                  hintText: '文件内容…',
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '$wordCount 字符 · ${widget.file?.isBinary == true ? '二进制' : '文本'}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SendToConversationPage extends StatelessWidget {
  const _SendToConversationPage({required this.attachment});
  final MessageAttachment attachment;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final convs = [...controller.conversations]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return Scaffold(
      appBar: AppBar(title: const Text('发送到对话')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              '把「${attachment.name}」作为附件加入所选对话的输入框，你可以在发送前补充文字。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          for (final c in convs)
            ListTile(
              leading: const Icon(Icons.chat_bubble_outline_rounded),
              title: Text(
                c.title.isEmpty ? '新对话' : c.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text('${c.messages.length} 条消息'),
              onTap: () async {
                await controller.queueAttachmentForConversation(c.id, attachment);
                controller.selectConversation(c.id);
                if (context.mounted) {
                  showToast(context, '已加入「${c.title}」的输入框');
                  // 直接回到聊天页面，附件已在输入框中。
                  Navigator.of(context).popUntil((route) => route.isFirst);
                }
              },
            ),
        ],
      ),
    );
  }
}
