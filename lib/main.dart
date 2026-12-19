import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'data.dart';
import 'secrets.dart';
import 'state.dart';
import 'theme.dart';
import 'ui/home_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await LocalStore.open();
  final secrets = SecretStore(store.dir);
  final controller = ChatController(store: store, secrets: secrets);
  await controller.init();
  runApp(LiteChatApp(controller: controller));
}

class LiteChatApp extends StatelessWidget {
  const LiteChatApp({super.key, required this.controller});
  final ChatController controller;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<ChatController>.value(
      value: controller,
      child: Consumer<ChatController>(
        builder: (context, ctrl, _) {
          final mode = switch (ctrl.data.settings.themeMode) {
            'light' => ThemeMode.light,
            'dark' => ThemeMode.dark,
            _ => ThemeMode.system,
          };
          return MaterialApp(
            title: 'LiteChat',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: mode,
            home: const HomePage(),
          );
        },
      ),
    );
  }
}
