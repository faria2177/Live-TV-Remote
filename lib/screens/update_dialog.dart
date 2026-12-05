import 'package:flutter/material.dart';

import '../services/app_updater.dart';
import '../services/crash_reporter.dart';

enum _Stage { offer, downloading, ready, needsPermission, failed }

/// Remote-friendly update dialog: download with progress, then hand the
/// APK to Android's installer. Every step has an auto-focused button.
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    required this.updater,
    required this.info,
    required this.installed,
  });

  final AppUpdater updater;
  final UpdateInfo info;
  final InstalledVersion installed;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> with WidgetsBindingObserver {
  _Stage _stage = _Stage.offer;
  double? _progress;
  String? _apkPath;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from the "Install unknown apps" screen: try again at once.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _stage == _Stage.needsPermission) {
      _install();
    }
  }

  Future<void> _download() async {
    setState(() {
      _stage = _Stage.downloading;
      _progress = null;
      _error = null;
    });
    try {
      final path = await widget.updater.download(
        widget.info,
        onProgress: (value) {
          if (mounted) setState(() => _progress = value);
        },
      );
      if (!mounted) return;
      _apkPath = path;
      await _install();
    } catch (error, stack) {
      CrashReporter.error('Update download', error, stack);
      if (mounted) {
        setState(() {
          _stage = _Stage.failed;
          _error = '$error'.replaceFirst('HttpException: ', '');
        });
      }
    }
  }

  Future<void> _install() async {
    final path = _apkPath;
    if (path == null) return;
    try {
      if (!await widget.updater.canInstall()) {
        if (mounted) setState(() => _stage = _Stage.needsPermission);
        return;
      }
      await widget.updater.install(path);
      if (mounted) setState(() => _stage = _Stage.ready);
    } catch (error, stack) {
      CrashReporter.error('Update install', error, stack);
      if (mounted) {
        setState(() {
          _stage = _Stage.failed;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _allow() async {
    final opened = await widget.updater.openInstallPermission();
    if (!opened && mounted) {
      setState(() {
        _stage = _Stage.failed;
        _error = 'This TV has no "Install unknown apps" screen. Allow it from '
            'Settings > Security & restrictions > Unknown sources.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final List<Widget> body;
    final List<Widget> actions;
    switch (_stage) {
      case _Stage.offer:
        body = <Widget>[
          Text('A new version is available: ${info.label}'),
          const SizedBox(height: 4),
          Text('Installed: ${widget.installed.label}',
              style: const TextStyle(color: Color(0xFFADB7CE))),
          if (info.notes.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Text(info.notes, maxLines: 6, overflow: TextOverflow.ellipsis),
          ],
        ];
        actions = <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Later')),
          FilledButton.icon(
            autofocus: true,
            onPressed: _download,
            icon: const Icon(Icons.system_update),
            label: const Text('Update now'),
          ),
        ];
        break;
      case _Stage.downloading:
        body = <Widget>[
          Text(_progress == null
              ? 'Downloading ${info.label}…'
              : 'Downloading ${info.label}… ${(_progress! * 100).round()}%'),
          const SizedBox(height: 14),
          LinearProgressIndicator(value: _progress),
        ];
        actions = const <Widget>[];
        break;
      case _Stage.needsPermission:
        body = const <Widget>[
          Text('Allow Live TV Remote to install apps, then press Back to return. '
              'The update will continue automatically.'),
        ];
        actions = <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton.icon(
            autofocus: true,
            onPressed: _allow,
            icon: const Icon(Icons.security),
            label: const Text('Allow install'),
          ),
        ];
        break;
      case _Stage.ready:
        body = const <Widget>[
          Text('The Android installer is open. Choose "Install" / "Update" to finish.'),
        ];
        actions = <Widget>[
          TextButton(onPressed: _install, child: const Text('Open installer again')),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ];
        break;
      case _Stage.failed:
        body = <Widget>[
          Text('Update failed: ${_error ?? 'unknown error'}',
              style: const TextStyle(color: Color(0xFFFF8A8A))),
        ];
        actions = <Widget>[
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          FilledButton(autofocus: true, onPressed: _download, child: const Text('Retry')),
        ];
        break;
    }
    return PopScope(
      canPop: _stage != _Stage.downloading,
      child: AlertDialog(
        backgroundColor: const Color(0xFF171C2C),
        title: const Row(children: <Widget>[
          Icon(Icons.system_update, color: Color(0xFFA99BFF)),
          SizedBox(width: 10),
          Text('App update'),
        ]),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: body,
          ),
        ),
        actions: actions,
      ),
    );
  }
}
