import 'package:flutter/material.dart';
import 'package:provider/provider.dart' hide Provider;

import '../models.dart';
import '../state.dart';
import 'common.dart';

Future<void> showChatSettingsSheet(BuildContext context, Conversation conv) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ChatSettingsSheet(conversation: conv),
  );
}

class ChatSettingsSheet extends StatefulWidget {
  const ChatSettingsSheet({super.key, required this.conversation});
  final Conversation conversation;

  @override
  State<ChatSettingsSheet> createState() => _ChatSettingsSheetState();
}

class _ChatSettingsSheetState extends State<ChatSettingsSheet> {
  late TextEditingController _requirement;

  @override
  void initState() {
    super.initState();
    _requirement = TextEditingController(text: widget.conversation.tempRequirement);
  }

  @override
  void dispose() {
    _requirement.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final conv = widget.conversation;
    final theme = Theme.of(context);
    final globalPersona = controller.data.personaById(
      controller.data.settings.globalPersonaId,
    );
    final tempPersona = controller.data.personaById(conv.tempPersonaId);
    final provider = controller.data.providerById(conv.providerId);

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '对话设置',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  _label('模型'),
                  _row(
                    title: provider?.name ?? '未选择服务商',
                    subtitle: (conv.model ?? provider?.model ?? '').isEmpty
                        ? '未选择模型'
                        : conv.model ?? provider!.model,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () async {
                      final result = await showModelPickerSheet(context, controller, conv);
                      if (result == null) return;
                      await controller.updateConversationSettings(
                        conv,
                        providerId: result.provider,
                        model: result.model,
                      );
                      if (context.mounted) setState(() {});
                    },
                  ),
                  const SizedBox(height: 14),
                  _label('人设（仅本对话）'),
                  _row(
                    title: '使用全局人设',
                    subtitle: globalPersona == null
                        ? '未设置全局人设'
                        : '${globalPersona.name}',
                    selected: !conv.tempPersonaEnabled,
                    onTap: () async {
                      await controller.updateConversationSettings(
                        conv,
                        tempPersonaEnabled: false,
                        tempPersonaId: null,
                      );
                      if (context.mounted) setState(() {});
                    },
                  ),
                  _row(
                    title: '使用临时人设',
                    subtitle: tempPersona == null
                        ? '尚未选择（不使用人设）'
                        : '${tempPersona.name}',
                    selected: conv.tempPersonaEnabled,
                    trailing: IconButton(
                      icon: const Icon(Icons.edit_outlined, size: 20),
                      tooltip: '选择临时人设',
                      onPressed: () async {
                        await controller.updateConversationSettings(
                          conv,
                          tempPersonaEnabled: true,
                          tempPersonaId: conv.tempPersonaId ??
                              (controller.data.personas.isEmpty
                                  ? null
                                  : controller.data.personas.first.id),
                        );
                        if (context.mounted) setState(() {});
                      },
                    ),
                    onTap: () async {
                      await controller.updateConversationSettings(
                        conv,
                        tempPersonaEnabled: true,
                        tempPersonaId: conv.tempPersonaId ?? (controller.data.personas.isEmpty
                            ? null
                            : controller.data.personas.first.id),
                      );
                      if (!context.mounted) return;
                      final picked = await showPersonaPicker(
                        context,
                        controller,
                        allowNone: true,
                        selectedId: conv.tempPersonaId,
                      );
                      if (picked == null) return;
                      await controller.updateConversationSettings(
                        conv,
                        tempPersonaEnabled: true,
                        tempPersonaId: picked == '__none__' ? null : picked,
                      );
                      if (context.mounted) setState(() {});
                    },
                  ),
                  const SizedBox(height: 14),
                  _label('回答要求（仅本对话）'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用临时回答要求'),
                    subtitle: Text(
                      conv.tempRequirementEnabled
                          ? '将覆盖全局回答要求'
                          : '使用全局回答要求：${controller.data.settings.globalRequirement.isEmpty ? '未设置' : '已设置'}',
                      style: theme.textTheme.bodySmall,
                    ),
                    value: conv.tempRequirementEnabled,
                    onChanged: (v) async {
                      await controller.updateConversationSettings(
                        conv,
                        tempRequirementEnabled: v,
                        tempRequirement: _requirement.text,
                      );
                      if (context.mounted) setState(() {});
                    },
                  ),
                  if (conv.tempRequirementEnabled) ...[
                    TextField(
                      controller: _requirement,
                      maxLines: 4,
                      minLines: 2,
                      decoration: const InputDecoration(
                        hintText: '例如：回答简洁，用中文；代码要带注释；先给结论再展开…',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.tonal(
                        onPressed: () async {
                          await controller.updateConversationSettings(
                            conv,
                            tempRequirementEnabled: true,
                            tempRequirement: _requirement.text,
                          );
                          if (context.mounted) showToast(context, '已保存');
                        },
                        child: const Text('保存要求'),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  _label('功能'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('记忆'),
                    subtitle: const Text('在系统提示词中加入长期记忆，并允许模型读写 memory.json'),
                    value: conv.useMemory,
                    onChanged: (v) async {
                      await controller.updateConversationSettings(conv, useMemory: v);
                      if (context.mounted) setState(() {});
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('文件工具'),
                    subtitle: const Text('允许模型在工作区读写简单文本文件'),
                    value: conv.useFiles,
                    onChanged: (v) async {
                      await controller.updateConversationSettings(conv, useFiles: v);
                      if (context.mounted) setState(() {});
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('联网搜索'),
                    subtitle: const Text('允许模型搜索网页、读取网页和生成带来源的 AI 答案'),
                    value: conv.useWeb,
                    onChanged: (v) async {
                      await controller.updateConversationSettings(conv, useWeb: v);
                      if (context.mounted) setState(() {});
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6, top: 4),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );

  Widget _row({
    required String title,
    String? subtitle,
    bool selected = false,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    return Material(
      color: selected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.4)
          : theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 20,
                color: selected
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.bodyMedium),
                    if (subtitle != null)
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
              if (trailing != null) trailing,
            ],
          ),
        ),
      ),
    );
  }
}

Future<({String provider, String model})?> showModelPickerSheet(
  BuildContext context,
  ChatController controller,
  Conversation conv,
) async {
  final result = await showModalBottomSheet<({String provider, String model})>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ModelSheet(
      providers: controller.data.settings.providers,
      selectedProviderId: conv.providerId,
      selectedModel: conv.model,
    ),
  );
  return result;
}

class _ModelSheet extends StatelessWidget {
  const _ModelSheet({
    required this.providers,
    required this.selectedProviderId,
    required this.selectedModel,
  });
  final List<Provider> providers;
  final String? selectedProviderId;
  final String? selectedModel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择模型',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: providers.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('还没有配置服务商'),
                    )
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        for (final p in providers) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
                            child: Text(
                              p.name,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                          if (p.models.isEmpty)
                            ListTile(
                              dense: true,
                              title: Text(
                                p.model.isEmpty ? '（未设置模型）' : p.model,
                              ),
                              enabled: p.model.isNotEmpty,
                              onTap: p.model.isEmpty
                                  ? null
                                  : () => Navigator.pop(context, (
                                      provider: p.id,
                                      model: p.model,
                                    )),
                            )
                          else
                            for (final m in p.models)
                              ListTile(
                                dense: true,
                                leading: Icon(
                                  p.id == selectedProviderId &&
                                          m == selectedModel
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_unchecked,
                                  size: 20,
                                ),
                                title: Text(m),
                                onTap: () => Navigator.pop(context, (
                                  provider: p.id,
                                  model: m,
                                )),
                              ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<String?> showPersonaPicker(
  BuildContext context,
  ChatController controller, {
  bool allowNone = false,
  String? selectedId,
}) async {
  final result = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择人设',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            if (allowNone)
              ListTile(
                leading: Icon(
                  selectedId == null
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: const Text('不使用人设'),
                onTap: () => Navigator.pop(ctx, '__none__'),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (controller.data.personas.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('还没有人设，可在「设置 → 人设」中创建'),
                    ),
                  for (final p in controller.data.personas)
                    ListTile(
                      leading: Icon(
                        selectedId == p.id
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                      ),
                      title: Text(p.name),
                      subtitle: p.systemPrompt.isEmpty
                          ? null
                          : Text(
                              p.systemPrompt,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onTap: () => Navigator.pop(ctx, p.id),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
  return result;
}
