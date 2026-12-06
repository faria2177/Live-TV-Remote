import 'package:flutter_test/flutter_test.dart';
import 'package:live_tv_remote/services/hls_variants.dart';

const _master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.4d401e,mp4a.40.2"
360/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="hvc1.1.6.L120,mp4a.40.2"
1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720,CODECS="avc1.64001f,mp4a.40.2"
720/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
720b/index.m3u8
''';

void main() {
  final base = Uri.parse('https://cdn.example/live/master.m3u8?t=1');

  test('parses variants best first, one per height', () {
    final v = HlsVariants.parse(_master, base);
    expect(v.map((e) => e.height), <int>[1080, 720, 360]);
    expect(v[1].uri.toString(), 'https://cdn.example/live/720/index.m3u8');
    expect(v[0].isHevc, isTrue);
    expect(v[1].label, '720p · 2.5 Mbps');
  });

  test('pick exact, lower, or lowest', () {
    final v = HlsVariants.parse(_master, base);
    expect(HlsVariants.pick(v, 720)!.height, 720);
    expect(HlsVariants.pick(v, 480)!.height, 360);
    expect(HlsVariants.pick(v, 240)!.height, 360);
    expect(HlsVariants.pick(v, 0), isNull);
  });

  test('audio-only fallback avoids HEVC', () {
    final v = HlsVariants.parse(_master, base);
    expect(HlsVariants.playableFallback(v)!.height, 720);
  });

  test('media playlist has no variants', () {
    expect(HlsVariants.parse('#EXTM3U\n#EXTINF:6,\nseg1.ts\n', base), isEmpty);
  });
}
