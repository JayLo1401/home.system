import 'package:flutter_test/flutter_test.dart';
import 'package:home_system/data/repositories/settings_repository.dart';
import 'package:home_system/data/services/display_service.dart';
import 'package:home_system/features/tv/tv_providers.dart';

class _FakeDisplay extends DisplayService {
  final asked = <double>[];

  @override
  Future<double> setFrameRate(double fps) async {
    asked.add(fps);
    return fps;
  }
}

void main() {
  test('Automatisch anpassen: 50 Hz while a receiver channel plays', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display);
    rate.tvPlaying = true; // before the settings are read: nothing
    rate.tvPlaying = false;
    expect(display.asked, isEmpty);
    rate.start(mode: TvFrameRate.auto);
    expect(display.asked, isEmpty);
    rate.tvPlaying = true;
    rate.tvPlaying = true;
    rate.tvPlaying = false;
    expect(display.asked, [50, 0]);
  });

  test('Nicht anpassen: never switched', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display)..start(mode: TvFrameRate.keep);
    rate.tvPlaying = true;
    rate.tvPlaying = false;
    expect(display.asked, isEmpty);
  });

  test('changing the setting while TV plays switches right away', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display)..start(mode: TvFrameRate.auto);
    rate.tvPlaying = true;
    rate.mode = TvFrameRate.keep;
    rate.mode = TvFrameRate.auto;
    expect(display.asked, [50, 0, 50]);
  });

  test('the default is Automatisch anpassen', () {
    expect(TvViewSettings.defaults.frameRate, TvFrameRate.auto);
  });
}
