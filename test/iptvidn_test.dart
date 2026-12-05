import 'package:flutter_test/flutter_test.dart';
import 'package:live_tv_remote/services/iptvidn.dart';
import 'package:live_tv_remote/services/playlist_repository.dart';

const _home = '''
<html><body>
<div class="item news"><a onclick="tv.location.href='play.php?stream=SOMOY-TV'"><img src="assets/images/somoy tv.jpg"></a></div>
<div class="item lsports sports"><a onclick="tv.location.href='play.php?stream=T-SPORTS'"><img src="assets/images/tsports.jpg"></a></div>
<div class="item sports"><a onclick="tv.location.href='play.php?stream=T-SPORTS'"><img src="assets/images/tsports.jpg"></a></div>
<div class="item kids"><a onclick="tv.location.href='play.php?stream=cartoon_network'"><img src="/assets/images/cn.png"></a></div>
<div class="footer">no channel here</div>
</body></html>
''';

void main() {
  test('parses IPTVIDN home page into grouped channels', () {
    final channels = IptvIdn.parseHome(_home);
    expect(channels, hasLength(3));
    // Order: News, Bangla, Live Sports, Sports, … Kids; duplicates merged.
    expect(channels[0].name, 'Somoy TV');
    expect(channels[0].group, 'News');
    expect(channels[0].logo, 'http://iptvidn.com/assets/images/somoy%20tv.jpg');
    expect(channels[1].name, 'T Sports');
    expect(channels[1].group, 'Live Sports');
    expect(channels[1].url, 'http://iptvidn.com/play.php?stream=T-SPORTS');
    expect(channels[2].name, 'Cartoon Network');
    expect(channels[2].group, 'Kids');
    expect(IptvIdn.isChannelPage(channels[2].url), isTrue);
  });

  test('BBC News, BBC Earth and CNN are always last', () {
    const html = '''
<div class="item news"><a onclick="x='play.php?stream=CNN'"></a></div>
<div class="item news"><a onclick="x='play.php?stream=BBC-NEWS'"></a></div>
<div class="item documentary"><a onclick="x='play.php?stream=BBC_EARTH'"></a></div>
<div class="item kids"><a onclick="x='play.php?stream=DUURONTO'"></a></div>
<div class="item news"><a onclick="x='play.php?stream=SOMOY-TV'"></a></div>
''';
    final names = IptvIdn.parseHome(html).map((c) => c.name).toList();
    expect(names, <String>['Somoy TV', 'Duuronto', 'BBC NEWS', 'BBC Earth', 'CNN']);
  });

  test('repository detects the IPTVIDN server', () {
    final repo = PlaylistRepository();
    expect(repo.parse(_home, baseUri: Uri.parse(IptvIdn.homeUrl)), hasLength(3));
    expect(IptvIdn.isServerUrl(IptvIdn.homeUrl), isTrue);
    expect(IptvIdn.isServerUrl(PlaylistRepository.defaultChannelsUrl), isFalse);
    expect(() => IptvIdn.parseHome('<html></html>'), throwsFormatException);
  });

  test('finds .m3u8 links and iframes in play.php pages', () {
    final page = Uri.parse('http://iptvidn.com/play.php?stream=T-SPORTS');
    expect(
      IptvIdn.findM3u8('var src = "http:\\/\\/cdn.example\\/live\\/index.m3u8?token=1&amp;x=2";', page),
      'http://cdn.example/live/index.m3u8?token=1&x=2',
    );
    expect(IptvIdn.findM3u8("file: '//cdn.example/a.m3u8'", page), 'http://cdn.example/a.m3u8');
    expect(IptvIdn.findM3u8('<p>nothing</p>', page), isNull);
    expect(IptvIdn.findIframes('<iframe src="player/embed.php?id=7"></iframe>', page).single.toString(),
        'http://iptvidn.com/player/embed.php?id=7');
  });
}
