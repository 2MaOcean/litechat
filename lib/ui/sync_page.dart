import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../secrets.dart';
import '../sync_pack.dart';
import '../state.dart';
import '../sync/onedrive_auth.dart';
import '../sync/onedrive_web.dart';
import 'common.dart';
import 'onedrive_login_page.dart';

class SettingsSyncPage extends StatefulWidget {
  const SettingsSyncPage({super.key});

  @override
  State<SettingsSyncPage> createState() => _SettingsSyncPageState();
}

class _SettingsSyncPageState extends State<SettingsSyncPage> {
  final TextEditingController _webDavUrl = TextEditingController();
  final TextEditingController _webDavUser = TextEditingController();
  final TextEditingController _webDavPassword = TextEditingController();
  final TextEditingController _fileName = TextEditingController();
  final TextEditingController _clientId = TextEditingController();
  final TextEditingController _tenant = TextEditingController();
  final TextEditingController _syncPassword = TextEditingController();
  bool _showSyncPassword = false;
  bool _loaded = false;
  bool _busy = false;
  bool _syncing = false;
  String _status = '';
  bool _oneDriveSignedIn = false;
  bool _rememberPassword = true;

  DeviceCodeInfo? _deviceCode;
  bool _loggingIn = false;
  bool _loginCancelled = false;
  bool _webLoggingIn = false;
  bool _webLoginPageOpen = false;
  Completer<void>? _webLoginCancel;

  bool get _supportsInAppWebLogin =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _load();
  }

  Future<void> _load() async {
    final controller = context.read<ChatController>();
    final s = controller.data.settings;
    _webDavUrl.text = s.webDavUrl;
    _webDavUser.text = s.webDavUser;
    _fileName.text = s.webDavFileName;
    _clientId.text = s.oneDriveClientId;
    _tenant.text = s.oneDriveTenant;
    _rememberPassword = s.rememberSyncPassword;
    final saved = await controller.secrets.read(SecretStore.syncPasswordKey);
    if (saved != null) {
      _syncPassword.text = saved;
    }
    final signed = await controller.isOneDriveSignedIn();
    if (mounted) {
      setState(() => _oneDriveSignedIn = signed);
    }
  }

  @override
  void dispose() {
    if (_webLoginCancel != null && !_webLoginCancel!.isCompleted) {
      _webLoginCancel!.complete();
    }
    _webDavUrl.dispose();
    _webDavUser.dispose();
    _webDavPassword.dispose();
    _fileName.dispose();
    _clientId.dispose();
    _tenant.dispose();
    _syncPassword.dispose();
    super.dispose();
  }

  ChatController get _controller => context.read<ChatController>();

  Future<void> _saveConfig() async {
    final c = _controller;
    final s = c.data.settings;
    s.webDavUrl = _webDavUrl.text.trim();
    s.webDavUser = _webDavUser.text.trim();
    s.webDavFileName = _fileName.text.trim().isEmpty
        ? 'litechat-sync.lcpk'
        : _fileName.text.trim();
    s.oneDriveClientId = _clientId.text.trim();
    s.oneDriveTenant = _tenant.text.trim().isEmpty ? 'common' : _tenant.text.trim();
    s.rememberSyncPassword = _rememberPassword;
    await c.saveSettings();
    if (_webDavPassword.text.isNotEmpty) {
      await c.secrets.write(SecretStore.webDavPasswordKey, _webDavPassword.text);
      _webDavPassword.clear();
    }
    if (_syncPassword.text.isNotEmpty) {
      await c.syncService.saveSyncPassword(
        _syncPassword.text,
        remember: _rememberPassword,
      );
    } else if (!_rememberPassword) {
      await c.secrets.delete(SecretStore.syncPasswordKey);
    }
    if (mounted) showToast(context, '同步设置已保存');
  }

  Future<void> _saveSecretsAndSync() async {
    final c = _controller;
    final s = c.data.settings;
    s.webDavUrl = _webDavUrl.text.trim();
    s.webDavUser = _webDavUser.text.trim();
    s.webDavFileName = _fileName.text.trim().isEmpty
        ? 'litechat-sync.lcpk'
        : _fileName.text.trim();
    s.oneDriveClientId = _clientId.text.trim();
    s.oneDriveTenant = _tenant.text.trim().isEmpty ? 'common' : _tenant.text.trim();
    s.rememberSyncPassword = _rememberPassword;
    await c.saveSettings();
    if (_webDavPassword.text.isNotEmpty) {
      await c.secrets.write(SecretStore.webDavPasswordKey, _webDavPassword.text);
    }
    final password = _syncPassword.text;
    if (password.isEmpty) {
      showToast(context, '请先设置同步密码', error: true);
      return;
    }
    await c.syncService.saveSyncPassword(password, remember: _rememberPassword);
    await _sync();
  }

  Future<void> _sync() async {
    final password = _syncPassword.text;
    if (password.isEmpty) {
      showToast(context, '请先设置同步密码', error: true);
      return;
    }
    setState(() {
      _syncing = true;
      _status = '正在同步…';
    });
    try {
      final result = await _controller.syncNow(password);
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _status = result.describe();
      });
      showToast(context, result.describe());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _status = '同步失败：$e';
      });
      showToast(context, e.toString(), error: true);
    }
  }

  Future<void> _startLogin() async {
    if (!await _prepareLoginFields()) return;
    final c = _controller;
    setState(() {
      _busy = true;
      _loginCancelled = false;
      _deviceCode = null;
      _status = '正在获取登录码…';
    });
    try {
      final info = await c.startOneDriveLogin();
      if (!mounted) return;
      setState(() {
        _deviceCode = info;
        _busy = false;
        _status = '请在浏览器中输入下方的代码并登录';
      });
      _loginCancelled = false;
      unawaited(_pollLogin(info));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '获取登录码失败：$e';
      });
      showToast(context, e.toString(), error: true);
    }
  }

  Future<void> _pollLogin(DeviceCodeInfo info) async {
    setState(() => _loggingIn = true);
    try {
      await _controller.waitOneDriveLogin(
        info,
        isCancelled: () async => _loginCancelled,
      );
      await _afterLogin();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loggingIn = false;
        _busy = false;
        _status = _loginCancelled ? '已取消登录' : '登录失败：$e';
      });
      if (!_loginCancelled) showToast(context, e.toString(), error: true);
    }
  }

  /// 各种 OneDrive 登录方式成功后的统一收尾：标记已登录并自动同步。
  Future<void> _afterLogin() async {
    if (!mounted) return;
    setState(() {
      _loggingIn = false;
      _webLoggingIn = false;
      _busy = false;
      _oneDriveSignedIn = true;
      _deviceCode = null;
      _webLoginCancel = null;
      _status = 'OneDrive 登录成功';
    });
    showToast(context, 'OneDrive 登录成功');
    if (_syncPassword.text.isNotEmpty) {
      // 登录后自动识别云端同步包并立即同步
      await _sync();
    } else {
      // 如果没有填写密码，尝试读取已记住的同步密码
      final saved = await _controller.syncService.getSyncPassword();
      if (saved != null && saved.isNotEmpty && mounted) {
        _syncPassword.text = saved;
        await _sync();
      }
    }
  }

  /// 保存登录前填写的 client id / tenant。
  Future<bool> _prepareLoginFields() async {
    if (_clientId.text.trim().isEmpty && !hasBuiltInOneDriveApp) {
      showToast(context, '请先填写 Azure 应用（客户端）ID', error: true);
      return false;
    }
    final c = _controller;
    c.data.settings.oneDriveClientId = _clientId.text.trim();
    c.data.settings.oneDriveTenant =
        _tenant.text.trim().isEmpty ? 'common' : _tenant.text.trim();
    c.data.settings.syncBackend = 'onedrive';
    await c.saveSettings();
    return true;
  }

  /// 图形界面登录：应用内 WebView / 系统浏览器（授权码 + PKCE）。
  Future<void> _startWebLogin() async {
    if (!await _prepareLoginFields()) return;
    setState(() {
      _loggingIn = true;
      _webLoggingIn = true;
      _loginCancelled = false;
      _webLoginCancel = Completer<void>();
      _deviceCode = null;
      _status = '正在打开登录页面…';
    });
    try {
      if (_supportsInAppWebLogin) {
        final login = _controller.startOneDriveWebLogin();
        if (!mounted) return;
        _webLoginPageOpen = true;
        OneDriveWebLoginResult? result;
        try {
          result = await Navigator.of(context).push<OneDriveWebLoginResult>(
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (_) => OneDriveLoginPage(login: login),
            ),
          );
        } finally {
          _webLoginPageOpen = false;
        }
        if (!mounted) return;
        if (result == null || result.code == null) {
          if (result != null && result.useSystemBrowser) {
            await _systemBrowserLogin();
            return;
          }
          setState(() {
            _loggingIn = false;
            _webLoggingIn = false;
            _webLoginCancel = null;
            _loginCancelled = true;
            _status = '已取消登录';
          });
          return;
        }
        await _completeWebLogin(login, result.code!);
      } else {
        await _systemBrowserLogin();
      }
    } on OneDriveCancelled {
      if (!mounted) return;
      setState(() {
        _loggingIn = false;
        _webLoggingIn = false;
        _webLoginCancel = null;
        _loginCancelled = true;
        _status = '已取消登录';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loggingIn = false;
        _webLoggingIn = false;
        _loginCancelled = false;
        _status = '登录失败：$e';
      });
      showToast(context, e.toString(), error: true);
    }
  }

  Future<void> _systemBrowserLogin() async {
    if (!mounted) return;
    setState(() {
      _loggingIn = true;
      _webLoggingIn = true;
      _status = '已打开系统浏览器，请完成 Microsoft 登录…';
    });
    final cancel = _webLoginCancel ??= Completer<void>();
    final result = await startSystemBrowserWebLogin(
      prepare: (redirectUri) async =>
          _controller.startOneDriveWebLogin(redirectUri: redirectUri),
      openBrowser: (uri) =>
          launchUrl(uri, mode: LaunchMode.externalApplication),
      cancel: cancel.future,
    );
    if (!mounted) return;
    await _completeWebLogin(result.login, result.code);
  }

  Future<void> _completeWebLogin(OneDriveWebLogin login, String code) async {
    if (!mounted) return;
    setState(() {
      _webLoggingIn = false;
      _status = '正在验证登录…';
    });
    await _controller.completeOneDriveWebLogin(login: login, code: code);
    await _afterLogin();
  }

  void _cancelWebLogin() {
    if (_webLoginPageOpen) {
      Navigator.of(context).maybePop();
      return;
    }
    final c = _webLoginCancel;
    if (c != null && !c.isCompleted) c.complete();
    if (mounted) {
      setState(() {
        _status = '已取消登录';
        _loggingIn = false;
        _webLoggingIn = false;
      });
    }
  }

  Future<void> _signOut() async {
    final ok = await confirmDialog(
      context,
      title: '退出 OneDrive',
      message: '退出后需要重新登录才能同步到 OneDrive，云端同步包不会被删除。',
      confirmText: '退出',
      destructive: true,
    );
    if (!ok) return;
    await _controller.signOutOneDrive();
    if (mounted) setState(() => _oneDriveSignedIn = false);
  }

  Future<void> _export({required bool plain}) async {
    final c = _controller;
    final password = _syncPassword.text;
    if (!plain && password.isEmpty) {
      showToast(context, '请先填写同步密码', error: true);
      return;
    }
    final includeKeys = c.data.settings.syncIncludeKeys;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导出数据'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              plain
                  ? '将导出未加密的 ZIP（包含多个 JSON 文件），任何拿到文件的人都能看到你的 API Key 和对话。'
                  : '将导出用同步密码加密的 .lcpk 同步包（内部是多个 JSON 文件的 ZIP，再整体 AES-256-GCM 加密）。',
            ),
            const SizedBox(height: 10),
            Text(
              includeKeys
                  ? '当前设置：包含 API Key。'
                  : '当前设置：不包含 API Key（其他设备导入后需重新填写 Key）。',
              style: Theme.of(ctx).textTheme.bodySmall,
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
            child: Text(plain ? '仍然导出' : '导出'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final bytes = plain
          ? await c.exportPlainZip(includeApiKeys: includeKeys)
          : await c.exportPack(password: password, includeApiKeys: includeKeys);
      final name = 'litechat-backup-${_dateStamp()}.${plain ? 'zip' : 'lcpk'}';
      final uri = await FilePicker.saveFile(
        fileName: name,
        bytes: Uint8List.fromList(bytes),
        mimeType: 'application/octet-stream',
      );
      if (uri != null && mounted) showToast(context, '已导出 $name');
    } catch (e) {
      if (mounted) showToast(context, '导出失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '选择 LiteChat 同步包或备份',
    );
    if (files.isEmpty) return;
    final file = files.first;
    Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (e) {
      if (mounted) showToast(context, '读取文件失败：$e', error: true);
      return;
    }
    String? password;
    // 判断是否为加密同步包：只看文件头，不需密码
    final isEncrypted = bytes.length >= 4 &&
        bytes[0] == 0x4c &&
        bytes[1] == 0x43 &&
        bytes[2] == 0x50 &&
        bytes[3] == 0x4b;
    if (isEncrypted) {
      password = _syncPassword.text;
      if (password.isEmpty) {
        password = await textInputDialog(
          context,
          title: '输入同步密码',
          obscure: true,
          description: '这个同步包已加密，请输入导出时设置的同步密码。',
          requiredField: true,
        );
      }
      if (!mounted) return;
    }
    if (!mounted) return;
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入方式'),
        content: const Text('「合并」会把导入内容与本地数据按时间合并（推荐）；「覆盖」会用导入内容替换本地数据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'replace'),
            child: const Text('覆盖本地'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'merge'),
            child: const Text('合并'),
          ),
        ],
      ),
    );
    if (mode == null) return;
    setState(() => _busy = true);
    try {
      final c = _controller;
      if (mode == 'replace') {
        final incoming = isEncrypted
            ? await SyncPack.decode(bytes, password ?? '')
            : SyncPack.parseZip(bytes);
        await c.replaceWithImported(incoming);
        if (!mounted) return;
        showToast(context, '已用导入数据覆盖本地');
      } else {
        final message = await c.importPack(bytes, password: password);
        if (!mounted) return;
        showToast(context, message);
      }
    } catch (e) {
      if (mounted) showToast(context, '导入失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _dateStamp() {
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}-${two(d.hour)}${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<ChatController>();
    final s = c.data.settings;
    final theme = Theme.of(context);
    final oneDrive = s.syncBackend == 'onedrive';
    return Scaffold(
      appBar: AppBar(title: const Text('同步与数据')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          const SectionTitle(
            '同步方式',
            subtitle: '两个方式使用同一个 .lcpk 加密同步包，可互换使用',
          ),
          SettingCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'webdav',
                    icon: Icon(Icons.dns_outlined, size: 17),
                    label: Text('WebDAV / NAS'),
                  ),
                  ButtonSegment(
                    value: 'onedrive',
                    icon: Icon(Icons.cloud_outlined, size: 17),
                    label: Text('OneDrive'),
                  ),
                ],
                selected: {s.syncBackend},
                showSelectedIcon: false,
                onSelectionChanged: (v) async {
                  c.data.settings.syncBackend = v.first;
                  await c.saveSettings();
                  setState(() {});
                },
              ),
            ),
          ),
          if (!oneDrive) _webDavSection(context) else _oneDriveSection(context),
          const SectionTitle('同步密码', subtitle: '同步包用这个密码加密（PBKDF2 + AES-256-GCM），请牢记'),
          SettingCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: [
                  TextField(
                    controller: _syncPassword,
                    obscureText: !_showSyncPassword,
                    decoration: InputDecoration(
                      labelText: '同步密码',
                      hintText: '至少 6 位，所有设备保持一致',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showSyncPassword
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                        onPressed: () => setState(
                          () => _showSyncPassword = !_showSyncPassword,
                        ),
                      ),
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('在此设备记住密码'),
                    subtitle: const Text('保存在系统安全存储中；关闭后每次同步都要输入'),
                    value: _rememberPassword,
                    onChanged: (v) => setState(() => _rememberPassword = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('同步包包含 API Key'),
                    subtitle: const Text('换设备后无需重填 Key；关闭后更安全，但需要重新填写'),
                    value: s.syncIncludeKeys,
                    onChanged: (v) async {
                      c.data.settings.syncIncludeKeys = v;
                      await c.saveSettings();
                      setState(() {});
                    },
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _syncing || _busy
                        ? null
                        : () async {
                            await _saveSecretsAndSync();
                          },
                    icon: _syncing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded, size: 19),
                    label: Text(_syncing ? '正在同步…' : '立即同步'),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _busy ? null : _saveConfig,
                  child: const Text('保存设置'),
                ),
              ],
            ),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            title: const Text('启动时自动同步'),
            subtitle: const Text('需要已记住同步密码'),
            value: s.autoSync,
            onChanged: (v) async {
              c.data.settings.autoSync = v;
              await c.saveSettings();
              setState(() {});
            },
          ),
          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                _status,
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (c.syncService.logs.isNotEmpty) ...[
            const SectionTitle('最近同步记录'),
            SettingCard(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final log in c.syncService.logs.take(8))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              log.ok
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.error_outline_rounded,
                              size: 14,
                              color: log.ok
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.error,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${log.timeLabel}  ${log.message}',
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SectionTitle(
            '手动导入导出',
            subtitle: '导出 .lcpk 加密包或明文 ZIP（多 JSON 文件），或从文件导入',
          ),
          SettingCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.upload_file_rounded),
                    title: const Text('导出加密同步包（.lcpk）'),
                    subtitle: const Text('推荐；用同步密码加密'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : () => _export(plain: false),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.archive_outlined),
                    title: const Text('导出明文 ZIP（多 JSON）'),
                    subtitle: const Text('未加密，请只保存在可信位置'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : () => _export(plain: true),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.download_rounded),
                    title: const Text('导入同步包或备份'),
                    subtitle: const Text('支持 .lcpk 与明文 ZIP，可合并或覆盖'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : _import,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '同步包里包含：settings.json（服务商、人设设置、回答要求）、personas.json、memory.json、files.json、tombstones.json、conversations/<id>.json。'
              '合并按更新时间取新，并使用删除标记防止已删除的对话在别的设备上复活。',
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

  Widget _webDavSection(BuildContext context) {
    return SettingCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            TextField(
              controller: _webDavUrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'WebDAV 地址',
                hintText: 'https://nas.example.com/dav/litechat/',
                helperText: '填写同步目录（以 / 结尾）或完整的 .lcpk 文件地址',
                helperMaxLines: 2,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _webDavUser,
              decoration: const InputDecoration(labelText: '用户名'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _webDavPassword,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '密码',
                hintText: '已保存的密码不会回显；留空表示不修改',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _fileName,
              decoration: const InputDecoration(
                labelText: '同步包文件名',
                hintText: 'litechat-sync.lcpk',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _oneDriveSection(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        SettingCard(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!hasBuiltInOneDriveApp) ...[
                  TextField(
                    controller: _clientId,
                    decoration: const InputDecoration(
                      labelText: 'Azure 应用（客户端）ID',
                      hintText: '在 Azure 门户注册应用后获得',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _tenant,
                    decoration: const InputDecoration(
                      labelText: '租户',
                      hintText: 'common（个人与工作账号都支持）',
                      helperText: '可填 common / consumers / organizations，或你的租户 ID',
                      helperMaxLines: 2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '准备步骤：\n'
                    '1. 在 Azure 门户「应用注册」里新建应用（任意名称），受支持的账户类型选择「任何组织目录中的账户和个人 Microsoft 账户」。\n'
                    '2. 身份验证 → 添加平台 → 移动和桌面应用程序，添加重定向 URI：http://localhost/callback（网页登录需要）。\n'
                    '3. 身份验证 → 高级设置 → 允许公共客户端流 = 是。\n'
                    '4. API 权限添加 Microsoft Graph 的委托权限 Files.ReadWrite.AppFolder（通常默认已有），可授予管理员同意。\n'
                    '5. 把应用（客户端）ID 填到上面，点击「网页登录」或「设备码登录」。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.55,
                    ),
                  ),
                ] else
                  Text(
                    '使用 LiteChat 内置的 OneDrive 应用登录，无需填写客户端 ID。\n'
                    '登录后数据保存在你的 OneDrive 应用专用文件夹（AppFolder）中。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.55,
                    ),
                  ),
                const SizedBox(height: 14),
                if (!_oneDriveSignedIn) ...[
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _busy || _loggingIn ? null : _startWebLogin,
                          icon: const Icon(Icons.login_rounded, size: 19),
                          label: Text(
                            _webLoggingIn
                                ? '等待网页登录…'
                                : (_supportsInAppWebLogin
                                      ? '网页登录（图形界面）'
                                      : '网页登录（系统浏览器）'),
                          ),
                        ),
                      ),
                      if (_webLoggingIn) ...[
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: _cancelWebLogin,
                          child: const Text('取消'),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _busy || _loggingIn ? null : _startLogin,
                          icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                          label: Text(_loggingIn && !_webLoggingIn ? '等待设备码…' : '设备码登录'),
                        ),
                      ),
                      if (_loggingIn && !_webLoggingIn) ...[
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => setState(() => _loginCancelled = true),
                          child: const Text('取消'),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _supportsInAppWebLogin
                        ? '网页登录会在应用内打开 Microsoft 页面；若被限制，可改用系统浏览器或设备码。'
                        : '当前平台没有内置 WebView，网页登录会在系统浏览器中完成，完成后请回到应用。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ]
                else
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle_rounded,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      const Expanded(child: Text('已登录 OneDrive')),
                      TextButton(
                        onPressed: _signOut,
                        child: const Text('退出'),
                      ),
                    ],
                  ),
                if (_deviceCode != null) _deviceCodeBox(_deviceCode!),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _deviceCodeBox(DeviceCodeInfo info) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('在浏览器中打开并输入以下代码：', style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          SelectableText(
            info.userCode,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 2,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 8),
          SelectableText(
            info.verificationUri,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              FilledButton.tonalIcon(
                onPressed: () async {
                  final uri = Uri.tryParse(info.verificationUri);
                  if (uri != null) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('打开页面'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: info.userCode));
                  showToast(context, '已复制代码');
                },
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制代码'),
              ),
            ],
          ),
          if (_loggingIn)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text('正在等待你完成登录…'),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
