import 'package:adi2_remote/device_view_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'main device view migrates by fallback, then persists independently',
    () async {
      SharedPreferences.setMockInitialValues({
        'linux_compact': true,
        'analyzer_color': 1,
      });
      final store = await SharedPreferences.getInstance();
      final a = DeviceViewPreferences(store, 'device_a');
      final b = DeviceViewPreferences(store, 'device_b');
      expect(a.getBool('linux_compact'), true);
      await a.setBool('linux_compact', false);
      await b.setInt('analyzer_color', 2);
      expect(a.getBool('linux_compact'), false);
      expect(b.getBool('linux_compact'), true);
      expect(a.getInt('analyzer_color'), 1);
      expect(b.getInt('analyzer_color'), 2);
      expect(store.getInt('analyzer_color'), 1);
      final restored = DeviceViewPreferences(store, 'device_a');
      expect(restored.getBool('linux_compact'), false);
    },
  );
}
