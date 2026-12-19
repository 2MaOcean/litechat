import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/ui/common.dart';

void main() {
  testWidgets('EmptyState renders title and action', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmptyState(
            icon: Icons.inbox_outlined,
            title: '空状态',
            subtitle: '没有内容',
            action: FilledButton(onPressed: () {}, child: const Text('操作')),
          ),
        ),
      ),
    );
    expect(find.text('空状态'), findsOneWidget);
    expect(find.text('操作'), findsOneWidget);
  });
}
