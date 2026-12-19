import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart' hide Provider;

import '../models.dart';
import '../state.dart';
import 'chat_page.dart';
import 'drawer_content.dart';
import 'settings_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    final conv = controller.activeConversation;

    Widget buildBody() {
      if (conv == null) {
        return ChatPage(
          conversation: null,
          onOpenMenu: wide ? null : () => _scaffoldKey.currentState?.openDrawer(),
        );
      }
      return ChatPage(
        key: ValueKey(conv.id),
        conversation: conv,
        onOpenMenu: wide ? null : () => _scaffoldKey.currentState?.openDrawer(),
      );
    }

    if (wide) {
      return Scaffold(
        body: Row(
          children: [
            SizedBox(
              width: 300,
              child: DrawerContent(
                onSelect: (id) {
                  controller.selectConversation(id);
                },
                onOpenSettings: () => _openSettings(context),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: buildBody()),
          ],
        ),
      );
    }
    return Scaffold(
      key: _scaffoldKey,
      drawer: Drawer(
        width: 310,
        child: SafeArea(
          child: DrawerContent(
            onSelect: (id) {
              controller.selectConversation(id);
              Navigator.of(context).pop();
            },
            onOpenSettings: () {
              Navigator.of(context).pop();
              _openSettings(context);
            },
          ),
        ),
      ),
      body: buildBody(),
    );
  }

  Future<void> _openSettings(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    );
  }
}

/// 显示错误提示（例如没有配置服务商）。
void showGlobalError(BuildContext context, String? message) {
  if (message == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  });
}

class ModelPickerSheet extends StatelessWidget {
  const ModelPickerSheet({
    super.key,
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
      child: DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.35,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scroll) {
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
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
              Expanded(
                child: providers.isEmpty
                    ? const Center(child: Text('还没有配置服务商'))
                    : ListView(
                        controller: scroll,
                        children: [
                          for (final p in providers) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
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
                                  selected:
                                      p.id == selectedProviderId &&
                                      m == selectedModel,
                                  leading: Icon(
                                    p.id == selectedProviderId && m == selectedModel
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
          );
        },
      ),
    );
  }
}

Future<({String provider, String model})?> showModelPicker(
  BuildContext context,
  ChatController controller, {
  String? selectedProviderId,
  String? selectedModel,
}) async {
  final result = await showModalBottomSheet<({String provider, String model})>(
    context: context,
    isScrollControlled: true,
    useSafeArea: false,
    builder: (_) => ModelPickerSheet(
      providers: controller.data.settings.providers,
      selectedProviderId: selectedProviderId,
      selectedModel: selectedModel,
    ),
  );
  return result;
}

/// 供子页面调用：未保存的异步任务在组件销毁后忽略。
mixin SafeNotify {
  bool mounted = true;
}

void ignoreFuture(Future<void> future) {
  unawaited(future.catchError((Object e) {
    debugPrint('ignored: $e');
  }));
}
