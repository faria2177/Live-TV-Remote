import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_tv_remote/services/naturalbd.dart';
import 'package:live_tv_remote/services/playlist_repository.dart';

String _product(String slug, String name, String img) => '''
<div class="product">
  <div class="product-image mb-1"> <a class="d-inline-block position-relative stretched-link" href="http://naturalbd.com/live-tv/$slug.html"> <img class="img-fluid" src="http://naturalbd.com/uploads/resizer.php?file=tv_image/$img&width=226&height=127&action=resize&quality=60" alt="$name"> </a> </div>
  <div class="product-title"> <a class="d-inline-block" href="http://naturalbd.com/live-tv/$slug.html">
    <div class="mb-0 font-weight-bold font-size-1">$name</div>
  </a> </div>
</div>''';

String _section(String title, List<String> products) => '''
<section class="bg-gray-1100 dark"><div class="row"><div class="js-slick-carousel">
${products.join('\n')}
</div><header><h5 class="text-white display-7 mb-3 font-weight-semi-bold">$title</h5></header></div></section>''';

final _home = '''
<html><body><a href="http://naturalbd.com/live-tv/category/sports.html">Sports</a>
${_section('Featured TV Channels', [_product('btv', 'BTV', 'btv.jpg'), _product('tsports-1', 'TSports-1', 'tsports.jpg')])}
${_section('All TV Channels', [_product('btv', 'BTV', 'btv.jpg'), _product('tsports-1', 'TSports-1', 'tsports.jpg'), _product('somoy-tv', 'Somoy TV', 'somoy-tv.jpg'), _product('makkah-live', 'Makkah Live', 'makkah-live.jpg')])}
${_section('Sports', [_product('tsports-1', 'TSports-1', 'tsports.jpg')])}
${_section('Bangla', [_product('somoy-tv', 'Somoy TV', 'somoy-tv.jpg')])}
${_section('General', [_product('makkah-live', 'Makkah Live', 'makkah-live.jpg')])}
</body></html>''';

void main() {
  test('parses live-tv.html into categories in guide order', () {
    final channels = NaturalBd.parseHome(_home);
    expect(channels.map((c) => c.name), <String>['Somoy TV', 'TSports-1', 'Makkah Live', 'BTV']);
    expect(channels.map((c) => c.group), <String>['Bangla', 'Sports', 'General', 'Others']);
    expect(channels[1].url, 'http://naturalbd.com/live-tv/tsports-1.html');
    expect(channels[1].logo, contains('tv_image/tsports.jpg'));
    expect(NaturalBd.isChannelPage(channels[0].url), isTrue);
  });

  test('server and channel URLs are recognised', () {
    expect(NaturalBd.isServerUrl(NaturalBd.homeUrl), isTrue);
    expect(NaturalBd.isChannelPage('http://naturalbd.com/live-tv/category/sports.html'), isFalse);
    expect(NaturalBd.isChannelPage('http://naturalbd.com/live-tv/btv.html'), isTrue);
    expect(() => NaturalBd.parseHome('<html></html>'), throwsFormatException);
  });

  test('repository detects the NaturalBD server page', () {
    final channels = PlaylistRepository()
        .parse(_home, baseUri: Uri.parse(NaturalBd.homeUrl));
    expect(channels, hasLength(4));
  });

  test('finds streams in different player setups', () {
    final page = Uri.parse('http://naturalbd.com/live-tv/btv.html');
    expect(NaturalBd.findStream('<video src="http://10.0.0.5:8080/live/btv.m3u8"></video>', page),
        'http://10.0.0.5:8080/live/btv.m3u8');
    expect(NaturalBd.findStream('<video><source src="/streams/btv/index.mpd"></video>', page),
        'http://naturalbd.com/streams/btv/index.mpd');
    expect(NaturalBd.findStream('<video id="v"><source src="http://172.16.1.2/hls/btv" type="application/x-mpegURL"></video>', page),
        'http://172.16.1.2/hls/btv');
    expect(NaturalBd.findStream('jwplayer("p").setup({ file: "http://172.16.1.2:1935/live/btv/playlist" });', page),
        'http://172.16.1.2:1935/live/btv/playlist');
    expect(NaturalBd.findStream('<img src="http://naturalbd.com/a.jpg"><script src="http://x/app.js"></script>', page),
        isNull);
  });

  test('real channel page (btv.html): token stream from the Video.js setup', () {
    final html = File('test/fixtures/naturalbd_btv.html').readAsStringSync();
    final page = Uri.parse('http://naturalbd.com/live-tv/btv.html');
    final stream = NaturalBd.findStream(html, page)!;
    expect(stream, startsWith('http://cdn.naturalbd.com:8083/btv/index.m3u8?token='));
    expect(Uri.parse(stream).queryParameters['token'], isNotEmpty);
  });

  test('bundled offline snapshot parses into all channels', () {
    final html = File('assets/naturalbd_live_tv.html').readAsStringSync();
    final channels = PlaylistRepository()
        .parse(html, baseUri: Uri.parse(NaturalBd.homeUrl));
    expect(channels.length, 58);
    expect(channels.first.group, 'Bangla');
    expect(channels.any((c) => c.name == 'TSports-1' && c.group == 'Sports'), isTrue);
  });
}
