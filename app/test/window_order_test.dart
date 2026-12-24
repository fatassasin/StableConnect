import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/window_order.dart';

class _Api extends RemoteApi {
  _Api() : super(host: '127.0.0.1', port: 1, token: 'x');

  Map<String, dynamic>? saved;

  @override
  Future<Map<String, dynamic>?> prefs(String name) async => {
    'order': ['chrome#SillyTavern', 'claude', 'chrome#YouTube'],
    'names': {'chrome#SillyTavern': 'Google Chrome', 'claude': 'Claude', 'chrome#YouTube': 'Google Chrome'},
    'free': ['claude'],
  };

  @override
  Future<String> savePrefs(String name, Map<String, dynamic> value) async {
    saved = value;
    return '';
  }
}

void main() {
  testWidgets('窗口叠放顺序："不改变"能勾能去，跟着顺序一起存；手机宽度放得下', (t) async {
    t.view.physicalSize = const Size(1125, 2436);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = _Api();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: WindowOrderSection(api: api),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.check_box_rounded), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('free-chrome#SillyTavern')));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.check_box_rounded), findsNWidgets(2));
    expect(api.saved!['free'], ['chrome#SillyTavern', 'claude']);
    expect(api.saved!['order'], ['chrome#SillyTavern', 'claude', 'chrome#YouTube']);
    await t.tap(find.byKey(const ValueKey('free-claude')));
    await t.pumpAndSettle();
    expect(api.saved!['free'], ['chrome#SillyTavern']);
  });
}
