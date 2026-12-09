import 'package:flutter/material.dart';

import 'iptvidn.dart';
import 'naturalbd.dart';
import 'playlist_repository.dart';
import 'rangdhonu.dart';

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

  static const rangdhonu = ChannelServer(
    id: 'rangdhonu',
    name: 'Rangdhonu',
    description: 'Rangdhonu Live TV channels',
    url: Rangdhonu.catalogUrl,
    icon: Icons.tv_rounded,
  );

  // NaturalBD এখন TorongoPlus playlist থেকে লোড করবে
  static const naturalBd = ChannelServer(
    id: 'naturalbd',
    name: 'NaturalBD',
    description: 'TorongoPlus channels',
    url: 'https://torongoplus.vercel.app/torongoplus-playlist.json',
    icon: Icons.cell_tower_rounded,
  );

  static const all = <ChannelServer>[main, iptvIdn, naturalBd, rangdhonu];

  /// The server a playlist URL belongs to (null for anything else).
  static ChannelServer? of(String url) {
    if (url == main.url) return main;
    if (IptvIdn.isServerUrl(url)) return iptvIdn;
    if (url == naturalBd.url) return naturalBd;
    if (Rangdhonu.isServerUrl(url)) return rangdhonu;
    return null;
  }
}
