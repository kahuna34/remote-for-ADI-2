import 'package:adi2_host/window_height.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('needed height follows the scaled overview canvas', () {
    expect(neededDesktopHeight(1425), 903);
    expect(neededDesktopHeight(2560), 903); // Wider never needs more.
    expect(neededDesktopHeight(1393), 884);
    expect(neededDesktopHeight(1200), 810);
    expect(neededDesktopHeight(640), 560); // Minimum window height.
  });
}
