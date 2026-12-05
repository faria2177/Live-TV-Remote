import 'package:flutter_test/flutter_test.dart';
import 'package:live_tv_remote/services/app_updater.dart';

void main() {
  const json = '{"versionCode": 2000123, "versionName": "1.1.9", '
      '"apkUrl": "https://github.com/faria2177/live-tv-remote/releases/download/v1.1.9-2000123/Live-TV-Remote.apk", '
      '"size": 23456789, "notes": "Dynamic channel count"}';

  test('parses the release version.json', () {
    final info = UpdateInfo.parse(json);
    expect(info.versionCode, 2000123);
    expect(info.versionName, '1.1.9');
    expect(info.size, 23456789);
    expect(info.label, '1.1.9 (2000123)');
  });

  test('only a higher versionCode is an update', () {
    final info = UpdateInfo.parse(json);
    expect(AppUpdater.isNewer(info, const InstalledVersion(11, '1.1.9')), isTrue);
    expect(AppUpdater.isNewer(info, const InstalledVersion(2000123, '1.1.9')), isFalse);
    expect(AppUpdater.isNewer(info, const InstalledVersion(2000124, '1.2.0')), isFalse);
  });

  test('rejects insecure or incomplete manifests', () {
    expect(() => UpdateInfo.parse('{"versionCode": 5, "apkUrl": "http://x/a.apk"}'),
        throwsFormatException);
    expect(() => UpdateInfo.parse('{"apkUrl": "https://x/a.apk"}'), throwsFormatException);
    expect(() => UpdateInfo.parse('[]'), throwsFormatException);
  });
}
