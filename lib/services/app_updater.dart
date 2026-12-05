import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Newest build published by GitHub Actions as a GitHub Release.
class UpdateInfo {
  const UpdateInfo({
    required this.versionCode,
    required this.versionName,
    required this.apkUrl,
    this.size,
    this.notes = '',
  });

  final int versionCode;
  final String versionName;
  final String apkUrl;
  final int? size;
  final String notes;

  String get label => '$versionName ($versionCode)';

  /// Parses the `version.json` release asset written by the workflow.
  static UpdateInfo parse(String source) {
    final data = jsonDecode(source);
    if (data is! Map) throw const FormatException('version.json is not an object');
    final code = data['versionCode'];
    final apk = data['apkUrl'];
    final parsedCode = code is int ? code : int.tryParse('$code');
    if (parsedCode == null || parsedCode <= 0) {
      throw const FormatException('version.json has no valid versionCode');
    }
    final uri = apk is String ? Uri.tryParse(apk) : null;
    if (uri == null || uri.scheme != 'https') {
      throw const FormatException('version.json has no https apkUrl');
    }
    final size = data['size'];
    return UpdateInfo(
      versionCode: parsedCode,
      versionName: '${data['versionName'] ?? ''}'.trim(),
      apkUrl: apk as String,
      size: size is int && size > 0 ? size : null,
      notes: '${data['notes'] ?? ''}'.trim(),
    );
  }
}

class InstalledVersion {
  const InstalledVersion(this.versionCode, this.versionName);
  final int versionCode;
  final String versionName;
  String get label => '$versionName ($versionCode)';
}

/// Checks GitHub Releases, downloads the APK and hands it to Android's
/// package installer. No extra Flutter plugins are used.
class AppUpdater {
  AppUpdater({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('livetv_remote/updater');

  /// `releases/latest/download/...` always points at the newest non-draft,
  /// non-prerelease GitHub Release and is not subject to the API rate limit.
  static const manifestUrl =
      'https://github.com/faria2177/live-tv-remote/releases/latest/download/version.json';

  final MethodChannel _channel;

  static bool isNewer(UpdateInfo latest, InstalledVersion installed) =>
      latest.versionCode > installed.versionCode;

  Future<InstalledVersion> installedVersion() async {
    final map = await _channel.invokeMapMethod<String, dynamic>('getVersion');
    final code = map?['versionCode'];
    return InstalledVersion(
      code is int ? code : int.tryParse('$code') ?? 0,
      '${map?['versionName'] ?? ''}',
    );
  }

  /// Returns the release only if it is newer than the installed app.
  Future<UpdateInfo?> checkForUpdate() async {
    final installed = await installedVersion();
    final latest = UpdateInfo.parse(await _getText(Uri.parse(manifestUrl)));
    return isNewer(latest, installed) ? latest : null;
  }

  Future<bool> canInstall() async =>
      await _channel.invokeMethod<bool>('canInstall') ?? false;

  Future<bool> openInstallPermission() async =>
      await _channel.invokeMethod<bool>('openInstallPermission') ?? false;

  Future<void> install(String apkPath) =>
      _channel.invokeMethod<void>('installApk', <String, String>{'path': apkPath});

  /// Downloads the APK into the app's private cache and returns its path.
  Future<String> download(UpdateInfo info, {void Function(double? progress)? onProgress}) async {
    final dirPath = await _channel.invokeMethod<String>('getUpdateDir');
    if (dirPath == null) throw StateError('No update folder');
    final dir = Directory(dirPath);
    if (dir.existsSync()) {
      for (final old in dir.listSync()) {
        try {
          old.deleteSync();
        } catch (_) {}
      }
    } else {
      dir.createSync(recursive: true);
    }
    final target = File('${dir.path}/live-tv-remote-${info.versionCode}.apk');
    final part = File('${target.path}.part');

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(Uri.parse(info.apkUrl));
      request.followRedirects = true;
      request.maxRedirects = 8;
      final response = await request.close().timeout(const Duration(seconds: 40));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('APK download failed: HTTP ${response.statusCode}');
      }
      final total = response.contentLength > 0 ? response.contentLength : info.size;
      final sink = part.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.timeout(const Duration(seconds: 60))) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(total == null || total <= 0 ? null : received / total);
        }
      } finally {
        await sink.close();
      }
      if (info.size != null && received != info.size) {
        throw HttpException('APK download incomplete ($received of ${info.size} bytes)');
      }
      if (received < 1024 * 100) {
        throw const HttpException('Downloaded file is too small to be an APK');
      }
      await part.rename(target.path);
      return target.path;
    } catch (_) {
      if (part.existsSync()) part.deleteSync();
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _getText(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      request.maxRedirects = 8;
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final response = await request.close().timeout(const Duration(seconds: 20));
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == HttpStatus.notFound) {
        throw const HttpException('No release has been published yet');
      }
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Update check failed: HTTP ${response.statusCode}');
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }
}
