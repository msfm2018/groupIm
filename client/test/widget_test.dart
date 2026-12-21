import 'package:flutter_test/flutter_test.dart';
import 'package:groupim_client/main.dart';

void main() {
  testWidgets('shows the login screen', (tester) async {
    await tester.pumpWidget(const MyApp());

    expect(find.text('局域网即时通讯'), findsOneWidget);
    expect(find.text('用户名'), findsOneWidget);
    expect(find.text('密码（至少 6 位）'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
  });

  testWidgets('switches between login and registration', (tester) async {
    await tester.pumpWidget(const MyApp());

    await tester.tap(find.text('没有账号？立即注册'));
    await tester.pump();

    expect(find.text('注册并登录'), findsOneWidget);
    expect(find.text('昵称'), findsOneWidget);

    await tester.tap(find.text('已有账号？返回登录'));
    await tester.pump();

    expect(find.text('登录'), findsOneWidget);
    expect(find.text('昵称'), findsNothing);
  });
}
