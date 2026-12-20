import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../secrets.dart';
import '../state.dart';
import 'common.dart';

/// 联网搜索设置：AnySearch API Key。留空时走匿名额度。
class WebSearchPage extends StatefulWidget {
  const WebSearchPage({super.key});

  @override
  State<WebSearchPage> createState() => _WebSearchPageState();
}

class _WebSearchPageState extends State<WebSearchPage> {
  final _key = TextEditingController();
  bool _obscure = true;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final controller = context.read<ChatController>();
    final saved = await controller.secrets.read(SecretStore.anySearchKey);
    if (!mounted) return;
    setState(() {
      _key.text = saved ?? '';
      _loading = false;
    });
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final controller = context.read<ChatController>();
    setState(() => _saving = true);
    final value = _key.text.trim();
    if (value.isEmpty) {
      await controller.secrets.delete(SecretStore.anySearchKey);
    } else {
      await controller.secrets.write(SecretStore.anySearchKey, value);
    }
    if (!mounted) return;
    setState(() => _saving = false);
    showToast(context, value.isEmpty ? '已清除 Key，将使用匿名额度' : '已保存 AnySearch API Key');
  }

  Future<void> _openConsole() async {
    final uri = Uri.parse('https://anysearch.com');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) showToast(context, '无法打开浏览器，请手动访问 anysearch.com', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('联网搜索')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                const SectionTitle('AnySearch', subtitle: 'AI 工具 search-web / search-aiweb 的搜索服务'),
                SettingCard(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _key,
                          obscureText: _obscure,
                          autofillHints: const [AutofillHints.password],
                          decoration: InputDecoration(
                            labelText: 'AnySearch API Key（可选）',
                            hintText: 'as_sk_... 留空则使用匿名额度',
                            suffixIcon: IconButton(
                              tooltip: _obscure ? '显示' : '隐藏',
                              icon: Icon(
                                _obscure
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () => setState(() => _obscure = !_obscure),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '留空时直接使用 AnySearch 的匿名免费额度（按 IP 计算，每日有限额，额满后需等次日 00:00 UTC 重置）。\n'
                          '在 anysearch.com 注册后，可在控制台的 API Keys 页面创建 Key 并填在这里，使用账号额度。Key 只保存在本机的系统安全存储中，不会写入同步包。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            height: 1.55,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            FilledButton.icon(
                              onPressed: _saving ? null : _save,
                              icon: const Icon(Icons.save_outlined, size: 18),
                              label: Text(_saving ? '保存中…' : '保存'),
                            ),
                            const SizedBox(width: 8),
                            TextButton(
                              onPressed: _saving ? null : _openConsole,
                              child: const Text('打开 anysearch.com'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SectionTitle('工具说明'),
                SettingCard(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          leading: Icon(Icons.search_rounded, size: 20),
                          title: Text('search-web'),
                          subtitle: Text('通用网页搜索，可返回标题、链接、摘要和正文片段'),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          leading: Icon(Icons.article_outlined, size: 20),
                          title: Text('read-web'),
                          subtitle: Text('读取一个网页的标题与清洗后的正文'),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          leading: Icon(Icons.auto_awesome_outlined, size: 20),
                          title: Text('search-aiweb'),
                          subtitle: Text('先搜索多个网页，再由当前对话模型生成带引用的答案'),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                  child: Text(
                    '这些工具在「对话设置 → 功能 → 联网搜索」中按对话开关；还需要在服务商设置里允许工具调用。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
