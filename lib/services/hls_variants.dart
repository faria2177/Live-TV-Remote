import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One video quality ("variant") of an HLS master playlist.
class HlsVariant {
  const HlsVariant({
    required this.uri,
    required this.height,
    required this.bandwidth,
    this.codecs = '',
  });

  final Uri uri;
  final int height; // 0 when the playlist does not say
  final int bandwidth; // bits per second, 0 when unknown
  final String codecs;

  String get label {
    final res = height > 0 ? '${height}p' : 'Quality';
    if (bandwidth <= 0) return res;
    final mbps = bandwidth / 1000000;
    return mbps >= 1
        ? '$res · ${mbps.toStringAsFixed(1)} Mbps'
        : '$res · ${(bandwidth / 1000).round()} kbps';
  }

  /// HEVC/H.265 is the usual reason a TV plays sound without picture.
  bool get isHevc => RegExp(r'\b(hvc1|hev1)\b', caseSensitive: false).hasMatch(codecs);
}

class HlsVariants {
  HlsVariants._();

  static final _attr = RegExp(r'''([A-Z0-9-]+)=("[^"]*"|[^,]*)''');

  /// Parses `#EXT-X-STREAM-INF` entries. Returns an empty list for a media
  /// (non-master) playlist. One entry per height (highest bitrate wins),
  /// best quality first.
  static List<HlsVariant> parse(String text, Uri base) {
    if (!text.contains('#EXT-X-STREAM-INF')) return const <HlsVariant>[];
    final lines = const LineSplitter().convert(text).map((l) => l.trim()).toList();
    final found = <HlsVariant>[];
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final attrs = <String, String>{};
      for (final m in _attr.allMatches(lines[i].substring(lines[i].indexOf(':') + 1))) {
        attrs[m.group(1)!] = m.group(2)!.replaceAll('"', '');
      }
      String? path;
      for (var j = i + 1; j < lines.length; j++) {
        if (lines[j].isEmpty) continue;
        if (lines[j].startsWith('#')) {
          if (lines[j].startsWith('#EXT-X-STREAM-INF')) break;
          continue;
        }
        path = lines[j];
        break;
      }
      if (path == null) continue;
      Uri uri;
      try {
        uri = base.resolve(path);
      } catch (_) {
        continue;
      }
      final res = attrs['RESOLUTION'] ?? '';
      final height = int.tryParse(res.contains('x') ? res.split('x').last : '') ?? 0;
      found.add(HlsVariant(
        uri: uri,
        height: height,
        bandwidth: int.tryParse(attrs['AVERAGE-BANDWIDTH'] ?? attrs['BANDWIDTH'] ?? '') ?? 0,
        codecs: attrs['CODECS'] ?? '',
      ));
    }
    final byHeight = <int, HlsVariant>{};
    for (final v in found) {
      final key = v.height > 0 ? v.height : -v.bandwidth; // unknown heights stay separate
      final prev = byHeight[key];
      if (prev == null || prev.bandwidth < v.bandwidth) byHeight[key] = v;
    }
    final list = byHeight.values.toList()
      ..sort((a, b) {
        final h = b.height.compareTo(a.height);
        return h != 0 ? h : b.bandwidth.compareTo(a.bandwidth);
      });
    return list;
  }

  /// The variant to play for a preferred [height]: exact match, else the
  /// closest lower one, else the lowest available.
  static HlsVariant? pick(List<HlsVariant> variants, int height) {
    if (variants.isEmpty || height <= 0) return null;
    for (final v in variants) {
      if (v.height == height) return v;
    }
    for (final v in variants) {
      if (v.height > 0 && v.height < height) return v;
    }
    return variants.last;
  }

  /// First variant that is not HEVC (TV-friendly), for audio-only recovery.
  static HlsVariant? playableFallback(List<HlsVariant> variants) {
    if (variants.isEmpty) return null;
    final avc = variants.where((v) => !v.isHevc).toList();
    return avc.isNotEmpty ? avc.first : variants.first;
  }

  static Future<List<HlsVariant>> fetch(Uri master,
      {Map<String, String> headers = const <String, String>{}}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(master).timeout(const Duration(seconds: 12));
      request.followRedirects = true;
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((_) {});
        throw HttpException('Playlist HTTP ${response.statusCode}');
      }
      final text = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 15));
      return parse(text, response.redirects.isNotEmpty
          ? master.resolve(response.redirects.last.location.toString())
          : master);
    } finally {
      client.close(force: true);
    }
  }
}
