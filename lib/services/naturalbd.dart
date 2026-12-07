import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../models/channel.dart';
import 'iptvidn.dart';

/// NaturalBD (naturalbd.com) — BDIX/ISP media server, like IPTVIDN.
///
/// Channel list: http://naturalbd.com/live-tv.html
///   <section> … <div class="product"> … <a href=".../live-tv/btv.html">
///   <img src=".../resizer.php?file=tv_image/btv.jpg…" alt="BTV"> …
///   <h5 …>Sports</h5> </section>
/// Every section is one category; "Featured" and "All TV Channels" only
/// supply channels that appear in no other section.
/// Stream: the channel page (and up to 2 nested iframes) is searched for an
/// `.m3u8`; otherwise the hidden native WebView reports the first `.m3u8`.
class NaturalBd {
  NaturalBd._();

  static const host = 'naturalbd.com';
  static const homeUrl = 'http://naturalbd.com/live-tv.html';
  static const referer = 'http://naturalbd.com/';

  /// Session cookie the site set while we read a channel page. The stream
  /// token is issued for that session, so the player sends it back (like a
  /// browser would), together with the same Referer and User-Agent.
  static String _cookie = '';

  static Map<String, String> get playHeaders => <String, String>{
        'Referer': referer,
        'User-Agent': IptvIdn.userAgent,
        if (_cookie.isNotEmpty) 'Cookie': _cookie,
      };

  /// Guide order of the site's sections.
  static const categoryOrder = <String>[
    'Bangla',
    'Sports',
    'Indian Bangla',
    'Entertainment',
    'Indian',
    'General',
  ];
  static const _otherCategory = 'Others';
  static const _listOnly = <String>{'featured tv channels', 'all tv channels'};

  static const _channel = MethodChannel('livetv_remote/iptvidn');
  static const _cacheTime = Duration(minutes: 10);
  static final _resolved = <String, ({DateTime time, String url})>{};

  static bool isHost(Uri? uri) =>
      uri != null && (uri.host == host || uri.host.endsWith('.$host'));

  static bool isServerUrl(String url) {
    final uri = Uri.tryParse(url);
    return isHost(uri) && uri!.path == '/live-tv.html';
  }

  /// `/live-tv/<slug>.html` (not a `/live-tv/category/…` page).
  static bool isChannelPage(String url) {
    final uri = Uri.tryParse(url);
    if (!isHost(uri)) return false;
    final parts = uri!.pathSegments;
    return parts.length == 2 && parts[0] == 'live-tv' && parts[1].endsWith('.html');
  }

  static bool looksLikeHome(String source) =>
      source.contains('naturalbd.com/live-tv/') && source.contains('class="product"');

  static final _section = RegExp(r'<section\b', caseSensitive: false);
  static final _title = RegExp(r'<h5\b[^>]*>([\s\S]*?)</h5>', caseSensitive: false);
  // Exactly class="product" (not product-image / product-title).
  static final _product = RegExp(r'''<div\b[^>]*\bclass\s*=\s*["']\s*product\s*["']''',
      caseSensitive: false);
  static final _href = RegExp(r'''href\s*=\s*["']([^"']*/live-tv/[^"'/]+\.html)["']''',
      caseSensitive: false);
  static final _imgTag = RegExp(r'<img\b[^>]*>', caseSensitive: false);
  static final _src = RegExp(r'''\bsrc\s*=\s*["']([^"']+)["']''', caseSensitive: false);
  static final _alt = RegExp(r'''\balt\s*=\s*["']([^"']*)["']''', caseSensitive: false);
  static final _name = RegExp(r'''font-size-1["'][^>]*>\s*([^<]+?)\s*<''', caseSensitive: false);

  static String _clean(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&#039;', "'")
      .replaceAll('&quot;', '"')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Parses live-tv.html into guide channels grouped by the site's sections.
  static List<TvChannel> parseHome(String html) {
    final base = Uri.parse(homeUrl);
    final starts = _section.allMatches(html).map((m) => m.start).toList();
    if (starts.isEmpty) starts.add(0);
    final order = <String>[]; // slugs in first-seen order
    final info = <String, ({String url, String name, String logo})>{};
    final category = <String, String>{};

    for (var i = 0; i < starts.length; i++) {
      final end = i + 1 < starts.length ? starts[i + 1] : html.length;
      final block = html.substring(starts[i], end);
      final heading = _clean(_title.firstMatch(block)?.group(1) ?? '');
      final listOnly = heading.isEmpty || _listOnly.contains(heading.toLowerCase());
      final products = _product.allMatches(block).map((m) => m.start).toList();
      for (var p = 0; p < products.length; p++) {
        final pEnd = p + 1 < products.length ? products[p + 1] : block.length;
        final item = block.substring(products[p], pEnd);
        final href = _href.firstMatch(item)?.group(1);
        if (href == null) continue;
        Uri url;
        try {
          url = base.resolve(href.trim());
        } catch (_) {
          continue;
        }
        if (!isChannelPage(url.toString())) continue;
        final slug = url.pathSegments.last.replaceAll('.html', '').toLowerCase();
        if (!info.containsKey(slug)) {
          final img = _imgTag.firstMatch(item)?.group(0);
          final src = img == null ? null : _src.firstMatch(img)?.group(1);
          var logo = '';
          if (src != null) {
            try {
              logo = base.resolve(_clean(src).replaceAll(' ', '%20')).toString();
            } catch (_) {}
          }
          var name = _clean(_name.firstMatch(item)?.group(1) ?? '');
          if (name.isEmpty && img != null) {
            name = _clean(_alt.firstMatch(img)?.group(1) ?? '');
          }
          if (name.isEmpty) name = slug;
          info[slug] = (url: url.toString(), name: name, logo: logo);
          order.add(slug);
        }
        if (!listOnly) category.putIfAbsent(slug, () => heading);
      }
    }
    if (info.isEmpty) {
      throw const FormatException('No NaturalBD channels found on the server page.');
    }
    int rank(String slug) {
      final c = category[slug];
      if (c == null) return categoryOrder.length + 1;
      final i = categoryOrder.indexWhere((o) => o.toLowerCase() == c.toLowerCase());
      return i < 0 ? categoryOrder.length : i;
    }
    final slugs = [...order]..sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : order.indexOf(a).compareTo(order.indexOf(b));
      });
    return [
      for (final slug in slugs)
        TvChannel(
          name: info[slug]!.name,
          url: info[slug]!.url,
          group: category[slug] ?? _otherCategory,
          logo: info[slug]!.logo,
          epgId: 'naturalbd:$slug',
        ),
    ];
  }

  /// Real stream URL of a channel page, or null. Cached 10 minutes.
  static Future<String?> resolve(String pageUrl, {bool forceRefresh = false}) async {
    final cached = _resolved[pageUrl];
    if (!forceRefresh && cached != null &&
        DateTime.now().difference(cached.time) < _cacheTime) {
      return cached.url;
    }
    String? found;
    lastDiagnosis = '';
    try {
      found = await _fromHtml(Uri.parse(pageUrl), 0);
    } catch (error) {
      lastDiagnosis = 'page fetch failed: $error';
      found = null;
    }
    found ??= await _fromWebView(pageUrl);
    if (found != null) _resolved[pageUrl] = (time: DateTime.now(), url: found);
    return found;
  }

  static void forget(String pageUrl) => _resolved.remove(pageUrl);

  /// What the last stream probe saw (for Settings → Diagnostics).
  static String lastProbe = '';

  /// Header sets a browser could send for the CDN (video.js loads the
  /// playlist cross-origin, so it also sends `Origin`). Tried in order.
  static List<({String name, Map<String, String> headers})> _candidates(String pageUrl) {
    final base = <String, String>{
      'User-Agent': IptvIdn.userAgent,
      'Origin': 'http://naturalbd.com',
      'Accept': '*/*',
    };
    return [
      (name: 'browser', headers: {...base, 'Referer': referer, if (_cookie.isNotEmpty) 'Cookie': _cookie}),
      (name: 'page-referer', headers: {...base, 'Referer': pageUrl, if (_cookie.isNotEmpty) 'Cookie': _cookie}),
      (name: 'no-cookie', headers: {...base, 'Referer': referer}),
      (name: 'plain', headers: {'User-Agent': IptvIdn.userAgent}),
    ];
  }

  /// Finds a stream address and headers the CDN accepts (playlist and first
  /// media file must load). Tries the page's address, then the same path on
  /// port 80 (some networks block the CDN's custom port). A connection that
  /// cannot be opened at all is not retried with other headers.
  static Future<({Uri uri, Map<String, String> headers})> pickStream(
      Uri stream, String pageUrl) async {
    final notes = <String>[];
    try {
      final ips = await InternetAddress.lookup(stream.host)
          .timeout(const Duration(seconds: 4));
      notes.add('dns ${stream.host} -> ${ips.map((a) => a.address).join(',')}');
    } catch (error) {
      notes.add('dns ${stream.host} failed: ${'$error'.split('\n').first}');
    }
    // Public DNS can return a wrong address for cdn.naturalbd.com (BDIX
    // ISPs answer it locally). The CDN may live on the same server as the
    // website, which this TV can reach: try that IP with the CDN Host header.
    final addresses = <({Uri uri, String? host})>[
      (uri: stream, host: null),
      if (stream.hasPort && stream.port != 80) (uri: stream.replace(port: 80), host: null),
    ];
    try {
      final site = await InternetAddress.lookup(host).timeout(const Duration(seconds: 4));
      final v4 = site.where((a) => a.type == InternetAddressType.IPv4).toList();
      if (v4.isNotEmpty) {
        notes.add('dns $host -> ${v4.first.address}');
        addresses.add((
          uri: stream.replace(host: v4.first.address),
          host: stream.hasPort ? '${stream.host}:${stream.port}' : stream.host,
        ));
      }
    } catch (_) {}
    final tries = _candidates(pageUrl);
    for (final entry in addresses) {
      final address = entry.uri;
      for (final base in tries) {
        final t = (
          name: entry.host == null ? base.name : 'site-ip ${base.name}',
          headers: {...base.headers, if (entry.host != null) 'Host': entry.host!},
        );
        final result = await _probe(address, t.headers);
        notes.add('${address.host}:${address.port} ${t.name}: $result');
        if (result.startsWith('OK')) {
          lastProbe = notes.join(' | ');
          return (uri: address, headers: t.headers);
        }
        // The server could not be reached at all: other headers won't help.
        if (result.contains('SocketException') || result == 'timeout') break;
      }
    }
    lastProbe = notes.join(' | ');
    return (uri: stream, headers: tries.first.headers);
  }

  static Future<String> _probe(Uri playlist, Map<String, String> headers) async {
    try {
      var text = await _fetchHead(playlist, headers, 64 * 1024);
      if (!text.body.contains('#EXTM3U')) return 'playlist ${text.status}';
      var current = playlist;
      // Master playlist: follow the first variant.
      if (text.body.contains('#EXT-X-STREAM-INF')) {
        final lines = const LineSplitter().convert(text.body).map((l) => l.trim()).toList();
        final i = lines.indexWhere((l) => l.startsWith('#EXT-X-STREAM-INF'));
        final next = lines.skip(i + 1).firstWhere((l) => l.isNotEmpty && !l.startsWith('#'),
            orElse: () => '');
        if (next.isEmpty) return 'master without variant';
        current = current.resolve(next);
        text = await _fetchHead(current, headers, 64 * 1024);
        if (!text.body.contains('#EXTM3U')) return 'variant ${text.status}';
      }
      final segment = const LineSplitter()
          .convert(text.body)
          .map((l) => l.trim())
          .lastWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
      if (segment.isEmpty) return 'OK (no segment listed)';
      final seg = await _fetchHead(current.resolve(segment), headers, 2048);
      return seg.status == 200 || seg.status == 206 ? 'OK' : 'segment ${seg.status}';
    } on TimeoutException {
      return 'timeout';
    } catch (error) {
      return '$error'.split('\n').first;
    }
  }

  static Future<({int status, String body})> _fetchHead(
      Uri uri, Map<String, String> headers, int maxBytes) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 7));
      request.followRedirects = true;
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(const Duration(seconds: 8));
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 6))) {
        bytes.addAll(chunk);
        if (bytes.length >= maxBytes) break;
      }
      return (status: response.statusCode, body: utf8.decode(bytes, allowMalformed: true));
    } finally {
      client.close(force: true);
    }
  }

  static void _rememberCookies(HttpClientResponse response) {
    try {
      if (response.cookies.isEmpty) return;
      final jar = <String, String>{
        for (final part in _cookie.split(';'))
          if (part.contains('=')) part.split('=').first.trim(): part.substring(part.indexOf('=') + 1).trim(),
      };
      for (final c in response.cookies) {
        jar[c.name] = c.value;
      }
      _cookie = jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
    } catch (_) {
      // A malformed Set-Cookie header must not break stream lookup.
    }
  }

  /// What the last failed lookup saw (for Settings → Diagnostics).
  static String lastDiagnosis = '';

  static final _mpd = RegExp(r'''(https?:)?//[^\s"'<>\\]+?\.mpd[^\s"'<>\\]*''',
      caseSensitive: false);
  static final _mediaAttr = RegExp(
      r'''<(?:video|source)\b[^>]*\bsrc\s*=\s*["']([^"']+)["']''',
      caseSensitive: false);
  static final _jsFile = RegExp(
      r'''\b(?:file|src|source|url|stream_url|streamUrl|hls)\s*[:=]\s*["']((?:https?:)?//[^"']+)["']''',
      caseSensitive: false);

  /// Any playable stream in a page: .m3u8, .mpd, <video>/<source src>, or a
  /// player setting like `file: "http://…"` (not images, scripts, pages).
  static String? findStream(String html, Uri page) {
    final hls = IptvIdn.findM3u8(html, page);
    if (hls != null) return hls;
    final text = html.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
    String abs(String u) => u.startsWith('//') ? '${page.scheme}:$u' : page.resolve(u).toString();
    final mpd = _mpd.firstMatch(text)?.group(0);
    if (mpd != null) return abs(mpd);
    bool media(String u) {
      final l = u.toLowerCase().split('?').first;
      return !u.startsWith('blob:') &&
          !RegExp(r'\.(jpe?g|png|gif|webp|svg|css|js|html?|php|ico|woff2?)$').hasMatch(l);
    }
    for (final m in _mediaAttr.allMatches(text)) {
      final u = m.group(1)!.trim();
      if (u.isNotEmpty && media(u)) return abs(u);
    }
    for (final m in _jsFile.allMatches(text)) {
      final u = m.group(1)!.trim();
      if (media(u)) return abs(u);
    }
    return null;
  }

  static Future<String?> _fromHtml(Uri uri, int depth) async {
    final html = await _getText(uri);
    final direct = findStream(html, uri);
    if (direct != null) return direct;
    if (depth == 0) {
      lastDiagnosis = 'page ${html.length} B, '
          'iframes ${IptvIdn.findIframes(html, uri).length}, '
          'video tags ${RegExp('<video', caseSensitive: false).allMatches(html).length}';
    }
    if (depth >= 2) return null;
    for (final frame in IptvIdn.findIframes(html, uri).take(3)) {
      try {
        final nested = await _fromHtml(frame, depth + 1);
        if (nested != null) return nested;
      } catch (_) {}
    }
    return null;
  }

  static Future<String?> _fromWebView(String pageUrl) async {
    try {
      return await _channel.invokeMethod<String>('resolveWithWebView', <String, String>{
        'url': pageUrl,
        'referer': referer,
      }).timeout(const Duration(seconds: 25));
    } catch (_) {
      return null; // MissingPluginException in tests, timeouts, no WebView
    }
  }

  static Future<String> _getText(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = IptvIdn.userAgent;
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 12));
      request.followRedirects = true;
      request.headers.set(HttpHeaders.refererHeader, referer);
      if (_cookie.isNotEmpty) request.headers.set(HttpHeaders.cookieHeader, _cookie);
      final response = await request.close().timeout(const Duration(seconds: 15));
      _rememberCookies(response);
      final body = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('NaturalBD returned HTTP ${response.statusCode}');
      }
      return body;
    } finally {
      client.close(force: true);
    }
  }
}
