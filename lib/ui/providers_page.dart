import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart' hide Provider;
import 'package:url_launcher/url_launcher.dart';

import '../models.dart';
import '../secrets.dart';
import '../subscription_auth.dart';
import '../state.dart';
import 'common.dart';

class ProvidersPage extends StatelessWidget {
  const ProvidersPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final providers = controller.data.settings.providers;
    return Scaffold(
      appBar: AppBar(title: const Text('服务商')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, controller, null),
        icon: const Icon(Icons.add_rounded),
        label: const Text('添加服务商'),
      ),
      body: providers.isEmpty
          ? EmptyState(
              icon: Icons.hub_outlined,
              title: '还没有服务商',
              subtitle: '添加任意 OpenAI 兼容接口：\nDeepSeek、OpenAI、硅基流动、OpenRouter、本地 Ollama / LM Studio 等',
              action: FilledButton.icon(
                onPressed: () => _edit(context, controller, null),
                icon: const Icon(Icons.add_rounded),
                label: const Text('添加服务商'),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
              children: [
                for (final p in providers)
                  SettingCard(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Icon(
                            p.id == controller.data.settings.activeProviderId
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: p.id ==
                                    controller.data.settings.activeProviderId
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: InkWell(
                              onTap: () async {
                                await controller.setActiveProvider(p.id);
                                if (context.mounted) showToast(context, '默认服务商已切换');
                              },
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    p.name,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyLarge
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    p.baseUrl.isEmpty ? '未填写 Base URL' : p.baseUrl,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                  const SizedBox(height: 4),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      if (p.model.isNotEmpty)
                                        Pill(p.model, icon: Icons.bolt_rounded),
                                      if (p.authMode == 'openai-oauth')
                                        const Pill('ChatGPT 订阅', icon: Icons.mic_rounded),
                                      if (p.authMode == 'claude-oauth')
                                        const Pill('Claude 订阅', icon: Icons.psychology_outlined),
                                      if (p.format == 'anthropic' &&
                                          p.authMode == 'apiKey')
                                        const Pill('Claude 原生'),
                                      if (p.apiKey.isEmpty &&
                                          p.authMode == 'apiKey')
                                        Pill(
                                          '未填 API Key',
                                          color: Theme.of(context).colorScheme.error,
                                        ),
                                      if (!p.toolsEnabled)
                                        const Pill('工具关闭'),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                          PopupMenuButton<String>(
                            onSelected: (v) => _onAction(
                              context,
                              controller,
                              p,
                              v,
                            ),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'edit', child: Text('编辑')),
                              PopupMenuItem(value: 'test', child: Text('获取模型列表')),
                              PopupMenuItem(value: 'clearKey', child: Text('清除 API Key')),
                              PopupMenuItem(value: 'delete', child: Text('删除')),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: Text(
                    '提示：所有 API Key 统一保存在本机 key.json 中，同步时随版本库的 key.json 加密同步到其他设备；界面不再回显已保存的 Key。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Future<void> _onAction(
    BuildContext context,
    ChatController controller,
    Provider p,
    String action,
  ) async {
    switch (action) {
      case 'edit':
        await _edit(context, controller, p);
        break;
      case 'test':
        await _fetchModels(context, controller, p);
        break;
      case 'clearKey':
        final ok = await confirmDialog(
          context,
          title: '清除 API Key',
          message: '确定清除「${p.name}」保存在 key.json 中的 API Key 吗？',
          confirmText: '清除',
          destructive: true,
        );
        if (!ok) return;
        await controller.secrets.delete(SecretStore.providerKey(p.id));
        await controller.refreshProviderKeyStatus(p.id);
        final refreshed = p.clone()..apiKey = '';
        await controller.saveProvider(refreshed);
        if (context.mounted) showToast(context, '已清除 API Key');
        break;
      case 'delete':
        final ok = await confirmDialog(
          context,
          title: '删除服务商',
          message: '确定删除「${p.name}」吗？',
          confirmText: '删除',
          destructive: true,
        );
        if (ok) {
          await controller.deleteProvider(p);
        }
        break;
    }
  }

  Future<void> _fetchModels(
    BuildContext context,
    ChatController controller,
    Provider p,
  ) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final models = await controller.fetchModels(p);
      if (!context.mounted) return;
      Navigator.of(context).pop();
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _ModelsResultSheet(
          models: models,
          onPick: (m) async {
            final updated = p.clone()..models = models..model = m;
            await controller.saveProvider(updated);
            if (context.mounted) {
              Navigator.of(context).pop();
              showToast(context, '已选择 $m');
            }
          },
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      Navigator.of(context).pop();
      showToast(context, e.toString(), error: true);
    }
  }

  Future<void> _edit(
    BuildContext context,
    ChatController controller,
    Provider? existing,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProviderEditPage(existing: existing),
      ),
    );
    if (existing != null) {
      await controller.refreshProviderKeyStatus(existing.id);
    }
  }
}

class _ModelsResultSheet extends StatelessWidget {
  const _ModelsResultSheet({required this.models, required this.onPick});
  final List<String> models;
  final void Function(String model) onPick;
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
                      '获取到 ${models.length} 个模型',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            if (models.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('接口返回了空的模型列表'),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: models.length,
                  itemBuilder: (_, i) => ListTile(
                    dense: true,
                    title: Text(models[i]),
                    onTap: () => onPick(models[i]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class ProviderEditPage extends StatefulWidget {
  const ProviderEditPage({super.key, this.existing});
  final Provider? existing;

  @override
  State<ProviderEditPage> createState() => _ProviderEditPageState();
}

class _ProviderEditPageState extends State<ProviderEditPage> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _apiKey;
  late final TextEditingController _model;
  late final TextEditingController _modelsText;
  late bool _toolsEnabled;
  bool _testing = false;
  late String _format;
  late String _authMode;
  String? _signedInLabel;
  bool _loginBusy = false;
  Completer<void>? _loginCancel;
  bool _hasStoredKey = false;
  bool _editingKey = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? '');
    _baseUrl = TextEditingController(text: e?.baseUrl ?? '');
    // 已保存的 API Key 不回显；输入框只用于重新设置。
    _apiKey = TextEditingController();
    _model = TextEditingController(text: e?.model ?? '');
    _modelsText = TextEditingController(text: e?.models.join('\n') ?? '');
    _toolsEnabled = e?.toolsEnabled ?? true;
    _format = e?.format ?? 'openai';
    _authMode = e?.authMode ?? 'apiKey';
    _hasStoredKey = e != null && e.apiKey.trim().isNotEmpty;
    _loadLoginLabel();
    if (e != null && e.apiKey.trim().isEmpty) {
      final controller = context.read<ChatController>();
      controller.secrets.read(SecretStore.providerKey(e.id)).then((key) {
        if (mounted) {
          setState(() => _hasStoredKey = key != null && key.trim().isNotEmpty);
        }
      });
    }
  }

  Future<void> _loadLoginLabel() async {
    final controller = context.read<ChatController>();
    final label = await controller.subscriptionLabel(_authMode);
    if (mounted) setState(() => _signedInLabel = label);
  }

  @override
  void dispose() {
    if (_loginCancel != null && !_loginCancel!.isCompleted) {
      _loginCancel!.complete();
    }
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _model.dispose();
    _modelsText.dispose();
    super.dispose();
  }

  Provider _collect() {
    final existing = widget.existing;
    final provider = existing?.clone() ?? Provider(id: newId(), name: '', baseUrl: '');
    provider.name = _name.text.trim().isEmpty ? '未命名服务' : _name.text.trim();
    provider.baseUrl = _baseUrl.text.trim();
    // 没有重新输入时保留原 API Key（来自 key.json）。
    final typedKey = _apiKey.text.trim();
    if (typedKey.isNotEmpty) {
      provider.apiKey = typedKey;
    }
    provider.model = _model.text.trim();
    provider.models = _modelsText.text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (provider.model.isNotEmpty && !provider.models.contains(provider.model)) {
      provider.models.insert(0, provider.model);
    }
    provider.toolsEnabled = _toolsEnabled;
    provider.format = _format;
    provider.authMode = _authMode;
    return provider;
  }

  Future<void> _save() async {
    final controller = context.read<ChatController>();
    final provider = _collect();
    if (provider.baseUrl.isEmpty) {
      if (_authMode == 'openai-oauth') {
        provider.baseUrl = 'https://chatgpt.com/backend-api/codex';
      } else if (_format == 'anthropic' || _authMode == 'claude-oauth') {
        provider.baseUrl = 'https://api.anthropic.com';
      } else {
        showToast(context, '请填写 Base URL', error: true);
        return;
      }
    }
    if (provider.apiKey.isEmpty &&
        _authMode == 'apiKey') {
      provider.apiKey = '';
    }
    await controller.saveProvider(provider);
    if (context.mounted) {
      showToast(context, '已保存');
      Navigator.pop(context);
    }
  }

  Future<void> _fetchModels() async {
    final controller = context.read<ChatController>();
    final provider = _collect();
    if (provider.baseUrl.isEmpty) {
      showToast(context, '请先填写 Base URL', error: true);
      return;
    }
    setState(() => _testing = true);
    try {
      final models = await controller.fetchModels(provider);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _modelsText.text = models.join('\n');
        if (_model.text.trim().isEmpty && models.isNotEmpty) {
          _model.text = models.first;
        }
      });
      showToast(context, '获取到 ${models.length} 个模型');
    } catch (e) {
      if (!mounted) return;
      setState(() => _testing = false);
      showToast(context, e.toString(), error: true);
    }
  }

  Future<void> _loginSubscription() async {
    if (_loginBusy) return;
    final controller = context.read<ChatController>();
    final isOpenAi = _authMode == 'openai-oauth';
    setState(() => _loginBusy = true);
    try {
      if (isOpenAi) {
        final login = controller.startOpenAiLogin();
        _loginCancel = Completer<void>();
        final callback = controller.openAiCallbackReceiver(
          login.state,
          cancel: _loginCancel!.future,
        );
        await launchUrl(
          Uri.parse(login.authorizeUrl),
          mode: LaunchMode.externalApplication,
        );
        final code = await callback;
        await controller.completeOpenAiLogin(
          code: code,
          verifier: login.verifier,
        );
      } else {
        final login = controller.startClaudeLogin();
        final opened = await launchUrl(
          Uri.parse(login.authorizeUrl),
          mode: LaunchMode.externalApplication,
        );
        if (!opened) {
          throw OAuthException('无法打开浏览器，请手动访问登录地址');
        }
        if (!mounted) return;
        final pasted = await textInputDialog(
          context,
          title: '粘贴 Claude 授权码',
          description:
              '已在浏览器打开 Claude 登录页。授权后复制页面显示的授权码并粘贴到这里。',
          hint: 'code#state',
          requiredField: true,
          confirmText: '完成登录',
        );
        if (pasted == null) return;
        await controller.completeClaudeLogin(
          pasted: pasted,
          verifier: login.verifier,
          state: login.state,
        );
      }
      await _loadLoginLabel();
      if (mounted) {
        showToast(context, '已登录订阅账号');
        final provider = _collect();
        provider.format = _format;
        provider.authMode = _authMode;
        await controller.saveProvider(provider);
      }
    } catch (e) {
      if (mounted) showToast(context, '$e', error: true);
    } finally {
      _loginCancel = null;
      if (mounted) setState(() => _loginBusy = false);
    }
  }

  /// 登录进行中时显示取消按钮。
  void _cancelLogin() {
    if (_loginCancel != null && !_loginCancel!.isCompleted) {
      _loginCancel!.complete();
    }
    if (mounted) setState(() => _loginBusy = false);
  }

  Future<void> _signOutSubscription() async {
    final controller = context.read<ChatController>();
    await controller.signOutSubscription(_authMode);
    await _loadLoginLabel();
    if (mounted) showToast(context, '已退出订阅登录');
  }

  static const _presets = <String, String>{
    'DeepSeek': 'https://api.deepseek.com',
    'OpenAI': 'https://api.openai.com',
    'Claude': 'https://api.anthropic.com',
    '硅基流动': 'https://api.siliconflow.cn',
    'OpenRouter': 'https://openrouter.ai/api',
    'Ollama (本地)': 'http://127.0.0.1:11434',
    'LM Studio (本地)': 'http://127.0.0.1:1234',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? '添加服务商' : '编辑服务商'),
        actions: [
          TextButton(onPressed: _save, child: const Text('保存')),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          if (widget.existing == null) ...[
            Text(
              '快速填入',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final entry in _presets.entries)
                  ActionChip(
                    label: Text(entry.key),
                    onPressed: () {
                      setState(() {
                        if (_name.text.trim().isEmpty) _name.text = entry.key;
                        _baseUrl.text = entry.value;
                        if (entry.key == 'Claude') {
                          _format = 'anthropic';
                          _model.text =
                              'claude-sonnet-4-5';
                          _modelsText.text =
                              'claude-sonnet-4-5\nclaude-opus-4-1\nclaude-haiku-4-5';
                        }
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: '名称',
              hintText: '例如：DeepSeek',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _baseUrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Base URL',
              hintText: 'https://api.deepseek.com',
              helperText:
                  '填写服务根地址即可，程序会自动补全 /v1/chat/completions 或 /v1/messages（也支持直接填完整接口地址）。'
                  'Claude 原生接口填 https://api.anthropic.com；ChatGPT 订阅填 https://chatgpt.com/backend-api/codex',
              helperMaxLines: 3,
            ),
          ),
          const SizedBox(height: 12),
          Text('接口格式', style: theme.textTheme.labelMedium),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'openai', label: Text('OpenAI 兼容')),
              ButtonSegment(value: 'anthropic', label: Text('Claude 原生')),
            ],
            selected: {_format},
            showSelectedIcon: false,
            onSelectionChanged: (v) {
              setState(() {
                _format = v.first;
                if (_format == 'anthropic' && _authMode == 'openai-oauth') {
                  _authMode = 'apiKey';
                }
                if (_format == 'anthropic' && _baseUrl.text.trim().isEmpty) {
                  _baseUrl.text = 'https://api.anthropic.com';
                }
                _loadLoginLabel();
              });
            },
          ),
          const SizedBox(height: 12),
          Text('鉴权方式', style: theme.textTheme.labelMedium),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'apiKey', label: Text('API Key')),
              ButtonSegment(value: 'openai-oauth', label: Text('ChatGPT 订阅')),
              ButtonSegment(value: 'claude-oauth', label: Text('Claude 订阅')),
            ],
            selected: {_authMode},
            showSelectedIcon: false,
            onSelectionChanged: (v) {
              setState(() {
                _authMode = v.first;
                if (_authMode == 'claude-oauth') {
                  _format = 'anthropic';
                  if (_baseUrl.text.trim().isEmpty) {
                    _baseUrl.text = 'https://api.anthropic.com';
                  }
                } else if (_authMode == 'openai-oauth') {
                  _format = 'openai';
                  if (_baseUrl.text.trim().isEmpty) {
                    _baseUrl.text = 'https://chatgpt.com/backend-api/codex';
                  }
                }
                _loadLoginLabel();
              });
            },
          ),
          if (_authMode != 'apiKey') ...[
            const SizedBox(height: 10),
            SettingCard(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _signedInLabel == null
                          ? '尚未登录'
                          : '已登录：$_signedInLabel',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _loginBusy ? null : _loginSubscription,
                          icon: const Icon(Icons.login_rounded, size: 18),
                          label: Text(_signedInLabel == null ? '登录订阅账号' : '重新登录'),
                        ),
                        if (_loginBusy && _authMode == 'openai-oauth')
                          TextButton(
                            onPressed: _cancelLogin,
                            child: const Text('取消登录'),
                          ),
                        if (_signedInLabel != null)
                          TextButton(
                            onPressed: _loginBusy ? null : _signOutSubscription,
                            child: const Text('退出登录'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _authMode == 'openai-oauth'
                          ? '使用 ChatGPT Plus / Pro 订阅额度（与 Codex CLI 相同的 OAuth 公共客户端）。订阅登录令牌只保存在本机 key.json 中，不会进入同步。'
                          : '使用 Claude Pro / Max 订阅额度（与 Claude Code 相同的 OAuth）。登录时在浏览器页面授权后，把页面显示的授权码粘贴回来。订阅登录令牌只保存在本机 key.json 中，不会进入同步。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            const SizedBox(height: 12),
            if (_hasStoredKey && !_editingKey)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.key_rounded),
                title: const Text('API Key 已设置'),
                subtitle: const Text('已保存在本机 key.json，不再显示内容；需要更换时点右侧按钮'),
                trailing: TextButton(
                  onPressed: () => setState(() => _editingKey = true),
                  child: const Text('重新设置'),
                ),
              )
            else ...[
              TextField(
                controller: _apiKey,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: _hasStoredKey ? '新的 API Key' : 'API Key',
                  hintText: _hasStoredKey
                      ? '输入新的 Key 后保存即替换原 Key'
                      : 'sk-…（本地模型可留空）',
                  helperText: _hasStoredKey
                      ? '留空保存不会清除已设置的 Key；要清除请在服务商列表里操作'
                      : null,
                  helperMaxLines: 2,
                ),
              ),
              if (_hasStoredKey)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() {
                      _editingKey = false;
                      _apiKey.clear();
                    }),
                    child: const Text('取消'),
                  ),
                ),
            ],
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _model,
                  decoration: const InputDecoration(
                    labelText: '默认模型',
                    hintText: 'deepseek-chat',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: OutlinedButton(
                  onPressed: _testing ? null : _fetchModels,
                  child: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('获取模型'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _modelsText,
            maxLines: 5,
            minLines: 3,
            decoration: const InputDecoration(
              labelText: '可用模型（每行一个）',
              hintText: 'deepseek-chat\ndeepseek-reasoner',
              helperText: '点「获取模型」会从接口拉取并填入这里；也可以手动填写',
              helperMaxLines: 3,
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('启用工具调用'),
            subtitle: const Text('让模型使用记忆读写与工作区文件工具；不支持 function calling 的服务请关闭'),
            value: _toolsEnabled,
            onChanged: (v) => setState(() => _toolsEnabled = v),
          ),
          const SizedBox(height: 8),
          Text(
            '接口地址示例：\n'
            'https://api.deepseek.com → https://api.deepseek.com/v1/chat/completions\n'
            'https://openrouter.ai/api → https://openrouter.ai/api/v1/chat/completions\n'
            'http://192.168.1.10:11434 → http://192.168.1.10:11434/v1/chat/completions',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          if (widget.existing == null)
            FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.check_rounded),
              label: const Text('保存服务商'),
            ),
        ],
      ),
    );
  }
}
