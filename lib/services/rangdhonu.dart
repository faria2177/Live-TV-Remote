import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/channel.dart';

/// Rangdhonu Live TV — Worker-based catalog + token streams.
///
/// Catalog:  GET {worker}/channels  →  { success, channels: [{ id, name, img, cat, url }, ...] }
/// Stream:   channel.url = "rangdhonu://w1:KEY" or "rangdhonu://https://..."
///           → GET {base}/api/token/KEY  →  { url, expires }
///
/// Matches the same pattern as [IptvIdn]: list is loaded into the guide;
/// the real .m3u8 is resolved only when the user tunes a channel.
class Rangdhonu {
  Rangdhonu._();

  /// Primary + fallback workers (same order as the web app).
  static const workerBases = <String>[
    'https://live.rangdhonu.live',
    'https://live.indiansserials.com',
  ];

  /// Pseudo server URL stored as the playlist source when Rangdhonu is selected.
  static const catalogUrl = 'https://live.indiansserials.com/channels';

  static const scheme = 'rangdhonu';
  static const userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// Browser page origin (www) — stream CDN / Cloudflare checks this.
  static const origin = 'https://www.rangdhonu.live';

  /// Headers for catalog + token API (Cloudflare / Worker).
  static const requestHeaders = <String, String>{
    'User-Agent': userAgent,
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'en-US,en;q=0.9',
    'Origin': origin,
    'Referer': '$origin/',
    'Sec-Ch-Ua':
        '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"',
    'Sec-Ch-Ua-Mobile': '?0',
    'Sec-Ch-Ua-Platform': '"Windows"',
    'Sec-Fetch-Dest': 'empty',
    'Sec-Fetch-Mode': 'cors',
    'Sec-Fetch-Site': 'cross-site',
    'Cache-Control': 'no-cache',
  };

  /// Headers for ExoPlayer (proxy-stream playlist + every segment).
  /// Without Sec-Ch-Ua Cloudflare returns 403 → app shows Reconnecting.
  static const playHeaders = <String, String>{
    'User-Agent': userAgent,
    'Accept': '*/*',
    'Accept-Language': 'en-US,en;q=0.9',
    'Origin': origin,
    'Referer': '$origin/',
    'Sec-Ch-Ua':
        '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"',
    'Sec-Ch-Ua-Mobile': '?0',
    'Sec-Ch-Ua-Platform': '"Windows"',
    'Sec-Fetch-Dest': 'empty',
    'Sec-Fetch-Mode': 'cors',
    'Sec-Fetch-Site': 'cross-site',
  };

  /// True when [uri] points at a Rangdhonu worker host.
  static bool isHost(Uri? uri) {
    if (uri == null) return false;
    return workerBases.any((b) => Uri.parse(b).host == uri.host);
  }

  /// Apply Cloudflare-friendly headers on an [HttpClient] request.
  static void applyHeaders(HttpHeaders headers) {
    requestHeaders.forEach(headers.set);
  }

  /// Pretty names (from the web app). Missing keys fall back to raw name.
  static const channelNames = <String, String>{
    'ch1': 'BTV',
    'ch2': 'BTV News',
    'ch3': 'BTV Chattogram',
    'ch4': 'Sangsad Television',
    'ch5': 'NTV',
    'ch6': 'Jamuna TV',
    'ch7': 'Star News',
    'ch8': 'Rangdhonu TV',
    'ch9': 'Channel 1',
    'ch10': 'Channel 24 HD',
    'ch11': 'Ekattor TV',
    'ch12': 'Independent TV',
    'ch13': 'ATN News',
    'ch14': 'Ekhon TV',
    'ch15': 'Boishakhi TV',
    'ch16': 'Channel 9',
    'ch17': 'Bangla Vision',
    'ch18': 'SA TV',
    'ch19': 'Deepto TV',
    'ch20': 'DBC News',
    'ch21': 'Ananda TV',
    'ch22': 'News 24',
    'ch23': 'Maasranga TV',
    'ch24': 'Channel I',
    'ch25': 'Somoy TV',
    'ch26': 'ATN Bangla TV',
    'ch27': 'My Tv',
    'ch28': 'Mohona Tv',
    'ch29': 'Nagorik Tv',
    'ch30': 'Bijoy Tv',
    'ch31': 'Bangla Tv',
    'ch32': 'Asian Tv',
    'ch33': 'G TV',
    'ch34': 'Movie Bangla',
    'ch35': 'R TV',
    'ch36': 'Desh TV',
    'ch37': 'Ruposhi Bangla',
    'ch38': 'Channel S',
    'ch39': 'Ekushe TV',
    'ch40': 'Global TV',
    'ch41': 'Nexus TV',
    'ch42': 'Green TV',
    'ch43': 'T Sports',
    'ch44': 'Eurosport HD',
    'ch45': 'Sony LIV Sports 1',
    'ch46': 'Bein Sports',
    'ch47': 'A Sports',
    'ch48': 'Star Sports 3',
    'ch49': 'Willow TV',
    'ch50': 'Star Sports 1',
    'ch51': 'Star Sports 2',
    'ch52': 'Star Sports SL 1',
    'ch53': 'Star Sports SL 2',
    'ch54': 'Unite8 Sports 1 HD',
    'ch55': 'Unite8 Sports 2',
    'ch56': 'PTV Sports',
    'ch57': 'Sony Sports TEN 1',
    'ch58': 'Sony Sports TEN 2',
    'ch59': 'Sony Sports TEN 3',
    'ch60': 'Sony Sports TEN 4',
    'ch61': 'Sony Sports TEN 5',
    'ch62': 'Ten Cricket',
    'ch63': 'Zee Bangla',
    'ch64': 'Zee Bangla 2',
    'ch65': 'Star Jalsha',
    'ch66': 'Star Jalsha 2',
    'ch67': 'Jalsha Movies HD',
    'ch68': 'Star Plus',
    'ch69': 'COLORS BANGLA',
    'ch70': 'Dangal TV',
    'ch71': 'COLORS HD',
    'ch72': 'COLORS TAMIL',
    'ch73': 'SONY AATH',
    'ch74': 'Zee Cinema HD',
    'ch75': 'Colors Bangla Cinema',
    'ch76': 'Enter 10 Bangla',
    'ch77': 'Z Bangla Sonar',
    'ch78': 'Sony Max',
    'ch79': 'Sun Bangla',
    'ch80': 'COLORS CINEPLEX',
    'ch81': 'Jalsha Movies',
    'ch82': '& TV',
    'ch83': 'PictureTv',
    'ch84': 'Zee Tv',
    'ch85': 'ZB Cartoon TV',
    'ch86': 'Sangeet Bangla',
    'ch87': 'Sangeet Bhojpuri',
    'ch88': '9XM Music',
    'ch89': 'ZOOM Music',
    'ch90': 'Music Mastii',
    'ch91': 'Goldmines SD',
    'ch92': 'Star Movies',
    'ch93': 'Duronto TV',
    'ch94': 'POGO',
    'ch95': 'Discovery Kids',
    'ch96': 'Cartoon Network',
    'ch97': 'Nick',
    'ch98': 'HungamaTV',
    'ch99': 'Sony Sab HD',
    'ch100': 'Sony YaY',
    'ch101': 'Sony BBC Earth',
    'ch102': 'Sony BBC Earth HINDI',
    'ch103': 'Sony Max 2',
    'ch104': 'Sony Pix',
    'ch105': 'Discovery HD',
    'ch106': 'Discovery Bangla',
    'ch107': 'National Geographic',
    'ch108': 'Sony Television',
    'ch109': 'Sony Max HD',
    'ch110': 'Sony Television HD',
    'ch111': 'B4U Movie',
    'ch112': 'HUM TV',
    'ch113': 'HUM Sitaray',
    'ch114': 'Animal Planet',
    'ch115': 'Animal Planet HD',
    'ch116': 'B4U Music',
    'ch117': 'Zee Bollywood',
    'ch118': 'Star Gold HD',
    'ch119': 'Makkah Live',
    'ch120': 'Sony Pal',
    'ch121': 'Sony Wah',
    'ch122': 'Sony Marathi',
    'ch123': 'Sonic Bangla',
    'ch124': 'Bein Sports 2',
    'ch125': 'Bein Sports 3',
    'ch126': 'Akash Aath',
    'ch127': 'Star Gold 2',
    'ch128': 'Star Movies Select HD',
    'ch129': 'History TV 18 HD',
    'ch130': 'Nat Geo Wild',
    'ch131': 'Xplor HD',
    'ch132': 'Travelxp',
    'ch133': 'Premier Sports',
    'ch134': 'Star Bharat',
    'ch135': 'BBC Earth',
    'ch136': 'Rangdhonu Sports',
    'ch137': 'Makkah TV',
    'ch138': 'VisionHDTV',
    'ch139': 'Star Gold Select',
    'ch140': 'Star Gold HD',
    'ch141': 'Rajdhani tv',
    'ch142': 'Biggboss',
    'ch143': 'Star Gold Thrills',
    'ch144': 'Star Gold Romance',
    'ch145': 'DisneyJr',
    'ch146': 'Star Vijay HD',
    'ch147': 'MNX HD',
    'ch148': 'NICK JR',
    'ch149': 'ZEE TV HD',
  };

  static const _tokenCacheTime = Duration(minutes: 4);
  static final _resolved = <String, ({DateTime time, String url})>{};

  /// True when [url] is the Rangdhonu catalog endpoint.
  static bool isServerUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    return workerBases.any((b) {
      final base = Uri.parse(b);
      return uri.host == base.host && uri.path.endsWith('/channels');
    });
  }

  /// True when [url] is a Rangdhonu channel stream key wrapper.
  static bool isChannelUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && uri.scheme == scheme;
  }

  /// Extract the raw stream key (e.g. "w1:abc" or full https URL) from a channel url.
  static String? streamKeyOf(String channelUrl) {
    final trimmed = channelUrl.trim();
    if (!trimmed.startsWith('$scheme:')) return null;
    var full = trimmed.substring(scheme.length + 1); // after "rangdhonu:"
    if (full.startsWith('//')) full = full.substring(2);
    if (full.isEmpty) return null;
    return full;
  }

  /// Build a channel URL from a worker stream key.
  static String channelUrlFor(String streamKey) => '$scheme:$streamKey';

  /// Parse the /channels JSON body into guide channels.
  static List<TvChannel> parseCatalog(String jsonText) {
    final data = jsonDecode(jsonText) as Map<String, dynamic>;
    if (data['success'] != true) {
      throw const FormatException('Rangdhonu catalog: success=false');
    }
    final list = data['channels'];
    if (list is! List || list.isEmpty) {
      throw const FormatException('Rangdhonu catalog: no channels');
    }

    final channels = <TvChannel>[];
    for (final item in list) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final rawName = '${map['name'] ?? ''}';
      final id = '${map['id'] ?? rawName}';
      final display = channelNames[rawName] ?? rawName;
      final logo = '${map['img'] ?? ''}';
      final cat = '${map['cat'] ?? 'Other'}';
      final streamKey = '${map['url'] ?? ''}';
      if (streamKey.isEmpty || streamKey == '#') continue;

      channels.add(TvChannel(
        name: display,
        url: channelUrlFor(streamKey),
        group: cat.isEmpty ? 'Other' : cat,
        logo: logo,
        epgId: 'rangdhonu:$id',
      ));
    }
    if (channels.isEmpty) {
      throw const FormatException('Rangdhonu catalog: all channels empty');
    }
    return channels;
  }

  /// Real playable URL for a Rangdhonu channel URL, or null.
  /// Cached ~4 minutes (tokens are short-lived; pass [forceRefresh] after a 403).
  static Future<String?> resolve(String channelUrl, {bool forceRefresh = false}) async {
    final key = streamKeyOf(channelUrl);
    if (key == null || key.isEmpty) return null;

    final cached = _resolved[key];
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().difference(cached.time) < _tokenCacheTime) {
      return cached.url;
    }

    // Direct HTTP(S) stream — no token needed.
    if (key.startsWith('http://') || key.startsWith('https://')) {
      _resolved[key] = (time: DateTime.now(), url: key);
      return key;
    }

    // w1:KEY or w2:KEY (and rare "w1:foo:bar")
    final parts = key.split(':');
    if (parts.length < 2) return null;
    final prefix = parts[0].toLowerCase();
    final tokenKey = parts.sublist(1).join(':');
    if (tokenKey.isEmpty) return null;
    final baseIndex = prefix == 'w1' ? 0 : (prefix == 'w2' ? 1 : -1);
    if (baseIndex < 0 || baseIndex >= workerBases.length) return null;

    // Prefer the worker that owns the key, then the other.
    final bases = <String>[
      workerBases[baseIndex],
      ...workerBases.where((b) => b != workerBases[baseIndex]),
    ];

    Object? lastError;
    for (final base in bases) {
      try {
        final tokenUrl = Uri.parse('$base/api/token/${Uri.encodeComponent(tokenKey)}');
        final body = await _getJson(tokenUrl);
        final url = body['url']?.toString();
        if (url != null && url.isNotEmpty) {
          // Worker proxy-stream is Cloudflare-protected: ExoPlayer alone gets
          // 403 on segments. Route through a local header-injecting proxy.
          final playable = await RangdhonuProxy.wrapIfNeeded(url);
          _resolved[key] = (time: DateTime.now(), url: playable);
          return playable;
        }
      } catch (e) {
        lastError = e;
      }
    }
    final error = lastError;
    if (error != null) {
      throw error;
    }
    return null;
  }

  static void forget(String channelUrl) {
    final key = streamKeyOf(channelUrl);
    if (key != null) _resolved.remove(key);
  }

  static Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..userAgent = userAgent;
    try {
      final request = await client.getUrl(uri).timeout(const Duration(seconds: 15));
      applyHeaders(request.headers);
      final response = await request.close().timeout(const Duration(seconds: 20));
      final text = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Rangdhonu HTTP ${response.statusCode}');
      }
      return jsonDecode(text) as Map<String, dynamic>;
    } finally {
      client.close(force: true);
    }
  }
}

/// Local loopback proxy so ExoPlayer receives Cloudflare-protected HLS with
/// full browser headers (playlist + every segment).
///
/// Uses query-parameter mapping (not path) so base64 padding survives routing.
class RangdhonuProxy {
  RangdhonuProxy._();

  static HttpServer? _server;
  static int? _port;
  static Future<void>? _starting;

  /// Short id -> original remote URL (playlist or segment).
  static final Map<String, String> _map = <String, String>{};
  static int _seq = 0;

  static Future<void> ensureStarted() async {
    if (_server != null) return;
    if (_starting != null) {
      await _starting;
      return;
    }
    _starting = _bind();
    try {
      await _starting;
    } finally {
      _starting = null;
    }
  }

  static Future<void> _bind() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _port = server.port;
    server.listen(_handle, onError: (_) {});
  }

  static String _register(String remoteUrl) {
    final id = 'r${_seq++}';
    _map[id] = remoteUrl;
    // Cap memory if user surfs many channels.
    if (_map.length > 400) {
      final keys = _map.keys.take(_map.length - 300).toList();
      for (final k in keys) {
        _map.remove(k);
      }
    }
    return id;
  }

  /// If [remoteUrl] is on a Rangdhonu worker host, return a localhost URL that
  /// injects browser headers. Otherwise return [remoteUrl] unchanged.
  static Future<String> wrapIfNeeded(String remoteUrl) async {
    final uri = Uri.tryParse(remoteUrl);
    if (uri == null || !Rangdhonu.isHost(uri)) return remoteUrl;
    await ensureStarted();
    final port = _port;
    if (port == null) return remoteUrl;
    final id = _register(remoteUrl);
    return 'http://127.0.0.1:$port/stream.m3u8?id=$id';
  }

  static Future<void> _handle(HttpRequest request) async {
    try {
      final id = request.uri.queryParameters['id'];
      if (id == null || id.isEmpty) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }
      final remote = _map[id];
      if (remote == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final remoteUri = Uri.parse(remote);
      final isChunk = remoteUri.path.contains('/chunk');
      // Prefer the matching playlist URL as Referer for segment requests.
      String referer = Rangdhonu.origin + '/';
      if (isChunk) {
        final pl = remoteUri.replace(
          path: remoteUri.path.replaceFirst(RegExp(r'/chunk.*$'), '/playlist.m3u8'),
        );
        referer = pl.toString();
      } else if (remote.contains('/proxy-stream/')) {
        referer = remote;
      }

      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 12)
        ..userAgent = Rangdhonu.userAgent
        ..autoUncompress = true;
      try {
        final upstream =
            await client.getUrl(remoteUri).timeout(const Duration(seconds: 15));
        Rangdhonu.applyHeaders(upstream.headers);
        upstream.headers.set(HttpHeaders.refererHeader, referer);
        upstream.headers.set(HttpHeaders.acceptHeader, '*/*');

        final response =
            await upstream.close().timeout(const Duration(seconds: 25));
        final status = response.statusCode;
        final contentType = response.headers.contentType?.toString() ?? '';
        final builder = BytesBuilder(copy: false);
        await for (final chunk
            in response.timeout(const Duration(seconds: 30))) {
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();

        request.response.statusCode = status;
        request.response.headers
            .set(HttpHeaders.accessControlAllowOriginHeader, '*');
        request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');

        final textPreview = bytes.isEmpty
            ? ''
            : utf8.decode(
                bytes.length > 64 ? bytes.sublist(0, 64) : bytes,
                allowMalformed: true,
              );
        final looksLikePlaylist = status == HttpStatus.ok &&
            (contentType.contains('mpegurl') ||
                contentType.contains('application/vnd.apple') ||
                textPreview.trimLeft().startsWith('#EXTM3U'));

        if (looksLikePlaylist) {
          var text = utf8.decode(bytes, allowMalformed: true);
          if (text.trimLeft().startsWith('#EXTM3U')) {
            text = await _rewritePlaylist(text, remoteUri);
            final out = utf8.encode(text);
            request.response.headers.set(
              HttpHeaders.contentTypeHeader,
              'application/vnd.apple.mpegurl',
            );
            request.response.contentLength = out.length;
            request.response.add(out);
            await request.response.close();
            return;
          }
        }

        if (contentType.isNotEmpty) {
          request.response.headers
              .set(HttpHeaders.contentTypeHeader, contentType);
        }
        request.response.contentLength = bytes.length;
        request.response.add(bytes);
        await request.response.close();
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    }
  }

  /// Rewrite worker segment/playlist URLs so ExoPlayer stays on the proxy.
  static Future<String> _rewritePlaylist(String text, Uri playlistUri) async {
    await ensureStarted();
    final port = _port;
    if (port == null) return text;

    final lines = const LineSplitter().convert(text);
    final out = <String>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) {
        // Also rewrite URI= inside EXT tags when present.
        if (trimmed.startsWith('#') && trimmed.contains('URI="')) {
          out.add(_rewriteExtUri(line, playlistUri, port));
        } else {
          out.add(line);
        }
        continue;
      }
      Uri seg;
      try {
        seg = playlistUri.resolve(trimmed);
      } catch (_) {
        out.add(line);
        continue;
      }
      if (Rangdhonu.isHost(seg)) {
        final id = _register(seg.toString());
        out.add('http://127.0.0.1:$port/seg.ts?id=$id');
      } else {
        out.add(seg.toString());
      }
    }
    return out.join('\n');
  }

  static String _rewriteExtUri(String line, Uri playlistUri, int port) {
    final re = RegExp(r'URI="([^"]+)"');
    return line.replaceAllMapped(re, (m) {
      try {
        final seg = playlistUri.resolve(m.group(1)!);
        if (!Rangdhonu.isHost(seg)) return m.group(0)!;
        final id = _register(seg.toString());
        return 'URI="http://127.0.0.1:$port/seg.ts?id=$id"';
      } catch (_) {
        return m.group(0)!;
      }
    });
  }
}
