import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/channel.dart';

/// IPTVIDN (iptvidn.com) — second channel server (BDIX/ISP networks).
///
/// Home page:  <div class="item sports">
///               <a onclick="tv.location.href='play.php?stream=T-SPORTS'"><img src="assets/images/tsports.jpg"></a>
/// A channel's URL in the guide is its `play.php?stream=X` page. The real
/// `.m3u8` is found only when the channel is tuned:
///   1. play.php HTML (and up to 2 nested iframes) is searched for `.m3u8`;
///   2. otherwise a hidden native WebView loads the page and reports the
///      first `.m3u8` request (channel `livetv_remote/iptvidn`).
/// Streams are played with `Referer: http://iptvidn.com/`.
class IptvIdn {
  IptvIdn._();

  static const homeUrl = 'http://iptvidn.com/';
  static const referer = homeUrl;
  static const host = 'iptvidn.com';
  static const userAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131 Mobile Safari/537.36';

  /// Headers for the video player and every IPTVIDN request.
  static const playHeaders = <String, String>{
    'Referer': referer,
    'User-Agent': userAgent,
  };

  /// Category CSS class → guide group, in display priority order.
  static const categories = <String, String>{
    'news': 'News',
    'bangla': 'Bangla',
    'lsports': 'Live Sports',
    'sports': 'Sports',
    'hindi': 'Hindi',
    'movies': 'Movies',
    'music': 'Music',
    'documentary': 'Documentary',
    'kids': 'Kids',
  };

  static const _channel = MethodChannel('livetv_remote/iptvidn');
  static const _cacheTime = Duration(minutes: 10);
  static final _resolved = <String, ({DateTime time, String url})>{};

  static bool isHost(Uri? uri) =>
      uri != null && (uri.host == host || uri.host.endsWith('.$host'));

  static bool isServerUrl(String url) {
    final uri = Uri.tryParse(url);
    return isHost(uri) && (uri!.path.isEmpty || uri.path == '/');
  }

  static bool isChannelPage(String url) {
    final uri = Uri.tryParse(url);
    return isHost(uri) &&
        uri!.path.toLowerCase().endsWith('/play.php') &&
        (uri.queryParameters['stream'] ?? '').isNotEmpty;
  }

  /// True when [source] looks like the IPTVIDN home page HTML.
  static bool looksLikeHome(String source) =>
      source.contains('play.php?stream=') && source.contains('<');

  static String prettyName(String stream) => stream
      .replaceAll(RegExp(r'[-_]+'), ' ')
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .map((w) => w.length <= 4 && w.toUpperCase() == w
          ? w
          : w[0].toUpperCase() + w.substring(1).toLowerCase())
      .join(' ');

  static final _itemStart = RegExp(
      r'''<div\b[^>]*\bclass\s*=\s*["']([^"']*\bitem\b[^"']*)["'][^>]*>''',
      caseSensitive: false);
  static final _streamRef =
      RegExp(r'''play\.php\?stream=([^'"&\s<>]+)''', caseSensitive: false);
  static final _imgSrc =
      RegExp(r'''<img\b[^>]*\bsrc\s*=\s*["']([^"']+)["']''', caseSensitive: false);

  /// Parses the home page into guide channels, grouped by category.
  static List<TvChannel> parseHome(String html) {
    final base = Uri.parse(homeUrl);
    final starts = _itemStart.allMatches(html).toList();
    final byStream = <String, ({Set<String> cats, String logo})>{};
    for (var i = 0; i < starts.length; i++) {
      final end = i + 1 < starts.length ? starts[i + 1].start : html.length;
      final block = html.substring(starts[i].end, end);
      final stream = _streamRef.firstMatch(block)?.group(1);
      if (stream == null || stream.isEmpty) continue;
      final cats = starts[i]
          .group(1)!
          .split(RegExp(r'\s+'))
          .map((c) => c.trim().toLowerCase())
          .where((c) => c.isNotEmpty && c != 'item')
          .toSet();
      var logo = '';
      final src = _imgSrc.firstMatch(block)?.group(1)?.trim();
      if (src != null && src.isNotEmpty) {
        try {
          logo = base.resolve(src.replaceAll(' ', '%20')).toString();
        } catch (_) {}
      }
      final prev = byStream[stream];
      byStream[stream] = prev == null
          ? (cats: cats, logo: logo)
          : (cats: {...prev.cats, ...cats}, logo: prev.logo.isEmpty ? logo : prev.logo);
    }
    if (byStream.isEmpty) {
      throw const FormatException('No IPTVIDN channels found on the server page.');
    }
    final channels = <TvChannel>[];
    byStream.forEach((stream, data) {
      final group = categories.entries
              .where((e) => data.cats.contains(e.key))
              .map((e) => e.value)
              .firstOrNull ??
          'IPTVIDN';
      channels.add(TvChannel(
        name: prettyName(Uri.decodeComponent(stream)),
        url: '${homeUrl}play.php?stream=$stream',
        group: group,
        logo: data.logo,
        epgId: 'iptvidn:${stream.toLowerCase()}',
      ));
    });
    // Guide order: News, Bangla, Live Sports, Sports, Hindi, Movies, Music,
    // Documentary, Kids (channels keep the site's order inside a category).
    final order = categories.values.toList();
    int rank(TvChannel c) {
      final i = order.indexOf(c.group);
      return i < 0 ? order.length : i;
    }
    final indexed = channels.asMap().entries.toList()
      ..sort((a, b) {
        final r = rank(a.value).compareTo(rank(b.value));
        return r != 0 ? r : a.key.compareTo(b.key);
      });
    final sorted = [for (final e in indexed) e.value];
    // These always go to the very end of the list, in this order.
    final last = <TvChannel>[
      for (final key in lastChannels)
        ...sorted.where((c) => _key(c.name) == key),
    ];
    return [...sorted.where((c) => !last.contains(c)), ...last];
  }

  /// Channels placed after all others (normalised names), in this order.
  static const lastChannels = <String>['bbcnews', 'bbcearth', 'cnn'];

  static String _key(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static final _m3u8 = RegExp(
      r'''(https?:)?//[^\s"'<>\\]+?\.m3u8[^\s"'<>\\]*''', caseSensitive: false);
  static final _iframe =
      RegExp(r'''<iframe\b[^>]*\bsrc\s*=\s*["']([^"']+)["']''', caseSensitive: false);

  /// First `.m3u8` URL in a page (handles `\/` escaped JavaScript strings).
  static String? findM3u8(String html, Uri pageUri) {
    final text = html.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
    final match = _m3u8.firstMatch(text)?.group(0);
    if (match == null) return null;
    return match.startsWith('//') ? '${pageUri.scheme}:$match' : match;
  }

  static List<Uri> findIframes(String html, Uri pageUri) => [
        for (final m in _iframe.allMatches(html))
          if (m.group(1)!.trim().isNotEmpty)
            pageUri.resolve(m.group(1)!.trim().replaceAll('&amp;', '&')),
      ];

  /// Real stream URL (.m3u8) of a channel page, or null. Cached 10 minutes.
  static Future<String?> resolve(String pageUrl, {bool forceRefresh = false}) async {
    final cached = _resolved[pageUrl];
    if (!forceRefresh && cached != null &&
        DateTime.now().difference(cached.time) < _cacheTime) {
      return cached.url;
    }
    String? found;
    try {
      found = await _fromHtml(Uri.parse(pageUrl), 0);
    } catch (_) {
      found = null;
    }
    found ??= await _fromWebView(pageUrl);
    if (found != null) _resolved[pageUrl] = (time: DateTime.now(), url: found);
    return found;
  }

  static void forget(String pageUrl) => _resolved.remove(pageUrl);

  static Future<String?> _fromHtml(Uri uri, int depth) async {
    final html = await getText(uri);
    final direct = findM3u8(html, uri);
    if (direct != null) return direct;
    if (depth >= 2) return null;
    for (final frame in findIframes(html, uri).take(3)) {
      try {
        final nested = await _fromHtml(frame, depth + 1);
        if (nested != null) return nested;
      } catch (_) {}
    }
    return null;
  }

  static Future<String?> _fromWebView(String pageUrl) async {
    try {
      return await _channel
          .invokeMethod<String>('resolveWithWebView', <String, String>{
        'url': pageUrl,
        'referer': referer,
      }).timeout(const Duration(seconds: 25));
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// For an HLS master playlist, its first variant URL; null otherwise.
  /// Used when a stream plays sound without picture.
  static Future<String?> firstVariant(Uri masterUri) async {
    try {
      final text = await getText(masterUri);
      if (!text.contains('#EXT-X-STREAM-INF')) return null;
      final lines = const LineSplitter().convert(text).map((l) => l.trim()).toList();
      final index = lines.indexWhere((l) => l.startsWith('#EXT-X-STREAM-INF'));
      for (final line in lines.skip(index + 1)) {
        if (line.isNotEmpty && !line.startsWith('#')) {
          return masterUri.resolve(line).toString();
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<String> getText(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = userAgent;
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 12));
      request.followRedirects = true;
      request.headers.set(HttpHeaders.refererHeader, referer);
      final response = await request.close().timeout(const Duration(seconds: 15));
      final body = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('IPTVIDN returned HTTP ${response.statusCode}');
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }
}
