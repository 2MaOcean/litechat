import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../attachments.dart';
import '../models.dart';
import '../state.dart';
import '../voice.dart';
import '../workspace_files.dart';
import 'chat_settings_sheet.dart';
import 'common.dart';
import 'workspace_page.dart';
import 'home_page.dart';
import 'markdown_view.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.conversation, this.onOpenMenu});
  final Conversation? conversation;
  final VoidCallback? onOpenMenu;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  final ScrollController _scroll = ScrollController();
  bool _atBottom = true;

  final AttachmentPicker _picker = AttachmentPicker();
  final VoiceService _voice = sharedVoice;
  ChatController? _voiceController;
  bool _wasGenerating = false;
  String? _spokenMessageId;
  bool _imageBusy = false;
  final List<MessageAttachment> _pending = [];
  bool _listening = false;
  bool _recording = false;
  String _voicePartial = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = context.read<ChatController>();
    if (!identical(controller, _voiceController)) {
      _voiceController?.removeListener(_onVoiceControllerChanged);
      _voiceController = controller;
      controller.addListener(_onVoiceControllerChanged);
    }
    // 对话切换后（或新打开页面时）取一次工作区排队的附件；否则要等下一次
    // controller 通知才会出现在输入框。
    final conv = widget.conversation;
    if (conv != null) {
      final queued = controller.takeQueuedAttachments(conv.id);
      if (queued.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _pending.addAll(queued));
        });
      }
    }
  }

  void _onVoiceControllerChanged() {
    final controller = _voiceController;
    if (controller == null || !mounted) return;
    final conv = widget.conversation;
    if (conv == null) return;
    // 从工作区「发送到对话」排队的附件在这里进入输入框。
    final queued = controller.takeQueuedAttachments(conv.id);
    if (queued.isNotEmpty && mounted) {
      setState(() => _pending.addAll(queued));
    }
    final generating = controller.isGenerating(conv.id);
    if (generating) {
      _wasGenerating = true;
      return;
    }
    if (!_wasGenerating) return;
    _wasGenerating = false;
    if (!controller.data.settings.voiceAutoSpeak) return;
    final leaf = conv.messageById(conv.currentLeafId);
    if (leaf == null || !leaf.isAssistant || leaf.content.trim().isEmpty) return;
    if (_spokenMessageId == leaf.id) return;
    _spokenMessageId = leaf.id;
    _voice.speak(
      leaf.content,
      language: _ttsLanguage(leaf.content),
    );
  }

  String _ttsLanguage(String text) {
    for (final rune in text.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF) return 'zh-CN';
    }
    return 'en-US';
  }

  @override
  void dispose() {
    _voiceController?.removeListener(_onVoiceControllerChanged);
    _voice.stopSpeaking();
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _addAttachment(Future<MessageAttachment?> Function() pick) async {
    try {
      final attachment = await pick();
      if (attachment == null) return;
      if (!mounted) return;
      setState(() => _pending.add(attachment));
    } catch (e) {
      if (mounted) showToast(context, '$e', error: true);
    }
  }

  Future<void> _showAttachMenu() async {
    final controller = context.read<ChatController>();
    final isOpenAiSubscription = (controller.data
            .providerById(widget.conversation?.providerId)
            ?.authMode ??
        controller.data.activeProvider?.authMode) ==
        'openai-oauth';
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('从相册选图片'),
              subtitle: const Text('JPG / PNG / WebP，发送给支持视觉的模型'),
              onTap: () => Navigator.pop(ctx, 'image'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('现场拍照'),
              subtitle: const Text('打开相机拍摄一张照片并发送'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: const Text('从相册选视频'),
              subtitle: const Text('模型通常不能直接解析视频画面，会作为附件说明发送'),
              onTap: () => Navigator.pop(ctx, 'video'),
            ),
            ListTile(
              leading: const Icon(Icons.video_camera_back_outlined),
              title: const Text('现场拍视频'),
              subtitle: const Text('打开相机录制（最长 15 秒），作为视频附件发送'),
              onTap: () => Navigator.pop(ctx, 'cameraVideo'),
            ),
            if (!isOpenAiSubscription)
              ListTile(
                leading: const Icon(Icons.audiotrack_rounded),
                title: const Text('音频 / 任意文件'),
                subtitle: const Text('WAV / MP3 等，或选择其他文件作为附件'),
                onTap: () => Navigator.pop(ctx, 'audio'),
              ),
            ListTile(
              leading: const Icon(Icons.notes_rounded),
              title: const Text('文本文件'),
              subtitle: const Text('txt / log / 无扩展名等，内容会直接给模型阅读'),
              onTap: () => Navigator.pop(ctx, 'text'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_copy_outlined),
              title: const Text('从工作区选择'),
              subtitle: const Text('把工作区里的文件作为附件发送'),
              onTap: () => Navigator.pop(ctx, 'workspace'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'image':
        await _addAttachment(_picker.pickImage);
      case 'camera':
        await _addAttachment(_picker.takePhoto);
      case 'audio':
        await _addAttachment(_picker.pickAudioOrFile);
      case 'video':
        await _addAttachment(_picker.pickVideo);
      case 'cameraVideo':
        await _addAttachment(_picker.recordVideo);
      case 'text':
        await _addAttachment(_picker.pickTextFile);
      case 'workspace':
        await _pickFromWorkspace();
    }
  }

  /// 从工作区选一个文件作为待发送附件（大小不超过聊天附件上限）。
  Future<void> _pickFromWorkspace() async {
    final controller = context.read<ChatController>();
    final files = [...controller.data.files]
      ..sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) {
      if (mounted) showToast(context, '工作区是空的，请先在「工作区」中添加文件');
      return;
    }
    final picked = await showModalBottomSheet<WorkspaceFile>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.6,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Row(
                    children: [
                      Text(
                        '从工作区选择',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '聊天附件上限 ${maxAttachmentBytes ~/ 1024 ~/ 1024}MB',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: files.length,
                    itemBuilder: (ctx, i) {
                      final f = files[i];
                      final icon = f.isImage
                          ? Icons.image_outlined
                          : f.isAudio
                          ? Icons.audiotrack_rounded
                          : f.isVideo
                          ? Icons.videocam_outlined
                          : f.isBinary
                          ? Icons.insert_drive_file_outlined
                          : Icons.notes_rounded;
                      return ListTile(
                        dense: true,
                        leading: Icon(icon, size: 20),
                        title: Text(
                          f.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          f.isBinary
                              ? '${(f.size / 1024).toStringAsFixed(0)} KB'
                              : '${f.content.length} 字符',
                        ),
                        enabled: f.size <= maxAttachmentBytes,
                        onTap: f.size <= maxAttachmentBytes
                            ? () => Navigator.pop(ctx, f)
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    final attachment = workspaceFileAsAttachment(picked);
    if (attachment == null) {
      showToast(context, '这个文件无法作为附件发送', error: true);
      return;
    }
    if (attachment.size > maxAttachmentBytes) {
      showToast(context, '文件超过聊天附件 6MB 上限，可在工作区导出', error: true);
      return;
    }
    setState(() => _pending.add(attachment));
  }

  Future<void> _generateImage() async {
    final conv = widget.conversation;
    if (conv == null || _imageBusy) return;
    final controller = context.read<ChatController>();
    if (controller.generating || controller.isGenerating(conv.id)) {
      showToast(context, '正在生成回复，请先停止', error: true);
      return;
    }
    final prompt = await textInputDialog(
      context,
      title: '生成图片',
      description:
          '描述你想要的画面。会使用「设置 → 生图」中的接口与 Key；生成的图片会保存到当前对话。',
      hint: '例如：一只戴宇航员头盔的橘猫，水彩风格',
      requiredField: true,
      confirmText: '生成',
      maxLines: 4,
    );
    if (prompt == null || !mounted) return;
    // 如果对话里已有图片，可作为参考图（仅 Gemini 原生接口支持）。
    MessageAttachment? ref;
    if (controller.data.settings.imageProvider == 'gemini') {
      ref = controller.lastGeneratedImage(conv);
    }
    setState(() => _imageBusy = true);
    try {
      await controller.generateImage(
        conv,
        prompt: prompt.trim(),
        referenceImageBase64: ref?.dataBase64,
        referenceImageMime: ref?.mime ?? 'image/png',
      );
      if (!mounted) return;
      if (controller.errorMessage != null) {
        showToast(context, controller.errorMessage!, error: true);
        controller.errorMessage = null;
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _toggleListening() async {
    if (_listening) {
      await _voice.stopListening();
      setState(() {
        _listening = false;
        _voicePartial = '';
      });
      return;
    }
    final controller = context.read<ChatController>();
    final started = await _voice.startListening(
      onPartial: (text) {
        if (mounted) setState(() => _voicePartial = text);
      },
      onDone: (text) async {
        if (!mounted) return;
        setState(() {
          _listening = false;
          _voicePartial = '';
        });
        final recognized = text.trim();
        if (recognized.isEmpty) return;
        _input.text = _input.text.trim().isEmpty
            ? recognized
            : '${_input.text.trim()} $recognized';
        _input.selection = TextSelection.collapsed(offset: _input.text.length);
        if (controller.data.settings.voiceAutoSend) {
          await _send();
        }
      },
      onError: (error) {
        if (!mounted) return;
        setState(() {
          _listening = false;
          _voicePartial = '';
        });
        showToast(context, error, error: true);
      },
    );
    if (!mounted) return;
    if (started) {
      setState(() {
        _listening = true;
        _voicePartial = '';
      });
    } else {
      setState(() => _listening = false);
    }
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      final path = await _voice.stopRecording();
      if (!mounted) return;
      setState(() => _recording = false);
      if (path == null) return;
      try {
        final bytes = await File(path).readAsBytes();
        final attachment = _picker.fromRecordedAudio(
          bytes: bytes,
          mime: 'audio/wav',
          name: '录音.wav',
        );
        if (!mounted) return;
        setState(() => _pending.add(attachment));
      } catch (e) {
        if (mounted) showToast(context, '$e', error: true);
      }
      return;
    }
    await _voice.stopSpeaking();
    if (!mounted) return;
    if (!await _voice.hasMicrophone()) {
      if (mounted) showToast(context, '没有麦克风权限，请在系统设置中允许', error: true);
      return;
    }
    try {
      await _voice.startRecording();
      if (mounted) setState(() => _recording = true);
    } catch (e) {
      if (mounted) showToast(context, '录音失败：$e', error: true);
    }
  }

  void _scrollToBottom({bool animated = true}) {
    if (!_scroll.hasClients) return;
    final target = _scroll.position.maxScrollExtent;
    if (animated) {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  Future<void> _send() async {
    final conv = widget.conversation;
    if (conv == null) return;
    final text = _input.text.trim();
    if (text.isEmpty && _pending.isEmpty) return;
    final controller = context.read<ChatController>();
    if (text.startsWith('/生图 ') && _pending.isEmpty) {
      final prompt = text.substring(4).trim();
      if (prompt.isEmpty) return;
      _input.clear();
      setState(() {});
      MessageAttachment? ref;
      if (controller.data.settings.imageProvider == 'gemini') {
        ref = controller.lastGeneratedImage(conv);
      }
      setState(() => _imageBusy = true);
      try {
        await controller.generateImage(
          conv,
          prompt: prompt,
          referenceImageBase64: ref?.dataBase64,
          referenceImageMime: ref?.mime ?? 'image/png',
        );
        if (controller.errorMessage != null && mounted) {
          showToast(context, controller.errorMessage!, error: true);
          controller.errorMessage = null;
        }
      } finally {
        if (mounted) setState(() => _imageBusy = false);
      }
      return;
    }
    if (controller.generating) {
      showToast(context, '正在生成回复，请先停止', error: true);
      return;
    }
    if (controller.data.providerById(conv.providerId) == null &&
        controller.data.settings.providers.isEmpty) {
      showToast(context, '请先在设置中添加模型服务商', error: true);
      return;
    }
    final attachments = [..._pending];
    await _voice.stopSpeaking();
    _input.clear();
    setState(() {
      _pending.clear();
    });
    Future<void>.delayed(
      const Duration(milliseconds: 40),
      () => _scrollToBottom(),
    );
    await controller.sendMessage(conv, text, attachments: attachments);
    showGlobalError(context, controller.errorMessage);
    controller.errorMessage = null;
  }

  Future<void> _pickModel() async {
    final conv = widget.conversation;
    if (conv == null) return;
    final controller = context.read<ChatController>();
    if (controller.data.settings.providers.isEmpty) {
      showToast(context, '请先在设置中添加模型服务商', error: true);
      return;
    }
    final result = await showModelPicker(
      context,
      controller,
      selectedProviderId: conv.providerId,
      selectedModel: conv.model,
    );
    if (result == null) return;
    await controller.updateConversationSettings(
      conv,
      providerId: result.provider,
      model: result.model,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final conv = widget.conversation;
    if (conv == null) {
      return Scaffold(
        appBar: AppBar(
          leading: widget.onOpenMenu == null
              ? null
              : IconButton(
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: widget.onOpenMenu,
                ),
          title: const Text('LiteChat'),
        ),
        body: EmptyState(
          icon: Icons.chat_bubble_outline_rounded,
          title: '开始一个新的对话',
          subtitle: '支持多种 OpenAI 兼容接口，自定义 Base URL 与 API Key，\n对话会在你的多台设备间同步。',
          action: FilledButton.icon(
            onPressed: () {
              final c = controller.createConversation();
              controller.selectConversation(c.id);
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('新对话'),
          ),
        ),
      );
    }

    final path = conv.activePath();
    final provider = controller.data.providerById(conv.providerId) ??
        controller.data.activeProvider;
    final model = (conv.model ?? provider?.model ?? '').trim();
    final generating = controller.isGenerating(conv.id);

    return Scaffold(
      appBar: AppBar(
        leading: widget.onOpenMenu == null
            ? null
            : IconButton(
                icon: const Icon(Icons.menu_rounded),
                onPressed: widget.onOpenMenu,
              ),
        titleSpacing: widget.onOpenMenu == null ? 16 : 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              conv.title.isEmpty ? '新对话' : conv.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 1),
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: _pickModel,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      model.isEmpty ? '选择模型' : model,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 15,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '对话设置',
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => showChatSettingsSheet(context, conv),
          ),
          PopupMenuButton<String>(
            onSelected: (value) => _onConversationAction(value),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'rename',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.drive_file_rename_outline_rounded, size: 20),
                  title: const Text('重命名'),
                ),
              ),
              PopupMenuItem(
                value: 'duplicate',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.copy_all_rounded, size: 20),
                  title: const Text('复制对话'),
                ),
              ),
              PopupMenuItem(
                value: 'workspace',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_copy_outlined, size: 20),
                  title: const Text('工作区'),
                ),
              ),
              PopupMenuItem(
                value: 'export',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.file_download_outlined, size: 20),
                  title: const Text('导出 Markdown'),
                ),
              ),
              PopupMenuItem(
                value: 'clear',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.cleaning_services_outlined, size: 20),
                  title: const Text('清空消息'),
                ),
              ),
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_outline_rounded, size: 20),
                  title: const Text('删除对话'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (conv.tempPersonaEnabled ||
              conv.tempRequirementEnabled ||
              !conv.useMemory ||
              !conv.useFiles ||
              !conv.useWeb ||
              conv.contextSummary.trim().isNotEmpty)
            _ChatConfigStrip(conversation: conv),
          Expanded(
            child: path.isEmpty
                ? _EmptyConversation(controller: controller)
                : NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.hasContentDimensions) {
                        final atBottom =
                            n.metrics.pixels >= n.metrics.maxScrollExtent - 60;
                        if (atBottom != _atBottom && mounted) {
                          setState(() => _atBottom = atBottom);
                        }
                      }
                      return false;
                    },
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
                      itemCount: path.length,
                      itemBuilder: (context, index) {
                        final message = path[index];
                        return _MessageBubble(
                          key: ValueKey(message.id),
                          conversation: conv,
                          message: message,
                          isLast: index == path.length - 1,
                          generating: generating,
                        );
                      },
                    ),
                  ),
          ),
          if (!_atBottom && path.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SmallFloatingButton(
                icon: Icons.arrow_downward_rounded,
                label: '回到底部',
                onTap: () => _scrollToBottom(),
              ),
            ),
          _Composer(
            controller: controller,
            conversation: conv,
            input: _input,
            focusNode: _inputFocus,
            generating: generating,
            onSend: _send,
            onStop: () => controller.stopGeneration(),
            onAttach: _showAttachMenu,
            onVoice: _toggleListening,
            onRecord: _toggleRecording,
            onImage: _generateImage,
            listening: _listening,
            recording: _recording,
            pending: _pending,
            onRemove: (a) => setState(() => _pending.remove(a)),
            voicePartial: _voicePartial,
          ),
        ],
      ),
    );
  }

  Future<void> _exportMarkdown(
    ChatController controller,
    Conversation conv,
  ) async {
    final path = conv.activePath();
    final buffer = StringBuffer()
      ..writeln('# ${conv.title}')
      ..writeln();
    for (final m in path) {
      if (m.isTool) continue;
      final role = m.isUser ? '用户' : '助手';
      buffer.writeln('## $role');
      buffer.writeln();
      if (m.content.trim().isNotEmpty) {
        buffer.writeln(m.content.trim());
        buffer.writeln();
      }
      if (m.reasoning.trim().isNotEmpty) {
        buffer.writeln('<details><summary>思考过程</summary>');
        buffer.writeln();
        buffer.writeln(m.reasoning.trim());
        buffer.writeln();
        buffer.writeln('</details>');
        buffer.writeln();
      }
    }
    // 把图片附件也写入，便于离线阅读。
    final images = <String, String>{};
    var hasImage = false;
    for (final m in path) {
      for (final a in m.attachments) {
        if (a.isImage && a.dataBase64.isNotEmpty) hasImage = true;
      }
    }
    if (hasImage) {
      buffer.writeln('---');
      var index = 0;
      for (final m in path) {
        for (final a in m.attachments) {
          if (!a.isImage || a.dataBase64.isEmpty) continue;
          index++;
          final ext = a.mime.contains('png')
              ? 'png'
              : a.mime.contains('webp')
              ? 'webp'
              : 'jpg';
          images['image-$index.$ext'] = a.dataBase64;
          buffer.writeln();
          buffer.writeln('![image-$index.$ext](image-$index.$ext)');
        }
      }
    }
    final text = buffer.toString();
    try {
      if (images.isEmpty) {
        final uri = await FilePicker.saveFile(
          fileName: '${_safeFileName(conv.title)}.md',
          bytes: Uint8List.fromList(utf8.encode(text)),
          mimeType: 'text/markdown',
        );
        if (uri != null && mounted) showToast(context, '已导出 Markdown');
        return;
      }
      // 有图片时打包成 zip（附件内联）。
      final archive = Archive();
      final mdBytes = utf8.encode(text);
      archive.addFile(ArchiveFile('chat.md', mdBytes.length, mdBytes));
      for (final e in images.entries) {
        final bytes = base64Decode(e.value);
        archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
      }
      final zip = ZipEncoder().encodeBytes(archive);
      final uri = await FilePicker.saveFile(
        fileName: '${_safeFileName(conv.title)}.zip',
        bytes: Uint8List.fromList(zip),
        mimeType: 'application/zip',
      );
      if (uri != null && mounted) showToast(context, '已导出 ZIP（Markdown + 图片）');
    } catch (e) {
      if (mounted) showToast(context, '导出失败：$e', error: true);
    }
  }

  static String _safeFileName(String title) {
    final cleaned = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return cleaned.isEmpty ? 'litechat' : cleaned;
  }

  Future<void> _onConversationAction(String action) async {
    final controller = context.read<ChatController>();
    final conv = widget.conversation;
    if (conv == null) return;
    switch (action) {
      case 'rename':
        final name = await textInputDialog(
          context,
          title: '重命名对话',
          initial: conv.title,
        );
        if (name != null) await controller.renameConversation(conv, name);
        break;
      case 'duplicate':
        final copy = await controller.duplicateConversation(conv);
        if (copy != null && mounted) {
          showToast(context, '已创建副本「${copy.title}」');
        }
        break;
      case 'workspace':
        if (mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const WorkspacePage(),
            ),
          );
        }
        break;
      case 'export':
        await _exportMarkdown(controller, conv);
        break;
      case 'clear':
        if (await confirmDialog(
          context,
          title: '清空消息',
          message: '确定清空这个对话中的全部消息吗？',
          confirmText: '清空',
          destructive: true,
        )) {
          await controller.clearConversation(conv);
        }
        break;
      case 'delete':
        if (await confirmDialog(
          context,
          title: '删除对话',
          message: '确定删除「${conv.title}」吗？它的所有分支消息都会被删除。',
          confirmText: '删除',
          destructive: true,
        )) {
          await controller.deleteConversation(conv);
        }
        break;
    }
  }
}

class SmallFloatingButton extends StatelessWidget {
  const SmallFloatingButton({super.key, required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15),
              const SizedBox(width: 4),
              Text(label, style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation({required this.controller});
  final ChatController controller;

  static const suggestions = [
    ('帮我写一段', '把下面这段话改得更简洁、有条理'),
    ('解释一下', '用通俗的语言解释一个概念'),
    ('整理资料', '把一段资料整理成要点笔记'),
    ('构思方案', '针对一个目标列出可行方案与取舍'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 12),
      children: [
        Center(
          child: Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [theme.colorScheme.primary, theme.colorScheme.tertiary],
              ),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.chat_bubble_rounded,
              color: Colors.white,
              size: 26,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '有什么可以帮你？',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '输入框下方的按钮可切换模型、人设和回答要求',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 22),
        GridView.count(
          crossAxisCount: MediaQuery.sizeOf(context).width > 700 ? 2 : 1,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          // 固定高度，避免窄屏 / 大字体下两行文字撑破卡片
          mainAxisExtent: 64,
          children: [
            for (final s in suggestions)
              _SuggestionCard(
                title: s.$1,
                subtitle: s.$2,
                onTap: () => _useSuggestion(context, '${s.$1}：${s.$2}'),
              ),
          ],
        ),
      ],
    );
  }

  void _useSuggestion(BuildContext context, String text) {
    final state = context.findAncestorStateOfType<_ChatPageState>();
    state?._input.text = text;
    state?._inputFocus.requestFocus();
  }
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({required this.title, required this.subtitle, required this.onTap});
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatConfigStrip extends StatelessWidget {
  const _ChatConfigStrip({required this.conversation});
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final persona = conversation.tempPersonaEnabled
        ? controller.data.personaById(conversation.tempPersonaId)
        : null;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (conversation.tempPersonaEnabled)
            Pill(
              persona == null ? '临时：不使用人设' : '临时人设：${persona.name}',
              icon: Icons.theater_comedy_outlined,
              color: Theme.of(context).colorScheme.primary,
            ),
          if (conversation.tempRequirementEnabled)
            const Pill(
              '临时回答要求',
              icon: Icons.rule_rounded,
              color: Color(0xFFB26A00),
            ),
          if (!conversation.useMemory) const Pill('记忆关闭', icon: Icons.memory_rounded),
          if (!conversation.useFiles) const Pill('文件工具关闭', icon: Icons.folder_off_outlined),
          if (!conversation.useWeb) const Pill('联网关闭', icon: Icons.public_off_outlined),
          if (conversation.contextSummary.trim().isNotEmpty)
            const Pill('上下文已压缩', icon: Icons.compress_rounded),
        ],
      ),
    );
  }
}

class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile({required this.attachment});
  final MessageAttachment attachment;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (attachment.isImage && attachment.dataBase64.isNotEmpty) {
      final bytes = base64Decode(attachment.dataBase64);
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(
          bytes,
          width: 180,
          height: 180,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _fileTile(theme),
        ),
      );
    }
    return _fileTile(theme);
  }

  Widget _fileTile(ThemeData theme) {
    final icon = attachment.isImage
        ? Icons.image_outlined
        : attachment.isAudio
        ? Icons.audiotrack_rounded
        : attachment.isVideo
        ? Icons.videocam_outlined
        : Icons.insert_drive_file_outlined;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              '${attachment.name.isEmpty ? attachment.kind : attachment.name}'
              '${attachment.size > 0 ? ' · ${(attachment.size / 1024).toStringAsFixed(0)}KB' : ''}',
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    super.key,
    required this.conversation,
    required this.message,
    required this.isLast,
    required this.generating,
  });

  final Conversation conversation;
  final ChatMessage message;
  final bool isLast;
  final bool generating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (message.isTool) {
      return _ToolResultCard(message: message);
    }
    final isUser = message.isUser;
    final controller = context.read<ChatController>();
    final maxWidth = MediaQuery.sizeOf(context).width > 900
        ? 760.0
        : double.infinity;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: isUser
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (!isUser) _AssistantHeader(message: message, conversation: conversation),
              if (isUser)
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(4),
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(16),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (message.attachments.isNotEmpty)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: message.content.trim().isEmpty ? 0 : 6,
                          ),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final a in message.attachments)
                                _AttachmentTile(attachment: a),
                            ],
                          ),
                        ),
                      if (message.content.trim().isNotEmpty)
                        SelectableText(
                          message.content,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                            height: 1.5,
                          ),
                        ),
                    ],
                  ),
                )
              else
                _AssistantBody(message: message),
              if (message.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 15,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          message.error!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 2),
              Wrap(
                spacing: 0,
                runSpacing: 0,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!isUser && (message.content.isNotEmpty || message.reasoning.isNotEmpty))
                    _ActionIcon(
                      icon: Icons.copy_rounded,
                      tooltip: '复制',
                      onTap: () => copyText(
                        context,
                        message.content.isEmpty ? message.reasoning : message.content,
                      ),
                    ),
                  if (!isUser && message.content.trim().isNotEmpty)
                    _ActionIcon(
                      icon: Icons.volume_up_rounded,
                      tooltip: '朗读',
                      onTap: () => sharedVoice.speak(message.content),
                    ),
                  if (!isUser && !generating)
                    _ActionIcon(
                      icon: Icons.refresh_rounded,
                      tooltip: '重新生成',
                      onTap: () => controller.regenerate(
                        conversation,
                        fromNodeId: message.id,
                      ),
                    ),
                  if (isUser && !generating)
                    _ActionIcon(
                      icon: Icons.edit_outlined,
                      tooltip: '编辑并生成新分支',
                      onTap: () => _editMessage(context, controller),
                    ),
                  if (message.attachments.isNotEmpty)
                    _ActionIcon(
                      icon: Icons.info_outline_rounded,
                      tooltip: '附件将被直接发送给模型，无法从当前消息中移除单个附件',
                      onTap: () {},
                    ),
                  if (!generating)
                    _ActionIcon(
                      icon: Icons.delete_outline_rounded,
                      tooltip: '删除这条消息及其后续',
                      onTap: () => _deleteMessage(context, controller),
                    ),
                  _BranchSwitcher(
                    conversation: conversation,
                    message: message,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editMessage(
    BuildContext context,
    ChatController controller,
  ) async {
    final text = await textInputDialog(
      context,
      title: '编辑消息',
      initial: message.content,
      maxLines: 6,
      description: '保存后会以这条消息为起点创建新的分支，原有内容保留。',
      confirmText: '发送',
      requiredField: true,
    );
    if (text == null) return;
    await controller.editUserMessage(
      conversation,
      message,
      text,
      attachments: message.attachments,
    );
    showGlobalError(context, controller.errorMessage);
    controller.errorMessage = null;
  }

  Future<void> _deleteMessage(
    BuildContext context,
    ChatController controller,
  ) async {
    final ok = await confirmDialog(
      context,
      title: '删除消息',
      message: message.isUser
          ? '确定删除这条消息及其之后的所有回复吗？'
          : '确定删除这条回复及其后续消息吗？',
      confirmText: '删除',
      destructive: true,
    );
    if (!ok) return;
    await controller.deleteMessage(conversation, message);
  }
}

class _AssistantHeader extends StatelessWidget {
  const _AssistantHeader({required this.message, required this.conversation});
  final ChatMessage message;
  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 13,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            message.model ?? conversation.model ?? '助手',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (message.usage != null) ...[
            const SizedBox(width: 8),
            Text(
              _usageLabel(message.usage!),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _usageLabel(Map<String, dynamic> usage) {
    final prompt = usage['prompt_tokens'];
    final completion = usage['completion_tokens'];
    if (prompt is int && completion is int) {
      return '${prompt + completion} tokens';
    }
    return '';
  }
}

class _AssistantBody extends StatefulWidget {
  const _AssistantBody({required this.message});
  final ChatMessage message;

  @override
  State<_AssistantBody> createState() => _AssistantBodyState();
}

class _AssistantBodyState extends State<_AssistantBody> {
  bool _showReasoning = false;

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final theme = Theme.of(context);
    final hasContent = message.content.trim().isNotEmpty;
    final hasReasoning = message.reasoning.trim().isNotEmpty;
    final hasTools = message.toolCalls.isNotEmpty;
    if (!hasContent && !hasReasoning && !hasTools) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text('思考中…', style: theme.textTheme.bodySmall),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasReasoning)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _showReasoning = !_showReasoning),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.psychology_outlined,
                          size: 15,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _showReasoning ? '收起思考过程' : '查看思考过程',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Icon(
                          _showReasoning
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showReasoning)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 4),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                      border: Border(
                        left: BorderSide(
                          color: theme.colorScheme.outlineVariant,
                          width: 2,
                        ),
                      ),
                    ),
                    child: SelectableText(
                      message.reasoning,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (hasContent)
          MarkdownView(
            message.content,
            onOpenLink: _openLink,
          ),
        if (hasTools && !hasContent)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              '调用了 ${message.toolCalls.length} 个工具',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _openLink(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

class _ToolResultCard extends StatelessWidget {
  const _ToolResultCard({required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final call = message.toolCallId;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.build_circle_outlined,
              size: 15,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '工具结果${call != null ? ' · ${call.substring(0, call.length > 8 ? 8 : call.length)}' : ''}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 3),
                  SelectableText(
                    message.content.length > 600
                        ? '${message.content.substring(0, 600)}…'
                        : message.content,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                  ),
                  if (message.attachments.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final a in message.attachments)
                            _AttachmentTile(attachment: a),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BranchSwitcher extends StatelessWidget {
  const _BranchSwitcher({required this.conversation, required this.message});
  final Conversation conversation;
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final siblings = conversation.siblingsOf(message);
    if (siblings.length < 2) return const SizedBox.shrink();
    final index = siblings.indexWhere((m) => m.id == message.id);
    if (index < 0) return const SizedBox.shrink();
    final controller = context.read<ChatController>();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ActionIcon(
            icon: Icons.chevron_left_rounded,
            tooltip: '上一个分支',
            onTap: index > 0
                ? () => controller.switchBranch(conversation, siblings[index - 1])
                : null,
          ),
          Text(
            '${index + 1}/${siblings.length}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          _ActionIcon(
            icon: Icons.chevron_right_rounded,
            tooltip: '下一个分支',
            onTap: index < siblings.length - 1
                ? () => controller.switchBranch(conversation, siblings[index + 1])
                : null,
          ),
        ],
      ),
    );
  }
}

class _ActionIcon extends StatelessWidget {
  const _ActionIcon({required this.icon, required this.tooltip, this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    return IconButton(
      visualDensity: VisualDensity.compact,
      iconSize: 16,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      padding: EdgeInsets.zero,
      tooltip: tooltip,
      icon: Icon(
        icon,
        color: onTap == null
            ? Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.3)
            : Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      onPressed: onTap,
    );
  }
}

class _Composer extends StatefulWidget {
  const _Composer({
    required this.controller,
    required this.conversation,
    required this.input,
    required this.focusNode,
    required this.generating,
    required this.onSend,
    required this.onStop,
    required this.onAttach,
    required this.onVoice,
    required this.onRecord,
    required this.onImage,
    required this.listening,
    required this.recording,
    required this.pending,
    required this.onRemove,
    required this.voicePartial,
  });

  final ChatController controller;
  final Conversation conversation;
  final TextEditingController input;
  final FocusNode focusNode;
  final bool generating;
  final Future<void> Function() onSend;
  final VoidCallback onStop;
  final VoidCallback onAttach;
  final VoidCallback onVoice;
  final VoidCallback onRecord;
  final VoidCallback onImage;
  final bool listening;
  final bool recording;
  final List<MessageAttachment> pending;
  final void Function(MessageAttachment attachment) onRemove;
  final String voicePartial;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    widget.input.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant _Composer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.input != widget.input) {
      oldWidget.input.removeListener(_onTextChanged);
      widget.input.addListener(_onTextChanged);
    }
  }

  @override
  void dispose() {
    widget.input.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    final hasText = widget.input.text.trim().isNotEmpty;
    if (hasText != _hasText && mounted) {
      setState(() => _hasText = hasText);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final theme = Theme.of(context);
    final conv = widget.conversation;
    final provider = controller.data.providerById(conv.providerId) ??
        controller.data.activeProvider;
    final model = (conv.model ?? provider?.model ?? '').trim();
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                _ComposerChip(
                  icon: Icons.smart_toy_outlined,
                  label: model.isEmpty ? '选择模型' : model,
                  onTap: () async {
                    final result = await showModelPicker(
                      context,
                      controller,
                      selectedProviderId: conv.providerId,
                      selectedModel: conv.model,
                    );
                    if (result == null) return;
                    await controller.updateConversationSettings(
                      conv,
                      providerId: result.provider,
                      model: result.model,
                    );
                  },
                ),
                const SizedBox(width: 6),
                _ComposerChip(
                  icon: Icons.tune_rounded,
                  label: '人设/要求/记忆',
                  onTap: () => showChatSettingsSheet(context, conv),
                ),
                if (conv.reasoningEffort.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  _ComposerChip(
                    icon: Icons.psychology_alt_outlined,
                    label: '思考 ${conv.reasoningEffort}',
                    onTap: () => showChatSettingsSheet(context, conv),
                  ),
                ],
              ],
            ),
            if (widget.pending.isNotEmpty) ...[
              const SizedBox(height: 6),
              SizedBox(
                height: 58,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final a in widget.pending)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: InputChip(
                          avatar: Icon(
                            a.isImage
                                ? Icons.image_outlined
                                : a.isAudio
                                ? Icons.audiotrack_rounded
                                : a.isVideo
                                ? Icons.videocam_outlined
                                : a.isTextFile
                                ? Icons.notes_rounded
                                : Icons.insert_drive_file_outlined,
                            size: 16,
                          ),
                          label: Text(
                            '${a.name.isEmpty ? a.kind : a.name}'
                            '${a.size > 0 ? ' · ${(a.size / 1024).toStringAsFixed(0)}KB' : ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                          onDeleted: () => widget.onRemove(a),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (widget.listening || widget.recording || widget.voicePartial.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 5, bottom: 2),
                child: Row(
                  children: [
                    Icon(
                      widget.recording ? Icons.fiber_manual_record : Icons.mic,
                      size: 14,
                      color: widget.recording
                          ? theme.colorScheme.error
                          : theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        widget.recording
                            ? '正在录音，再点一次结束并作为音频附件'
                            : widget.voicePartial.isEmpty
                            ? '正在听…'
                            : widget.voicePartial,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: '添加附件：相册 / 拍照 / 视频 / 音频 / 文本文件',
                  icon: const Icon(Icons.attach_file_rounded),
                  onPressed: widget.generating ? null : widget.onAttach,
                ),
                IconButton(
                  tooltip: widget.listening ? '停止听写' : '语音输入（语音识别）',
                  icon: Icon(
                    widget.listening ? Icons.mic : Icons.mic_none_rounded,
                    color: widget.listening ? theme.colorScheme.error : null,
                  ),
                  onPressed: widget.generating || widget.recording
                      ? null
                      : widget.onVoice,
                ),
                IconButton(
                  tooltip: widget.recording ? '停止录音' : '录音（作为音频附件）',
                  icon: Icon(
                    widget.recording
                        ? Icons.stop_circle_outlined
                        : Icons.radio_button_checked_rounded,
                    color: widget.recording ? theme.colorScheme.error : null,
                  ),
                  onPressed: widget.generating || widget.listening
                      ? null
                      : widget.onRecord,
                ),
                IconButton(
                  tooltip: '生成图片（/生图 描述）',
                  icon: const Icon(Icons.image_outlined),
                  onPressed: widget.generating ? null : widget.onImage,
                ),
                const SizedBox(width: 2),
                Expanded(
                  child: TextField(
                    controller: widget.input,
                    focusNode: widget.focusNode,
                    enabled: !widget.generating,
                    minLines: 1,
                    maxLines: 6,
                    textInputAction: TextInputAction.newline,
                    keyboardType: TextInputType.multiline,
                    decoration: InputDecoration(
                      hintText: widget.generating
                          ? '正在生成…'
                          : widget.listening
                          ? '正在听写…'
                          : '发送消息…',
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.generating)
                  SizedBox(
                    width: 42,
                    height: 42,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.zero,
                        shape: const CircleBorder(),
                      ),
                      onPressed: widget.onStop,
                      child: const Icon(Icons.stop_rounded, size: 22),
                    ),
                  )
                else
                  SizedBox(
                    width: 42,
                    height: 42,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.zero,
                        shape: const CircleBorder(),
                      ),
                      onPressed: _hasText || widget.pending.isNotEmpty
                          ? () => widget.onSend()
                          : null,
                      child: const Icon(Icons.arrow_upward_rounded, size: 22),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ComposerChip extends StatelessWidget {
  const _ComposerChip({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Flexible(
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
