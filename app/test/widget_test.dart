import 'package:cam2wzdx/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('home shows the advisory banner and a start button', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const Cam2WzdxApp());
    await tester.pumpAndSettle();
    expect(find.textContaining('Advisory only'), findsOneWidget);
    expect(find.text('Start monitoring'), findsOneWidget);
    expect(find.text('Replay'), findsOneWidget);
    expect(find.text('GPS'), findsOneWidget);
  });
}
