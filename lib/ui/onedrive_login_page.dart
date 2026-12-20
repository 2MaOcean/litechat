import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../sync/onedrive_auth.dart';

/// 网页登录页面的返回值：授权码，或改用系统浏览器完成登录。
class OneDriveWebLoginResult {
  const OneDriveWebLoginResult.code(this.code) : useSystemBrowser = false;
  const OneDriveWebLoginResult.useSystemBrowser()
    : code = null,
      useSystemBrowser = true;

  final String? code;
  final bool useSystemBrowser;
}

/// 在应用内打开 Microsoft 登录页面（Android / iOS / macOS）。
/// 登录成功后拦截 http://localhost:.../callback 回调，把授权码返回给同步页。
class OneDriveLoginPage extends StatefulWidget {
  const OneDriveLoginPage({super.key, required this.login});

  final OneDriveWebLogin login;

  @override
  State<OneDriveLoginPage> createState() => _OneDriveLoginPageState();
}

class _OneDriveLoginPageState extends State<OneDriveLoginPage> {
  late final WebViewController _controller;
  int _progress = 0;
  String? _error;
  bool _finite = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    _controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (request) {
          if (!request.isMainFrame) return NavigationDecision.navigate;
          if (!OneDriveAuth.isRedirectUri(
            request.url,
            widget.login.redirectUri,
          )) {
            return NavigationDecision.navigate;
          }
          _handleCallback(request.url);
          return NavigationDecision.prevent;
        },
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        onPageStarted: (url) {
          // 部分平台的重定向不一定先走 onNavigationRequest，这里再兜底一次
          if (OneDriveAuth.isRedirectUri(url, widget.login.redirectUri)) {
            _handleCallback(url);
          }
        },
        onPageFinished: (_) {
          if (mounted) setState(() => _progress = 100);
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame == false || !mounted || _finite) return;
          setState(
            () => _error =
                '页面加载失败：${error.description}（${error.errorCode}）',
          );
        },
      ),
    );
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _error = null);
    try {
      await _controller.loadRequest(Uri.parse(widget.login.authorizeUrl));
    } catch (e) {
      if (mounted) setState(() => _error = '无法打开登录页面：$e');
    }
  }

  void _handleCallback(String url) {
    try {
      final code = OneDriveAuth.parseAuthorizationCode(
        url,
        expectedState: widget.login.state,
      );
      _finish(OneDriveWebLoginResult.code(code));
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  void _finish(OneDriveWebLoginResult result) {
    if (_finite) return;
    _finite = true;
    unawaited(
      Future<void>.microtask(() {
        if (mounted) Navigator.of(context).pop(result);
      }),
    );
  }

  void _retry() {
    _finite = false;
    _progress = 0;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录 Microsoft'),
        actions: [
          PopupMenuButton<String>(
            tooltip: '更多选项',
            onSelected: (value) {
              if (value == 'retry') {
                _retry();
              } else if (value == 'browser') {
                _finish(const OneDriveWebLoginResult.useSystemBrowser());
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'retry',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.refresh_rounded),
                  title: Text('重新加载'),
                ),
              ),
              PopupMenuItem(
                value: 'browser',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.open_in_browser_rounded),
                  title: Text('用系统浏览器登录'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error == null && _progress > 0 && _progress < 100)
            LinearProgressIndicator(
              value: _progress / 100,
              minHeight: 2,
            ),
          Expanded(
            child: _error != null
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.error_outline_rounded,
                            size: 40,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 8,
                            children: [
                              FilledButton(
                                onPressed: _retry,
                                child: const Text('重试'),
                              ),
                              OutlinedButton(
                                onPressed: () => _finish(
                                  const OneDriveWebLoginResult.useSystemBrowser(),
                                ),
                                child: const Text('用系统浏览器登录'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '如果 Microsoft 限制在应用内登录，可以用系统浏览器完成。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : WebViewWidget(controller: _controller),
          ),
        ],
      ),
    );
  }
}
