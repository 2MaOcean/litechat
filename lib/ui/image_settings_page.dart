import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../secrets.dart';
import '../state.dart';
import 'common.dart';

/// 生图设置：选择接口（Gemini / OpenAI 兼容）、Base URL、模型与 API Key。
class ImageSettingsPage extends StatefulWidget {
  const ImageSettingsPage({super.key});

  @override
  State<ImageSettingsPage> createState() => _ImageSettingsPageState();
}

class _ImageSettingsPageState extends State<ImageSettingsPage> {
  final _baseUrl = TextEditingController();
  final _model = TextEditingController();
  final _key = TextEditingController();
  bool _obscure = true;
  bool _loaded = false;
  bool _saving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _load();
  }

  Future<void> _load() async {
    final c = context.read<ChatController>();
    final s = c.data.settings;
    _baseUrl.text = s.imageBaseUrl;
    _model.text = s.imageModel;
    final key = await c.secrets.read(SecretStore.imageApiKey);
    if (mounted) {
      setState(() {
        _key.text = key ?? '';
      });
    }
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final c = context.read<ChatController>();
    setState(() => _saving = true);
    final key = _key.text.trim();
    if (key.isEmpty) {
      await c.secrets.delete(SecretStore.imageApiKey);
    } else if (key != (await c.secrets.read(SecretStore.imageApiKey))) {
      await c.secrets.write(SecretStore.imageApiKey, key);
    }
    c.data.settings.imageBaseUrl = _baseUrl.text.trim();
    c.data.settings.imageModel = _model.text.trim();
    await c.saveSettings();
    await c.refreshImageAvailability();
    if (!mounted) return;
    setState(() => _saving = false);
    showToast(context, '已保存生图设置');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<ChatController>();
    final s = c.data.settings;
    final theme = Theme.of(context);
    final isGemini = s.imageProvider == 'gemini';
    return Scaffold(
      appBar: AppBar(title: const Text('生图')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const SectionTitle(
            '接口',
            subtitle: 'Gemini 原生接口，或 OpenAI 兼容的 images/generations 接口',
          ),
          SettingCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'gemini', label: Text('Gemini')),
                      ButtonSegment(value: 'openai', label: Text('OpenAI 兼容')),
                    ],
                    selected: {s.imageProvider == 'gemini' ? 'gemini' : 'openai'},
                    showSelectedIcon: false,
                    onSelectionChanged: (v) async {
                      c.data.settings.imageProvider = v.first;
                      await c.saveSettings();
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _baseUrl,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      labelText: 'Base URL（可选）',
                      hintText: isGemini
                          ? 'https://generativelanguage.googleapis.com'
                          : 'https://api.openai.com',
                      helperText: isGemini
                          ? '留空使用 Gemini 官方地址；可填反向代理地址'
                          : '留空使用 OpenAI；可填任意兼容 /v1 的地址',
                      helperMaxLines: 2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _model,
                    decoration: InputDecoration(
                      labelText: '模型',
                      hintText: isGemini
                          ? 'gemini-2.5-flash-image'
                          : 'gpt-image-1',
                      helperText: isGemini
                          ? '默认 gemini-2.5-flash-image（Nano Banana）；也可填 gemini-2.0-flash-preview-image-generation 等'
                          : '例如 gpt-image-1、dall-e-3 或你的服务商提供的图像模型',
                      helperMaxLines: 2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _key,
                    obscureText: _obscure,
                    decoration: InputDecoration(
                      labelText: 'API Key',
                      hintText: isGemini ? 'AIza...' : 'sk-...',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: const Icon(Icons.save_outlined, size: 18),
                        label: Text(_saving ? '保存中…' : '保存'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '生图 Key 只保存在本机系统安全存储中，不会写入同步包。\n'
                    'Gemini 需要在 Google AI Studio 创建 API Key；生成图片的模型需支持图片输出。\n'
                    'OpenAI 兼容接口支持返回 b64_json 或图片 URL。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
