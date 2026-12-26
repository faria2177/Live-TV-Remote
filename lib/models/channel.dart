import 'package:flutter/foundation.dart';

@immutable
class TvChannel {
  const TvChannel({
    required this.name,
    required this.url,
    this.group = 'Other',
    this.logo = '',
    this.epgId = '',
    this.headers = const <String, String>{},
    this.drmScheme = '',
    this.drmLicense = '',
  });

  final String name;
  final String url;
  final String group;
  final String logo;
  final String epgId;

  /// Optional HTTP headers required by the CDN (e.g. Toffee).
  final Map<String, String> headers;

  /// DRM scheme when set, e.g. `clearkey`. Empty = no DRM.
  final String drmScheme;

  /// ClearKey license as `kid_hex:key_hex` (or base64 forms normalized upstream).
  final String drmLicense;

  bool get hasClearKey =>
      drmScheme.toLowerCase() == 'clearkey' && drmLicense.contains(':');

  bool get hasHeaders => headers.isNotEmpty;
}
