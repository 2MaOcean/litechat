import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../secrets.dart';
import '../state.dart';
import 'common.dart';
import 'memory_page.dart';
import 'personas_page.dart';
import 'providers_page.dart';
import 'sync_page.dart';
import 'image_settings_page.dart';
import 'web_search_page.dart';
import 'workspace_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final theme = Theme.of(context);
    final settings = controller.data.settings;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SectionTitle('模型', subtitle: '自定义 Base URL、API Key 与模型'),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.hub_outlined),
              title: const Text('服务商'),
              subtitle: Text(
                settings.providers.isEmpty
                    ? '还没有配置，点击添加 OpenAI 兼容服务'
                    : '${settings.providers.length} 个服务商 · 当前 ${controller.activeProvider?.name ?? '未选择'}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (settings.providers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
              onTap: () => _push(context, const ProvidersPage()),
            ),
          ),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.theater_comedy_outlined),
              title: const Text('人设'),
              subtitle: Text(
                settings.globalPersonaId == null
                    ? '未设置全局人设'
                    : '全局：${controller.data.personaById(settings.globalPersonaId)?.name ?? '（已删除）'}',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _push(context, const PersonasPage()),
            ),
          ),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.rule_rounded),
              title: const Text('全局回答要求'),
              subtitle: Text(
                settings.globalRequirement.isEmpty
                    ? '未设置（可规定回答风格、格式等）'
                    : settings.globalRequirement,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _editRequirement(context, controller),
            ),
          ),
          const SectionTitle('数据', subtitle: '记忆与工作区文件随对话一起加密同步'),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.memory_rounded),
              title: const Text('长期记忆'),
              subtitle: Text('${controller.data.memories.length} 条 · memory.json'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _push(context, const MemoryPage()),
            ),
          ),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.folder_copy_outlined),
              title: const Text('工作区文件'),
              subtitle: Text(
                '${controller.data.files.length} 个文件 · 文本可编辑，图片/音频/PDF ≤10MB 可同步',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _push(context, const WorkspacePage()),
            ),
          ),
          const SectionTitle(
            '上下文与语音',
            subtitle: '自动压缩较早的上下文、语音识别与朗读',
          ),
          SettingCard(
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动压缩上下文'),
                  subtitle: Text(
                    '当前分支上下文超过约 ${settings.contextAutoCompressChars} 字符时，'
                    '生成回复前自动把较早的消息压缩成摘要',
                  ),
                  value: settings.contextAutoCompress,
                  onChanged: (v) async {
                    controller.data.settings.contextAutoCompress = v;
                    await controller.saveSettings();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动压缩阈值（字符）'),
                  subtitle: Text('${settings.contextAutoCompressChars} 字符'),
                  onTap: () async {
                    final text = await textInputDialog(
                      context,
                      title: '自动压缩阈值',
                      description: '当当前分支消息内容总长度超过这个值（字符）时自动压缩。',
                      initial: '${settings.contextAutoCompressChars}',
                      confirmText: '保存',
                    );
                    if (text == null) return;
                    final value = int.tryParse(text.trim());
                    if (value == null || value < 2000) {
                      if (context.mounted) {
                        showToast(context, '请输入不小于 2000 的整数', error: true);
                      }
                      return;
                    }
                    controller.data.settings.contextAutoCompressChars = value;
                    await controller.saveSettings();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动朗读回复'),
                  subtitle: const Text('生成完成后自动读出助手回复（使用系统语音合成）'),
                  value: settings.voiceAutoSpeak,
                  onChanged: (v) async {
                    controller.data.settings.voiceAutoSpeak = v;
                    await controller.saveSettings();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('语音识别后自动发送'),
                  subtitle: const Text('听写结束后自动发送识别出的文字；关闭后只填入输入框'),
                  value: settings.voiceAutoSend,
                  onChanged: (v) async {
                    controller.data.settings.voiceAutoSend = v;
                    await controller.saveSettings();
                  },
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 10, top: 2),
                  child: Text(
                    '语音使用系统的语音识别与语音合成服务，具体支持情况取决于设备和是否需要联网。'
                    '录音会作为音频附件发送，需要模型支持音频输入。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SectionTitle(
            '生图',
            subtitle: 'Gemini 或 OpenAI 兼容的图像生成接口',
          ),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.image_outlined),
              title: const Text('图像生成'),
              subtitle: Text(
                '${settings.imageProvider == 'gemini' ? 'Gemini' : 'OpenAI 兼容'}'
                ' · ${settings.imageModel.isEmpty ? '默认模型' : settings.imageModel}',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _push(context, const ImageSettingsPage()),
            ),
          ),
          const SectionTitle(
            '联网搜索',
            subtitle: 'AI 工具的网页搜索与读取（AnySearch）',
          ),
          SettingCard(
            child: FutureBuilder<String?>(
              future: controller.secrets.read(SecretStore.anySearchKey),
              builder: (context, snapshot) {
                final hasKey = (snapshot.data ?? '').trim().isNotEmpty;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const _SettingIcon(Icons.travel_explore_rounded),
                  title: const Text('AnySearch'),
                  subtitle: Text(
                    hasKey ? '已配置 API Key · 使用账号额度' : '未配置 Key · 使用匿名额度',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => _push(context, const WebSearchPage()),
                );
              },
            ),
          ),
          const SectionTitle(
            '同步',
            subtitle: '多端同步到 NAS（WebDAV）或 OneDrive，密码加密',
          ),
          SettingCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const _SettingIcon(Icons.sync_rounded),
              title: const Text('同步与导入导出'),
              subtitle: Text(
                settings.syncBackend == 'onedrive' ? 'OneDrive' : 'WebDAV',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _push(context, const SettingsSyncPage()),
            ),
          ),
          const SectionTitle('外观'),
          SettingCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('主题'),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'system',
                        icon: Icon(Icons.brightness_auto_rounded, size: 18),
                        label: Text('跟随系统'),
                      ),
                      ButtonSegment(
                        value: 'light',
                        icon: Icon(Icons.light_mode_outlined, size: 18),
                        label: Text('浅色'),
                      ),
                      ButtonSegment(
                        value: 'dark',
                        icon: Icon(Icons.dark_mode_outlined, size: 18),
                        label: Text('深色'),
                      ),
                    ],
                    selected: {settings.themeMode},
                    showSelectedIcon: false,
                    style: ButtonStyle(
                      textStyle: WidgetStateProperty.all(
                        const TextStyle(fontSize: 12.5),
                      ),
                    ),
                    onSelectionChanged: (value) async {
                      controller.data.settings.themeMode = value.first;
                      await controller.saveSettings();
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Center(
            child: Text(
              'LiteChat · 本地优先 · 端到端加密同步包',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _push(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }

  Future<void> _editRequirement(
    BuildContext context,
    ChatController controller,
  ) async {
    final text = await textInputDialog(
      context,
      title: '全局回答要求',
      initial: controller.data.settings.globalRequirement,
      hint: '例如：用简洁的中文回答，先给结论，代码要带注释',
      maxLines: 5,
      description: '会注入到所有对话的系统提示词中；在单个对话中可设置临时回答要求覆盖它。',
    );
    if (text == null) return;
    controller.data.settings.globalRequirement = text.trim();
    await controller.saveSettings();
    if (context.mounted) showToast(context, '已保存');
  }
}

class _SettingIcon extends StatelessWidget {
  const _SettingIcon(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 19, color: theme.colorScheme.primary),
    );
  }
}
