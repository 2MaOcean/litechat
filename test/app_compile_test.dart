import 'package:flutter_test/flutter_test.dart';
import 'package:litechat/main.dart' as app;

void main() {
  // 仅验证应用入口及其依赖能通过编译链接；不运行 main()（需要插件环境）。
  test('app entry point compiles', () {
    expect(app.LiteChatApp, isNotNull);
  });
}
