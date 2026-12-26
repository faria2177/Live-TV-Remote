import 'dart:convert';
import 'dart:io';

import '../models/channel.dart';
import 'json_channel_parser.dart';
import 'm3u_parser.dart';

/// PB TV — merges Palashbari + Toffee public lists into one server catalog.
class PbTv {
  PbTv._();

  /// Stable server id URL used in [ChannelServer] / preferences.
  static const catalogUrl = 'https://palashbari-plex.pages.dev/playlist.m3u';

  static const playlistM3u = catalogUrl;
  static const sportJson = 'https://palashbari-plex.pages.dev/sport.json';
  static const toffeeM3u =
      'https://raw.githubusercontent.com/sm-monirulislam/Toffee-Auto-Update/refs/heads/main/toffee_playlist.m3u';
  static const toffeeJson =
      'https://raw.githubusercontent.com/sm-monirulislam/Toffee-Auto-Update/refs/heads/main/toffee_data.json';

  static const userAgent =
      'Mozilla/5.0 (Linux; Android 11; Android TV) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  static bool isServerUrl(String? url) {
    if (url == null || url.isEmpty) return false;
    return url == catalogUrl;
  }

  /// Download all four sources and return a JSON catalog the app can parse.
  static Future<String> fetchMergedCatalog() async {
    final merged = <TvChannel>[];
    final seen = <String>{};

    Future<void> addAll(List<TvChannel> list, {String groupPrefix = ''}) async {
      for (final ch in list) {
        final key = '${ch.url}|${ch.drmLicense}';
        if (!seen.add(key)) continue;
        if (groupPrefix.isEmpty) {
          merged.add(ch);
        } else {
          merged.add(TvChannel(
            name: ch.name,
            url: ch.url,
            group: ch.group == 'Other' || ch.group.isEmpty
                ? groupPrefix
                : '${groupPrefix} · ${ch.group}',
            logo: ch.logo,
            epgId: ch.epgId,
            headers: ch.headers,
            drmScheme: ch.drmScheme,
            drmLicense: ch.drmLicense,
          ));
        }
      }
    }

    // 1) Palashbari M3U (general)
    try {
      final text = await _get(playlistM3u);
      await addAll(const M3uParser().parse(text), groupPrefix: 'PB');
    } catch (_) {}

    // 2) Palashbari sport JSON (ClearKey DASH)
    try {
      final text = await _get(sportJson);
      await addAll(
        const JsonChannelParser().parse(text),
        groupPrefix: 'Sports DRM',
      );
    } catch (_) {}

    // 3) Toffee JSON (preferred — includes required headers)
    try {
      final text = await _get(toffeeJson);
      await addAll(
        const JsonChannelParser().parse(text),
        groupPrefix: 'Toffee',
      );
    } catch (_) {}

    // 4) Toffee M3U fallback (no headers; skipped if same URL already present)
    try {
      final text = await _get(toffeeM3u);
      await addAll(const M3uParser().parse(text), groupPrefix: 'Toffee');
    } catch (_) {}

    if (merged.isEmpty) {
      throw const FormatException('PB TV: all playlist sources failed');
    }

    final payload = <String, dynamic>{
      'success': true,
      'name': 'PB TV',
      'channels': [
        for (final ch in merged)
          {
            'name': ch.name,
            'url': ch.url,
            'category': ch.group,
            'logo': ch.logo,
            'id': ch.epgId,
            if (ch.headers.isNotEmpty) 'headers': ch.headers,
            if (ch.drmLicense.isNotEmpty)
              'drm': {
                'scheme': ch.drmScheme.isEmpty ? 'clearkey' : ch.drmScheme,
                'license': ch.drmLicense,
              },
          },
      ],
    };
    return jsonEncode(payload);
  }

  static Future<String> _get(String url) async {
    final uri = Uri.parse(url);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = userAgent;
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 20));
      req.headers.set(HttpHeaders.acceptHeader, 'application/json, audio/x-mpegurl, */*');
      req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await res
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 30));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException('PB TV HTTP ${res.statusCode} for $url');
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }
}
