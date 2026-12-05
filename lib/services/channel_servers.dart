import 'package:flutter/material.dart';

import 'iptvidn.dart';
import 'playlist_repository.dart';

/// Channel servers the user can switch between (guide toolbar / Settings).
@immutable
class ChannelServer {
  const ChannelServer({
    required this.id,
    required this.name,
    required this.description,
    required this.url,
    required this.icon,
  });

  final String id;
  final String name;
  final String description;
  final String url;
  final IconData icon;

  static const main = ChannelServer(
    id: 'main',
    name: 'Live TV',
    description: 'Default channel list · updates automatically',
    url: PlaylistRepository.defaultChannelsUrl,
    icon: Icons.live_tv_rounded,
  );

  static const iptvIdn = ChannelServer(
    id: 'iptvidn',
    name: 'IPTVIDN',
    description: 'BDIX / ISP network channels',
    url: IptvIdn.homeUrl,
    icon: Icons.dns_rounded,
  );

  static const all = <ChannelServer>[main, iptvIdn];

  /// The server a playlist URL belongs to (null for anything else).
  static ChannelServer? of(String url) {
    if (url == main.url) return main;
    if (IptvIdn.isServerUrl(url)) return iptvIdn;
    return null;
  }
}
