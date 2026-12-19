import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/data.dart';
import 'package:litechat/main.dart';
import 'package:litechat/secrets.dart';
import 'package:litechat/state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('home page smoke: empty state -> new conversation', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    late Directory dir;
    late LocalStore store;
    late SecretStore secrets;
    late ChatController controller;

    // testWidgets 默认在 FakeAsync 中运行，真实文件 IO 需要放进 runAsync。
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('litechat-smoke');
      store = LocalStore(dir);
      secrets = SecretStore(dir);
      controller = ChatController(store: store, secrets: secrets);
      controller.data = await store.load();
      controller.data.settings.autoSync = false;
      controller.initialized = true;
    });

    await tester.pumpWidget(LiteChatApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('开始一个新的对话'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '新对话').first);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 100));

    expect(controller.activeConversation, isNotNull);
    expect(find.text('有什么可以帮你？'), findsOneWidget);

    await tester.runAsync(() async {
      await dir.delete(recursive: true);
    });
  });
}
