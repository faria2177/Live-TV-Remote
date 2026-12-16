import 'package:flutter/material.dart';

import '../models/channel.dart';
import '../services/channel_servers.dart';
import '../services/hls_variants.dart';

class PlaylistSelection {
  const PlaylistSelection({
    required this.text,
    required this.channels,
    this.url,
  });

  final String text;
  final List<TvChannel> channels;
  final String? url;
}

/// What the user picked in Settings; the TV screen carries it out.
enum SettingsAction { reloadChannels, checkUpdate, diagnostics }

const _accent = Color(0xFFA99BFF);
const _panel = Color(0xFF141A2B);
const _muted = Color(0xFF9DAEC9);

/// Remote-first Settings: channel server, channel list and app options.
/// Pops with a [ChannelServer] or a [SettingsAction] (null = closed).
class SettingsDialog extends StatelessWidget {
  const SettingsDialog({
    super.key,
    required this.currentUrl,
    this.appVersion = '',
  });

  final String currentUrl;
  final String appVersion;

  @override
  Widget build(BuildContext context) {
    final current = ChannelServer.of(currentUrl);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 64, vertical: 24),
      backgroundColor: const Color(0xFF0E1322),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(26),
        side: const BorderSide(color: Color(0xFF262F48)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 640),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(30, 26, 30, 28),
          child: FocusTraversalGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.tune_rounded, color: _accent, size: 26),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const Text('Settings',
                            style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
                        Text(
                          appVersion.isEmpty
                              ? 'Live TV Remote'
                              : 'Live TV Remote · version $appVersion',
                          style: const TextStyle(color: _muted, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ]),
                const SizedBox(height: 26),
                const _SectionLabel('CHANNEL SERVER'),
                ServerGrid(
                  current: current,
                  focus: current ?? ChannelServer.all.first,
                  onPick: (server) => Navigator.pop(context, server),
                ),
                const SizedBox(height: 24),
                const _SectionLabel('CHANNELS'),
                SettingsTile(
                  icon: Icons.sync_rounded,
                  title: 'Reload channel list',
                  subtitle: 'Get the latest channels from ${current?.name ?? 'the current server'}',
                  onPressed: () => Navigator.pop(context, SettingsAction.reloadChannels),
                ),
                const SizedBox(height: 24),
                const _SectionLabel('APP'),
                SettingsTile(
                  icon: Icons.system_update_rounded,
                  title: 'Check for updates',
                  subtitle: appVersion.isEmpty
                      ? 'Install the newest version'
                      : 'Installed: $appVersion',
                  onPressed: () => Navigator.pop(context, SettingsAction.checkUpdate),
                ),
                const SizedBox(height: 10),
                SettingsTile(
                  icon: Icons.monitor_heart_outlined,
                  title: 'Diagnostics',
                  subtitle: 'Playback and crash report for troubleshooting',
                  onPressed: () => Navigator.pop(context, SettingsAction.diagnostics),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows the server choice on its own (guide toolbar button).
class ServerPickerDialog extends StatelessWidget {
  const ServerPickerDialog({super.key, required this.currentUrl});

  final String currentUrl;

  @override
  Widget build(BuildContext context) {
    final current = ChannelServer.of(currentUrl);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 64, vertical: 24),
      backgroundColor: const Color(0xFF0E1322),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(26),
        side: const BorderSide(color: Color(0xFF262F48)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(30, 26, 30, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text('Switch server',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Choose where channels are loaded from',
                  style: TextStyle(color: _muted)),
              const SizedBox(height: 20),
              ServerGrid(
                current: current,
                // Focus the next server: one OK press switches.
                focus: current == null
                    ? ChannelServer.all.first
                    : ChannelServer.all[(ChannelServer.all.indexOf(current) + 1) %
                        ChannelServer.all.length],
                onPick: (server) => Navigator.pop(context, server),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Server cards, two per row (room for more servers on a TV screen).
class ServerGrid extends StatelessWidget {
  const ServerGrid({
    super.key,
    required this.current,
    required this.focus,
    required this.onPick,
  });

  final ChannelServer? current;
  final ChannelServer focus;
  final ValueChanged<ChannelServer> onPick;

  @override
  Widget build(BuildContext context) {
    const all = ChannelServer.all;
    final rows = <Widget>[];
    for (var i = 0; i < all.length; i += 2) {
      Widget card(ChannelServer server) => ServerCard(
            server: server,
            selected: server == current,
            autofocus: server == focus,
            onPressed: () => onPick(server),
          );
      rows.add(Padding(
        padding: EdgeInsets.only(top: i == 0 ? 0 : 14),
        child: Row(children: <Widget>[
          Expanded(child: card(all[i])),
          const SizedBox(width: 14),
          Expanded(child: i + 1 < all.length ? card(all[i + 1]) : const SizedBox()),
        ]),
      ));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 10),
        child: Text(text,
            style: const TextStyle(
                color: _muted, fontSize: 13, letterSpacing: 1.6,
                fontWeight: FontWeight.w600)),
      );
}

/// Focusable surface with a clear TV focus ring.
class _FocusSurface extends StatefulWidget {
  const _FocusSurface({
    required this.child,
    required this.onPressed,
    this.autofocus = false,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback onPressed;
  final bool autofocus;
  final bool selected;

  @override
  State<_FocusSurface> createState() => _FocusSurfaceState();
}

class _FocusSurfaceState extends State<_FocusSurface> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final borderColor = _focused
        ? Colors.white
        : widget.selected ? _accent : const Color(0xFF262F48);
    return AnimatedScale(
      scale: _focused ? 1.02 : 1,
      duration: const Duration(milliseconds: 120),
      child: Material(
        color: _focused
            ? const Color(0xFF232C47)
            : widget.selected ? const Color(0xFF1C1F3F) : _panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: borderColor, width: _focused ? 2.5 : 1.5),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: widget.autofocus,
          onTap: widget.onPressed,
          onFocusChange: (value) => setState(() => _focused = value),
          focusColor: Colors.transparent,
          child: widget.child,
        ),
      ),
    );
  }
}

class ServerCard extends StatelessWidget {
  const ServerCard({
    super.key,
    required this.server,
    required this.selected,
    required this.onPressed,
    this.autofocus = false,
  });

  final ChannelServer server;
  final bool selected;
  final bool autofocus;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => _FocusSurface(
        autofocus: autofocus,
        selected: selected,
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(children: <Widget>[
            Icon(server.icon, size: 34, color: selected ? _accent : const Color(0xFFC9D2E6)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(server.name,
                      style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(server.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 13.5)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            selected
                ? Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: _accent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Text('ACTIVE',
                        style: TextStyle(color: _accent, fontSize: 11.5,
                            fontWeight: FontWeight.w700, letterSpacing: 1)),
                  )
                : const Icon(Icons.radio_button_unchecked, color: Color(0xFF5B6684)),
          ]),
        ),
      );
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => _FocusSurface(
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(children: <Widget>[
            Icon(icon, color: const Color(0xFFC9D2E6), size: 26),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(title,
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: const TextStyle(color: _muted, fontSize: 13.5)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: Color(0xFF5B6684)),
          ]),
        ),
      );
}

/// Video quality of the current channel. Pops the chosen height (0 = Auto).
class QualityDialog extends StatelessWidget {
  const QualityDialog({
    super.key,
    required this.variants,
    required this.selectedHeight,
  });

  final List<HlsVariant> variants;
  final int selectedHeight;

  @override
  Widget build(BuildContext context) {
    Widget option(String title, String subtitle, int height) {
      final selected = height == selectedHeight;
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _FocusSurface(
          autofocus: selected,
          selected: selected,
          onPressed: () => Navigator.pop(context, height),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
            child: Row(children: <Widget>[
              Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: selected ? _accent : const Color(0xFF5B6684)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                    if (subtitle.isNotEmpty)
                      Text(subtitle, style: const TextStyle(color: _muted, fontSize: 13)),
                  ],
                ),
              ),
            ]),
          ),
        ),
      );
    }

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 64, vertical: 24),
      backgroundColor: const Color(0xFF0E1322),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(26),
        side: const BorderSide(color: Color(0xFF262F48)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 620),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(26, 24, 26, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text('Video quality',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Remembered for this channel until the app closes',
                  style: TextStyle(color: _muted)),
              const SizedBox(height: 18),
              option('Auto', 'Adjusts to your connection', 0),
              for (final v in variants.where((v) => v.height > 0))
                option('${v.height}p',
                    [
                      if (v.bandwidth > 0) v.label.split(' · ').last,
                      if (v.isHevc) 'HEVC – may show no picture on some TVs',
                    ].join(' · '),
                    v.height),
            ],
          ),
        ),
      ),
    );
  }
}
