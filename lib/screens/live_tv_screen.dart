import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../models/channel.dart';
import '../services/m3u_parser.dart';
import '../services/channel_identity.dart';
import '../services/playlist_repository.dart';
import '../services/crash_reporter.dart';
import '../services/guide_focus_navigation.dart';
import '../services/screen_awake_policy.dart';
import '../services/channel_search.dart';
import '../services/app_updater.dart';
import '../services/channel_servers.dart';
import '../services/hls_variants.dart';
import '../services/iptvidn.dart';
import '../services/naturalbd.dart';
import '../services/pb_tv.dart';
import '../services/rangdhonu.dart';
import 'playlist_dialog.dart';
import 'update_dialog.dart';

class LiveTvScreen extends StatefulWidget {
  const LiveTvScreen({super.key});

  @override
  State<LiveTvScreen> createState() => _LiveTvScreenState();
}

class _LiveTvScreenState extends State<LiveTvScreen> with WidgetsBindingObserver {
  static const _remote = MethodChannel('livetv_remote/keys');
  static const _screenAwake = MethodChannel('livetv_remote/screen_awake');
  bool? _lastScreenAwakeRequest;

  bool get _keepAwakeDesired => shouldKeepScreenAwake(
        appIsForeground: _foreground,
        channelSelected: _currentIndex >= 0,
        waitingForVideo: _playerLoading,
        playerAttached: _controller != null,
        hasPlaybackError: _playerError != null,
      );

  void _syncScreenAwake({bool force = false}) {
    final enabled = _keepAwakeDesired;
    if (!force && _lastScreenAwakeRequest == enabled) return;
    _lastScreenAwakeRequest = enabled;
    unawaited(_requestScreenAwake(enabled));
  }

  Future<void> _requestScreenAwake(bool enabled) async {
    try {
      await _screenAwake.invokeMethod<void>('setKeepAwake', enabled);
    } catch (error, stack) {
      // A missing MethodChannel should not crash video playback.
      CrashReporter.error('Keep Screen On', error, stack);
    }
  }

  final _repository = PlaylistRepository();
  final _updater = AppUpdater();
  Timer? _updateTimer;
  DateTime? _lastUpdateCheck;
  bool _updateBusy = false;
  bool _switchingServer = false;

  // Auto-reconnect & stall watchdog (one decoder at a time: cheap TV chips
  // cannot run a second hidden player).
  int _reconnectAttempts = 0;
  int _failureHandledGeneration = -1;
  String? _reconnectNote;
  Timer? _reconnectTimer;
  Timer? _watchdog;
  bool _audioOnly = false;

  // Current stream (before quality selection) and per-channel quality.
  Uri? _streamUri;
  Map<String, String> _streamHeaders = const <String, String>{};
  String? _streamIptvPage;
  String? _streamKey;
  final Map<String, int> _qualityByChannel = <String, int>{};
  String _appVersionLabel = '';
  final _focus = FocusNode(debugLabel: 'TV remote input');
  final _listScroll = ScrollController();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Channel search TV keyboard');
  String _searchQuery = '';

  GuideSection _guideSection = GuideSection.channels;
  int _toolbarIndex = 0;
  static const _guideActionCount = 6;
  static const _maxReconnects = 5;

  List<TvChannel> _channels = <TvChannel>[];
  Set<String> _favorites = <String>{};
  VideoPlayerController? _controller;
  VideoPlayerController? _activePlayer;
  // Serializing ExoPlayer initialization/disposal avoids overlapping decoders
  // on TV chipsets that only support one hardware video decoder.
  Future<void> _playbackTask = Future<void>.value();
  int _currentIndex = -1;
  int _highlightIndex = 0;
  int _playbackGeneration = 0;
  bool _loading = true;
  bool _playerLoading = false;
  bool _drawerVisible = false;
  bool _infoVisible = false;
  bool _favoritesOnly = false;
  bool _dialogOpen = false;
  DateTime? _lastBackAt;
  String _playlistUrl = '';
  String? _preferredUrl;
  String? _preferredId;
  // Resume the last channel automatically once per launch (see _restore).
  bool _autoResumeAllowed = false;
  bool _autoResumeDone = false;
  bool _resumeGuardSet = false;
  bool _userActedAtStartup = false;
  Timer? _autoResumeTimer;
  String? _githubEtag;
  bool _hasValidatedOnlineCache = false;
  Set<String> _legacyFavoriteUrls = <String>{};
  bool _foreground = true;
  bool _onlineConfirmed = false;
  DateTime? _lastSyncCheck;
  Timer? _refreshTimer;
  static const _refreshInterval = Duration(minutes: 2);
  String? _sourceError;
  String? _cachedPlaylistText;
  bool _refreshing = false;
  int _selectionEpoch = 0;
  String _numberBuffer = '';
  String? _playerError;
  Timer? _infoTimer;
  Timer? _numberTimer;

  List<int> get _visibleIndices => searchChannelIndices(
        _channels,
        query: _searchQuery,
        allowedIndices: _favoritesOnly
            ? <int>{
                for (var i = 0; i < _channels.length; i++)
                  if (_favorites.contains(stableChannelKey(_channels, i))) i,
              }
            : null,
      );

  TvChannel? get _currentChannel =>
      _currentIndex >= 0 && _currentIndex < _channels.length
          ? _channels[_currentIndex]
          : null;

  @override
  void initState() {
    super.initState();
    CrashReporter.stage('LiveTvScreen.initState');
    _remote.setMethodCallHandler(_handleNativeRemote);
    WidgetsBinding.instance.addObserver(this);
    _refreshTimer = Timer.periodic(_refreshInterval, (_) {
      if (_foreground && !_dialogOpen &&
          _playlistUrl == PlaylistRepository.defaultChannelsUrl) {
        unawaited(_refreshChannels(_playlistUrl));
      }
    });
    unawaited(_restore());
    unawaited(_loadAppVersion());
    // Let the channel guide settle first, then look for a newer GitHub Release.
    _updateTimer = Timer(const Duration(seconds: 25), () => unawaited(_checkForUpdate()));
  }

  Future<void> _loadAppVersion() async {
    try {
      final installed = await _updater.installedVersion();
      if (mounted) setState(() => _appVersionLabel = installed.label);
    } catch (_) {
      // Unit tests and non-Android hosts have no native updater.
    }
  }

  /// Automatic check (silent on errors) or manual check from Settings.
  Future<void> _checkForUpdate({bool manual = false}) async {
    if (_updateBusy || !mounted) return;
    if (!manual && (_dialogOpen || !_foreground)) {
      _updateTimer?.cancel();
      _updateTimer = Timer(const Duration(minutes: 2), () => unawaited(_checkForUpdate()));
      return;
    }
    _updateBusy = true;
    _lastUpdateCheck = DateTime.now();
    try {
      CrashReporter.stage('Checking GitHub Release for app update');
      final installed = await _updater.installedVersion();
      final latest = await _updater.checkForUpdate();
      if (!mounted) return;
      if (latest == null) {
        if (manual) {
          await _showMessage('App update', 'Live TV Remote ${installed.label} is up to date.');
        }
        return;
      }
      if (_dialogOpen) return;
      setState(() => _dialogOpen = true);
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => UpdateDialog(updater: _updater, info: latest, installed: installed),
      );
      if (mounted) setState(() => _dialogOpen = false);
      if (mounted) _focus.requestFocus();
    } on MissingPluginException {
      // No native host (unit tests).
    } catch (error, stack) {
      CrashReporter.error('Update check', error, stack);
      if (manual && mounted) {
        await _showMessage('App update', 'Could not check for updates: '
            '${'$error'.replaceFirst('HttpException: ', '')}');
      }
    } finally {
      _updateBusy = false;
    }
  }

  Future<void> _showMessage(String title, String message) async {
    if (!mounted || _dialogOpen) return;
    setState(() => _dialogOpen = true);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF171C2C),
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Text(message),
        ),
        actions: <Widget>[
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (mounted) setState(() => _dialogOpen = false);
    if (mounted) _focus.requestFocus();
  }


  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncScreenAwake();
    if (_foreground && _playlistUrl == PlaylistRepository.defaultChannelsUrl &&
        (_lastSyncCheck == null ||
         DateTime.now().difference(_lastSyncCheck!) > const Duration(seconds: 30))) {
      unawaited(_refreshChannels(_playlistUrl));
    }
    if (_foreground && !_dialogOpen && _lastUpdateCheck != null &&
        DateTime.now().difference(_lastUpdateCheck!) > const Duration(hours: 6)) {
      unawaited(_checkForUpdate());
    }
  }

  void _restoreFavoriteIdentities(Set<String> oldUrls) {
    if (oldUrls.isEmpty) return;
    var changed = false;
    for (var i = 0; i < _channels.length; i++) {
      if (oldUrls.contains(_channels[i].url)) {
        changed = _favorites.add(stableChannelKey(_channels, i)) || changed;
      }
    }
    if (changed) unawaited(_repository.storeFavoriteIds(_favorites));
  }

  int _savedIndex(List<TvChannel> channels) {
    var index = channelIndexForKey(channels, _preferredId);
    if (index < 0) index = channels.indexWhere((c) => c.url == _preferredUrl);
    return index < 0 ? 0 : index;
  }

  Future<dynamic> _handleNativeRemote(MethodCall call) async {
    if (call.method != 'onRemoteKey' || _dialogOpen) return null;
    _userActedAtStartup = true;
    _autoResumeTimer?.cancel();
    switch (call.arguments) {
      case 'channelUp':
        _changeChannel(1);
        break;
      case 'channelDown':
        _changeChannel(-1);
        break;
      case 'guide':
      case 'menu':
        _openDrawer();
        break;
    }
    return null;
  }

  // Do not start an unverified HLS stream automatically during Activity
  // creation. Some TV firmware terminates the process in a native decoder
  // before Flutter can display or catch an error. Show a usable guide first.
  void _showStartupGuide(int preferredIndex) {
    if (!mounted || _channels.isEmpty) return;
    // A saved channel on this server opens directly; the guide is the fallback.
    final willResume = _canAutoResume(preferredIndex);
    setState(() {
      _currentIndex = -1;
      _highlightIndex = preferredIndex.clamp(0, _channels.length - 1).toInt();
      _drawerVisible = !willResume;
      _guideSection = GuideSection.channels;
      _toolbarIndex = 0;
      _playerLoading = false;
      _infoVisible = false;
    });
    _ensureHighlightedVisible();
    _syncScreenAwake();
    _scheduleAutoResume(
      preferredIndex,
      delay: willResume ? Duration.zero : const Duration(seconds: 2),
    );
  }

  bool get _hasSavedChannel => _preferredId != null || _preferredUrl != null;

  /// TV turned on again: continue the channel last watched on this server.
  /// The guide is shown first (2 s) so a decoder crash cannot hide the UI;
  /// any remote key cancels the resume.
  /// True while the startup auto-resume timer is counting down, so the
  /// idle "Select a channel" placeholder is not shown in the gap.
  bool get _resumePending => _autoResumeTimer?.isActive ?? false;

  bool _canAutoResume(int index) {
    if (_autoResumeDone || !_autoResumeAllowed || !_hasSavedChannel) return false;
    final channels = _channels;
    if (index < 0 || index >= channels.length) return false;
    final key = stableChannelKey(channels, index);
    return key == _preferredId || channels[index].url == _preferredUrl;
  }

  void _scheduleAutoResume(int index, {Duration delay = const Duration(seconds: 2)}) {
    if (!_canAutoResume(index)) return;
    final key = stableChannelKey(_channels, index);
    _autoResumeDone = true;
    _autoResumeTimer?.cancel();
    _autoResumeTimer = Timer(delay, () {
      if (!mounted || _userActedAtStartup || _dialogOpen || _currentIndex >= 0) return;
      if (index >= _channels.length || stableChannelKey(_channels, index) != key) return;
      CrashReporter.stage('Auto-resume last channel ${index + 1}');
      _resumeGuardSet = true;
      unawaited(_repository.storeResumeGuard(true));
      setState(() => _drawerVisible = false);
      _tune(index);
    });
  }

  /// GitHub wins on every launch: cached or bundled snapshots are displayed
  /// only if the network fetch fails. A stored snapshot is not a second source.
  Future<void> _restore() async {
    CrashReporter.stage('GitHub-first catalog startup');
    // GitHub is the default server. The only other remembered server is
    // IPTVIDN, chosen explicitly in Settings; imported playlists are not.
    var sourceUrl = PlaylistRepository.defaultChannelsUrl;
    _playlistUrl = sourceUrl;
    try {
      final cached = await _repository.loadText();
      final storedUrl = await _repository.loadUrl();
      if (storedUrl != null && IptvIdn.isServerUrl(storedUrl)) {
        sourceUrl = IptvIdn.homeUrl;
        _playlistUrl = sourceUrl;
        CrashReporter.stage('IPTVIDN server selected');
      }
      if (storedUrl != null && NaturalBd.isServerUrl(storedUrl)) {
        sourceUrl = NaturalBd.homeUrl;
        _playlistUrl = sourceUrl;
        CrashReporter.stage('NaturalBD server selected');
      }
      if (storedUrl != null && PbTv.isServerUrl(storedUrl)) {
        sourceUrl = PbTv.catalogUrl;
        _playlistUrl = sourceUrl;
        CrashReporter.stage('PB TV server selected');
      }
      if (storedUrl != null && Rangdhonu.isServerUrl(storedUrl)) {
        sourceUrl = Rangdhonu.catalogUrl;
        _playlistUrl = sourceUrl;
        CrashReporter.stage('Rangdhonu server selected');
      }
      _preferredUrl = await _repository.loadLastChannelUrl();
      _preferredId = await _repository.loadLastChannelId();
      // The channel last watched on THIS server wins over the global one.
      final perServer = await _repository.loadLastChannelFor(sourceUrl);
      if (perServer.id != null || perServer.url != null) {
        _preferredId = perServer.id ?? _preferredId;
        _preferredUrl = perServer.url ?? _preferredUrl;
      }
      // Previous launch died while auto-resuming: show the guide this time.
      final crashedWhileResuming = await _repository.loadResumeGuard();
      _autoResumeAllowed = !crashedWhileResuming;
      if (crashedWhileResuming) {
        CrashReporter.stage('Auto-resume skipped: previous resume did not start');
        unawaited(_repository.storeResumeGuard(false));
      }
      _legacyFavoriteUrls = await _repository.loadFavorites();
      _favorites = await _repository.loadFavoriteIds();
      if (!mounted) return;
      // Trust only the last successful GitHub catalog, never an imported M3U
      // or an embedded snapshot saved by an older application version.
      if (storedUrl == sourceUrl && cached != null && cached.trim().isNotEmpty) {
        try {
          _repository.parse(cached, baseUri: Uri.parse(sourceUrl));
          _cachedPlaylistText = cached;
          // Earlier builds could save the embedded snapshot under the GitHub
          // URL. Always force a full HTTP 200 on each new app launch before
          // accepting any ETag/304 response. This prevents stale snapshots
          // from being silently treated as authoritative online content.
          _hasValidatedOnlineCache = false;
          _githubEtag = null;
        } catch (error) {
          _cachedPlaylistText = null;
          _githubEtag = null;
          _hasValidatedOnlineCache = false;
          CrashReporter.error('Invalid previously saved GitHub cache', error);
        }
      }
    } catch (error, stack) {
      // A device-specific SharedPreferences error must never block fetching
      // directly from GitHub (especially on 32-bit Android TVs).
      CrashReporter.error('Preferences read, continuing with GitHub', error, stack);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
    // Do NOT show the bundled fallback list before checking GitHub.
    unawaited(_refreshChannels(sourceUrl));
  }

  Future<void> _showOfflineCatalog() async {
    if (!mounted || _channels.isNotEmpty) return;
    try {
      final cached = _cachedPlaylistText;
      final text = cached ?? await _repository.loadBundledChannels();
      final channels = _repository.parse(
        text,
        baseUri: cached == null
            ? null
            : Uri.parse(PlaylistRepository.defaultChannelsUrl),
      );
      if (!mounted || _channels.isNotEmpty) return;
      setState(() {
        _channels = channels;
        _loading = false;
        _onlineConfirmed = false;
      });
      _restoreFavoriteIdentities(_legacyFavoriteUrls);
      _showStartupGuide(_savedIndex(channels));
      CrashReporter.stage(cached == null
          ? 'Offline bundled fallback displayed'
          : 'Offline saved GitHub catalog displayed');
    } catch (error, stack) {
      CrashReporter.error('Offline channel fallback', error, stack);
      if (mounted) setState(() {
        _loading = false;
        _sourceError = 'Cannot load online or saved channels: $error';
      });
    }
  }

  Future<void> _refreshChannels(String url) async {
    if (_refreshing || url.isEmpty || !mounted) return;
    final epoch = _selectionEpoch;
    final primary = url == PlaylistRepository.defaultChannelsUrl;
    _lastSyncCheck = DateTime.now();
    CrashReporter.stage('GitHub JSON refresh starting');
    setState(() {
      _refreshing = true;
      _sourceError = null;
    });
    try {
      // A 304 response is meaningful ONLY if we have saved the matching
      // validated GitHub body. An embedded snapshot must not be used here.
      final result = await _repository.fetchPlaylistWithMetadata(
        url,
        etag: primary && _hasValidatedOnlineCache
            ? _githubEtag : null,
      );
      if (!mounted || epoch != _selectionEpoch || url != _playlistUrl) return;
      if (result.notModified) {
        if (_channels.isEmpty && _cachedPlaylistText != null) {
          final channels = _repository.parse(
            _cachedPlaylistText!, baseUri: Uri.parse(url),
          );
          await _setPlaylist(
            PlaylistSelection(text: _cachedPlaylistText!, url: url, channels: channels),
            fromRefresh: true,
          );
          if (mounted && _currentIndex == -1 && !_drawerVisible) {
            _restoreFavoriteIdentities(_legacyFavoriteUrls);
            _showStartupGuide(_savedIndex(channels));
          }
        }
        if (mounted) setState(() {
          _onlineConfirmed = true;
          _loading = false;
        });
        return;
      }
      final content = result.text;
      if (content == null) {
        throw const FormatException('The server returned no channel data.');
      }
      // An empty/invalid GitHub catalog never replaces the last valid list.
      final channels = _repository.parse(content, baseUri: Uri.parse(url));
      if (!mounted || epoch != _selectionEpoch || url != _playlistUrl) return;
      final needsUpdate = _cachedPlaylistText != content || _channels.isEmpty ||
          (primary && !_hasValidatedOnlineCache);
      if (needsUpdate) {
        await _setPlaylist(
          PlaylistSelection(text: content, url: url, channels: channels),
          fromRefresh: true,
        );
        if (mounted && _currentIndex == -1 && !_drawerVisible) {
          _restoreFavoriteIdentities(_legacyFavoriteUrls);
          _showStartupGuide(_savedIndex(channels));
        }
      }
      if (!mounted || epoch != _selectionEpoch || url != _playlistUrl) return;
      if (primary) {
        _hasValidatedOnlineCache = true;
        _githubEtag = result.etag;
        try {
          await _repository.storeGithubEtag(result.etag);
        } catch (error) {
          // Disk/prefs failures do not invalidate the successfully fetched feed.
          CrashReporter.error('Could not persist GitHub ETag', error);
        }
      }
      CrashReporter.stage('GitHub JSON refresh successful');
      if (mounted) setState(() {
        _onlineConfirmed = true;
        _loading = false;
      });
    } catch (error, stack) {
      CrashReporter.error('GitHub JSON fetch failure', error, stack);
      if (mounted && epoch == _selectionEpoch && url == _playlistUrl) {
        setState(() {
          _onlineConfirmed = false;
          _sourceError = '${ChannelServer.of(url)?.name ?? 'Channel'} update failed: $error';
        });
        // Use a saved GitHub catalog, or on first install the bundled JSON,
        // only after the primary online fetch failed.
        await _showOfflineCatalog();
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _setPlaylist(PlaylistSelection selection,
      {bool fromRefresh = false, String? preferredKey}) async {
    if (!fromRefresh) _selectionEpoch++;
    if (!mounted) return;
    final oldChannels = _channels;
    final oldIndex = _currentIndex;
    final oldUrl = _currentChannel?.url;
    final activeKey = preferredKey ??
        (oldIndex >= 0 && oldIndex < oldChannels.length
            ? stableChannelKey(oldChannels, oldIndex) : _preferredId);
    final matchingIndex = channelIndexForKey(selection.channels, activeKey);
    final oldVisible = _visibleIndices;
    final oldHighlightKey = _drawerVisible && _highlightIndex < oldVisible.length
        ? stableChannelKey(oldChannels, oldVisible[_highlightIndex]) : null;
    final oldHighlightUrl = _drawerVisible && _highlightIndex < oldVisible.length
        ? oldChannels[oldVisible[_highlightIndex]].url : null;
    final playing = oldIndex >= 0;
    final streamChanged = playing && matchingIndex >= 0 &&
        selection.channels[matchingIndex].url != oldUrl;

    // If there was no stable ID in an older version, URL provides one-time
    // migration. From then on, channel identity is independent of the URL.
    final highlightIndex = channelIndexForKey(selection.channels, oldHighlightKey);
    final migratedHighlight = highlightIndex >= 0 ? highlightIndex :
        selection.channels.indexWhere((e) => e.url == oldHighlightUrl);
    final matchedKey = matchingIndex >= 0
        ? stableChannelKey(selection.channels, matchingIndex) : null;
    final newVisible = searchChannelIndices(
      selection.channels,
      query: _searchQuery,
      allowedIndices: _favoritesOnly
          ? <int>{
              for (var i = 0; i < selection.channels.length; i++)
                if (_favorites.contains(stableChannelKey(selection.channels, i))) i,
            }
          : null,
    );
    final nextHighlight = newVisible.indexOf(migratedHighlight);

    setState(() {
      _channels = selection.channels;
      _cachedPlaylistText = selection.text;
      _playlistUrl = selection.url ?? '';
      _playerError = null;
      _sourceError = null;
      _loading = false;
      if (fromRefresh) {
        _currentIndex = playing && matchingIndex >= 0 ? matchingIndex : -1;
        if (playing && matchingIndex < 0) {
          _drawerVisible = true;
          _controller = null;
          _playerLoading = false;
        }
        // Preserve channel-guide focus when names or URLs are updated.
        if (_drawerVisible && nextHighlight >= 0) {
          _highlightIndex = nextHighlight;
        } else if (_drawerVisible && _channels.isNotEmpty) {
          _highlightIndex = 0;
        }
        if (_drawerVisible && newVisible.isEmpty) {
          _guideSection = GuideSection.search;
        }
      } else {
        _favoritesOnly = false;
        _drawerVisible = false;
      }
    });
    _syncScreenAwake();
    if (matchedKey != null) _preferredId = matchedKey;
    if (!fromRefresh) {
      _githubEtag = null;
      _hasValidatedOnlineCache = false;
      _onlineConfirmed = false;
    }

    if (fromRefresh) {
      if (playing && matchingIndex < 0) {
        _playbackGeneration++;
        _queuePlayerCleanup();
      } else if (streamChanged) {
        // New URL for SAME logical channel: retune serially; do not keep
        // playing an expired token, and never allocate two decoders together.
        _tune(matchingIndex);
      }
      _ensureHighlightedVisible();
    } else if (selection.channels.isNotEmpty) {
      final first = matchingIndex < 0 ? 0 : matchingIndex;
      _tune(first);
    }
    try {
      await _repository.storePlaylist(selection.text, url: selection.url);
    } catch (error, stack) {
      CrashReporter.error('Could not cache channel catalog', error, stack);
    }
  }

  String get _serverName => ChannelServer.of(_playlistUrl)?.name ?? 'Custom list';

  Future<void> _openSettings() async {
    if (_dialogOpen) return;
    setState(() => _dialogOpen = true);
    final result = await showDialog<Object>(
      context: context,
      barrierDismissible: true,
      builder: (context) => SettingsDialog(
        currentUrl: _playlistUrl,
        appVersion: _appVersionLabel,
      ),
    );
    if (!mounted) return;
    setState(() => _dialogOpen = false);
    _focus.requestFocus();
    if (result is ChannelServer) {
      await _switchServer(result);
    } else if (result == SettingsAction.reloadChannels) {
      if (_playlistUrl.isNotEmpty && !_refreshing) {
        await _refreshChannels(_playlistUrl);
      }
    } else if (result == SettingsAction.checkUpdate) {
      await _checkForUpdate(manual: true);
    } else if (result == SettingsAction.diagnostics) {
      await CrashReporter.openFinder();
    }
  }

  /// Guide toolbar: choose the channel server directly.
  Future<void> _openServerPicker() async {
    if (_dialogOpen) return;
    setState(() => _dialogOpen = true);
    final server = await showDialog<ChannelServer>(
      context: context,
      barrierDismissible: true,
      builder: (context) => ServerPickerDialog(currentUrl: _playlistUrl),
    );
    if (!mounted) return;
    setState(() => _dialogOpen = false);
    _focus.requestFocus();
    if (server != null) await _switchServer(server);
  }

  /// Loads [server]'s channel list and makes it current. The choice is
  /// remembered (IPTVIDN) or restores the default list. On failure the
  /// current channels stay as they are.
  Future<void> _switchServer(ChannelServer server) async {
    if (_switchingServer || !mounted) return;
    if (server.url == _playlistUrl && _channels.isNotEmpty) {
      if (!_refreshing) await _refreshChannels(_playlistUrl);
      return;
    }
    _switchingServer = true;
    setState(() {
      _loading = true;
      _drawerVisible = false;
      _sourceError = null;
    });
    CrashReporter.stage('Switching server to ${server.id}');
    try {
      final text = await _repository.fetchPlaylist(server.url);
      final channels = _repository.parse(text, baseUri: Uri.parse(server.url));
      if (channels.isEmpty) throw const FormatException('No channels found.');
      if (!mounted) return;
      // Open the channel last watched on this server, not the other server's.
      final remembered = await _repository.loadLastChannelFor(server.url);
      var preferredKey = remembered.id;
      if (preferredKey == null && remembered.url != null) {
        final i = channels.indexWhere((c) => c.url == remembered.url);
        if (i >= 0) preferredKey = stableChannelKey(channels, i);
      }
      if (!mounted) return;
      await _setPlaylist(
        PlaylistSelection(text: text, url: server.url, channels: channels),
        preferredKey: preferredKey ?? '',
      );
      if (mounted) setState(() => _onlineConfirmed = true);
    } catch (error, stack) {
      CrashReporter.error('Server switch ${server.id}', error, stack);
      if (!mounted) return;
      setState(() => _loading = false);
      await _showMessage(
        'Server unavailable',
        "Couldn't load ${server.name}. "
        '${server == ChannelServer.iptvIdn ? 'IPTVIDN works only on a BDIX / ISP network. ' : ''}'
        '${server == ChannelServer.rangdhonu ? 'Rangdhonu needs a working Worker connection. ' : ''}'
        'The current channels were kept.\n\n'
        '${'$error'.replaceFirst('HttpException: ', '').replaceFirst('FormatException: ', '')}',
      );
    } finally {
      _switchingServer = false;
    }
  }

  Future<void> _saveLastChannel(String url, String identity) async {
    try {
      await _repository.storeLastChannelId(identity);
      await _repository.storeLastChannel(url);
      await _repository.storeLastChannelFor(_playlistUrl, identity, url);
    } catch (error) {
      debugPrint('Cannot remember channel: $error');
    }
  }

  void _tune(int target, {bool reconnect = false}) {
    if (!mounted || target < 0 || target >= _channels.length) return;
    CrashReporter.stage('Tuning channel ${target + 1} (without URL)');
    final generation = ++_playbackGeneration;
    _watchdog?.cancel();
    _reconnectTimer?.cancel();
    if (!reconnect) {
      _reconnectAttempts = 0;
      _reconnectNote = null;
    }
    _audioOnly = false;
    _numberTimer?.cancel();
    final item = _channels[target];
    final uri = Uri.tryParse(item.url);
    setState(() {
      _currentIndex = target;
      _controller = null;
      _playerError = null;
      _playerLoading = true;
      _drawerVisible = false;
      _numberBuffer = '';
    });
    _syncScreenAwake(); // Keep TV on while the stream loads, even before video frames arrive.
    final identity = stableChannelKey(_channels, target);
    _preferredId = identity;
    _preferredUrl = item.url;
    _streamKey = identity;
    _streamUri = null;
    if (!reconnect) {
      unawaited(_saveLastChannel(item.url, identity));
      _showInfo();
    }
    // Custom schemes need token/page resolution before any HTTP check.
    if (IptvIdn.isChannelPage(item.url)) {
      unawaited(_resolveIptvIdnAndPlay(item.url, generation));
      return;
    }
    if (NaturalBd.isChannelPage(item.url)) {
      unawaited(_resolveNaturalBdAndPlay(item.url, generation));
      return;
    }
    if (Rangdhonu.isChannelUrl(item.url)) {
      unawaited(_resolveRangdhonuAndPlay(item.url, generation));
      return;
    }
    if (uri == null || !uri.hasScheme ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      setState(() {
        _playerLoading = false;
        _playerError = 'Invalid HTTP(S) channel URL';
      });
      _syncScreenAwake();
      _queuePlayerCleanup();
      return;
    }
    // Prefer channel-specific headers (Toffee / PB TV). Fall back to a
    // generic browser UA so CDNs that reject empty clients still respond.
    final headers = <String, String>{
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 11; Android TV) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      ...item.headers,
    };

    // ClearKey DASH cannot go through video_player — native ExoPlayer path.
    if (item.hasClearKey) {
      unawaited(_playClearKey(uri, generation, headers: headers, license: item.drmLicense));
      return;
    }

    // All native player operations happen in the same queue. A rapid channel
    // change invalidates old requests without overlapping MediaCodec instances.
    unawaited(_playStream(uri, generation, headers: headers));
  }

  /// Plays a ClearKey-protected DASH stream via the Android ExoPlayer bridge.
  Future<void> _playClearKey(
    Uri uri,
    int generation, {
    required Map<String, String> headers,
    required String license,
  }) async {
    _streamUri = uri;
    _streamHeaders = headers;
    _queuePlayerCleanup();
    try {
      const channel = MethodChannel('livetv_remote/clearkey');
      final ok = await channel.invokeMethod<bool>('play', <String, dynamic>{
        'url': uri.toString(),
        'headers': headers,
        'license': license,
      });
      if (!mounted || generation != _playbackGeneration) return;
      if (ok == true) {
        setState(() {
          _playerLoading = false;
          _playerError = null;
        });
        _syncScreenAwake();
      } else {
        setState(() {
          _playerLoading = false;
          _playerError = 'ClearKey stream failed to start';
        });
        _syncScreenAwake();
      }
    } catch (error, stack) {
      CrashReporter.error('ClearKey playback', error, stack);
      if (!mounted || generation != _playbackGeneration) return;
      setState(() {
        _playerLoading = false;
        _playerError = 'ClearKey not available: $error';
      });
      _syncScreenAwake();
    }
  }

  /// Remembers the channel's stream, applies the chosen quality, then queues
  /// playback. All native player work stays in one serial queue.
  Future<void> _playStream(Uri uri, int generation,
      {Map<String, String> headers = const <String, String>{},
      String? iptvPage}) async {
    _streamUri = uri;
    _streamHeaders = headers;
    _streamIptvPage = iptvPage;
    var target = uri;
    var forceHls = false;
    final wanted = _streamKey == null ? null : _qualityByChannel[_streamKey];
    if (wanted != null && wanted > 0) {
      try {
        final variant = HlsVariants.pick(
            await HlsVariants.fetch(uri, headers: headers), wanted);
        if (variant != null) {
          target = variant.uri;
          forceHls = true;
        }
      } catch (error) {
        debugPrint('Quality selection skipped: $error');
      }
    }
    if (!mounted || generation != _playbackGeneration) return;
    _playbackTask = _playbackTask
        .catchError((Object error, StackTrace trace) {
          debugPrint('Player queue recovered: $error');
        })
        .then((_) => _startPlaybackSerial(target, generation,
            headers: headers, iptvPage: iptvPage, forceHls: forceHls,
            variantTried: forceHls));
  }

  /// A stream error or stall: reconnect automatically (up to 5 times, with
  /// growing pauses) before showing the error screen.
  void _handlePlaybackFailure(int generation, String message,
      {int maxAttempts = _maxReconnects}) {
    if (!mounted || generation != _playbackGeneration) return;
    if (_failureHandledGeneration == generation) return;
    _failureHandledGeneration = generation;
    _watchdog?.cancel();
    final page = _streamIptvPage;
    if (page != null) {
      if (IptvIdn.isChannelPage(page)) IptvIdn.forget(page);
      if (NaturalBd.isChannelPage(page)) NaturalBd.forget(page);
      if (Rangdhonu.isChannelUrl(page)) Rangdhonu.forget(page);
    }
    if (_currentIndex >= 0 && _reconnectAttempts < maxAttempts) {
      _reconnectAttempts++;
      final attempt = _reconnectAttempts;
      CrashReporter.stage('Reconnect $attempt/$maxAttempts: $message');
      setState(() {
        _reconnectNote = 'Reconnecting… ($attempt/$maxAttempts)';
        _playerLoading = true;
        _playerError = null;
      });
      _syncScreenAwake();
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(Duration(seconds: (attempt * 2).clamp(1, 8)), () {
        if (mounted && generation == _playbackGeneration) {
          _tune(_currentIndex, reconnect: true);
        }
      });
      return;
    }
    setState(() {
      _reconnectNote = null;
      _playerError = message;
      _playerLoading = false;
      _controller = null;
    });
    _syncScreenAwake();
  }

  /// Live video that stops moving for ~15 s counts as a failure.
  void _startWatchdog(VideoPlayerController player, int generation) {
    _watchdog?.cancel();
    var last = player.value.position;
    var still = 0;
    var healthy = 0;
    _watchdog = Timer.periodic(const Duration(seconds: 3), (timer) {
      if (!mounted || generation != _playbackGeneration ||
          !identical(_activePlayer, player)) {
        timer.cancel();
        return;
      }
      if (!_foreground) return;
      final now = player.value.position;
      if (now != last) {
        last = now;
        still = 0;
        // Ten healthy checks (30 s): forget earlier reconnect attempts.
        if (++healthy >= 10 && _reconnectAttempts > 0) _reconnectAttempts = 0;
        return;
      }
      healthy = 0;
      if (++still >= 5) {
        timer.cancel();
        _handlePlaybackFailure(generation, 'The stream stopped. Please try again.');
      }
    });
  }

  /// Guide toolbar / → twice: choose the video quality of the current channel.
  Future<void> _openQualityPicker() async {
    final uri = _streamUri;
    final key = _streamKey;
    if (_dialogOpen || uri == null || key == null || _currentIndex < 0) {
      if (uri == null) {
        await _showMessage('Video quality', 'Start a channel first.');
      }
      return;
    }
    List<HlsVariant> variants;
    try {
      variants = await HlsVariants.fetch(uri, headers: _streamHeaders);
    } catch (error) {
      await _showMessage('Video quality', "Couldn't read this channel's qualities.\n$error");
      return;
    }
    if (!mounted) return;
    if (variants.where((v) => v.height > 0).length < 2) {
      await _showMessage('Video quality', 'This channel has only one quality.');
      return;
    }
    setState(() => _dialogOpen = true);
    final chosen = await showDialog<int>(
      context: context,
      barrierDismissible: true,
      builder: (context) => QualityDialog(
        variants: variants,
        selectedHeight: _qualityByChannel[key] ?? 0,
      ),
    );
    if (!mounted) return;
    setState(() => _dialogOpen = false);
    _focus.requestFocus();
    if (chosen == null || chosen == (_qualityByChannel[key] ?? 0)) return;
    if (chosen <= 0) {
      _qualityByChannel.remove(key);
    } else {
      _qualityByChannel[key] = chosen;
    }
    _tune(_currentIndex, reconnect: true);
  }

  /// IPTVIDN: find the channel's real .m3u8 first, then play with Referer.
  Future<void> _resolveIptvIdnAndPlay(String pageUrl, int generation) async {
    _queuePlayerCleanup(); // stop the previous channel while resolving
    String? stream;
    try {
      stream = await IptvIdn.resolve(pageUrl);
    } catch (error, stack) {
      CrashReporter.error('IPTVIDN stream lookup', error, stack);
    }
    if (!mounted || generation != _playbackGeneration) return;
    final uri = stream == null ? null : Uri.tryParse(stream);
    if (uri == null) {
      _handlePlaybackFailure(generation,
          "Couldn't find this IPTVIDN channel's stream. It may be "
          'off-air, or this network is not connected to BDIX/ISP.');
      return;
    }
    await _playStream(uri, generation,
        headers: IptvIdn.playHeaders, iptvPage: pageUrl);
  }

  /// NaturalBD: find the channel page's .m3u8, then play with Referer.
  Future<void> _resolveNaturalBdAndPlay(String pageUrl, int generation) async {
    _queuePlayerCleanup(); // stop the previous channel while resolving
    String? stream;
    try {
      stream = await NaturalBd.resolve(pageUrl);
    } catch (error, stack) {
      CrashReporter.error('NaturalBD stream lookup', error, stack);
    }
    if (!mounted || generation != _playbackGeneration) return;
    final uri = stream == null ? null : Uri.tryParse(stream);
    if (uri == null) {
      CrashReporter.stage('NaturalBD no stream: $pageUrl ${NaturalBd.lastDiagnosis}');
      // A page without a stream will not fix itself: retry once, not 5x.
      _handlePlaybackFailure(generation,
          "Couldn't find this NaturalBD channel's stream. It may be "
          'off-air, or this network is not connected to BDIX/ISP.',
          maxAttempts: 1);
      return;
    }
    CrashReporter.stage('NaturalBD stream ${uri.host}:${uri.port}${uri.path} '
        'token=${uri.queryParameters.containsKey('token')} '
        'cookie=${NaturalBd.playHeaders.containsKey('Cookie')}');
    // Ask the CDN which browser-like headers it accepts before handing the
    // stream to the player (a refused request otherwise looks like a hang).
    final picked = await NaturalBd.pickStream(uri, pageUrl);
    CrashReporter.stage('NaturalBD probe: ${NaturalBd.lastProbe}');
    if (!mounted || generation != _playbackGeneration) return;
    await _playStream(picked.uri, generation,
        headers: picked.headers, iptvPage: pageUrl);
  }

  /// Rangdhonu: resolve worker token to a real .m3u8 / .mpd, then play.
  Future<void> _resolveRangdhonuAndPlay(String channelUrl, int generation) async {
    _queuePlayerCleanup(); // stop the previous channel while resolving
    String? stream;
    try {
      // Always refresh: short-lived proxy tokens + Cloudflare 403 on reuse.
      stream = await Rangdhonu.resolve(channelUrl, forceRefresh: true);
    } catch (error, stack) {
      CrashReporter.error('Rangdhonu stream lookup', error, stack);
    }
    if (!mounted || generation != _playbackGeneration) return;
    final uri = stream == null ? null : Uri.tryParse(stream);
    if (uri == null) {
      _handlePlaybackFailure(generation,
          "Couldn't get this Rangdhonu channel's stream. "
          'The channel may be offline or the Worker is unreachable.');
      return;
    }
    await _playStream(uri, generation,
        headers: Rangdhonu.playHeaders, iptvPage: channelUrl);
  }

  void _queuePlayerCleanup() {
    _playbackTask = _playbackTask
        .catchError((Object error, StackTrace trace) {
          debugPrint('Player cleanup queue recovered: $error');
        })
        .then((_) => _releaseActivePlayer());
  }

  Future<void> _releaseActivePlayer() async {
    try {
      await const MethodChannel('livetv_remote/clearkey').invokeMethod<void>('stop');
    } catch (_) {}
    final old = _activePlayer;
    _activePlayer = null;
    if (old == null) return;
    try {
      await old.dispose();
    } catch (error) {
      debugPrint('Video player dispose error: $error');
    }
  }

  Future<void> _startPlaybackSerial(Uri uri, int generation,
      {Map<String, String> headers = const <String, String>{},
      String? iptvPage,
      bool forceHls = false,
      bool variantTried = false}) async {
    CrashReporter.stage('Native video player initialization begin');
    // Dispose a previous player BEFORE allocating a new hardware decoder.
    await _releaseActivePlayer();
    if (!mounted || generation != _playbackGeneration) return;
    VideoPlayerController? next;
    var ready = false;
    Uri? variantRetry;
    try {
      final isHls = forceHls || uri.path.toLowerCase().endsWith('.m3u8');
      final player = VideoPlayerController.networkUrl(
        uri,
        formatHint: isHls ? VideoFormat.hls : null,
        httpHeaders: headers,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
      );
      next = player;
      _activePlayer = player;
      player.addListener(() {
        if (!mounted || generation != _playbackGeneration) return;
        if (player.value.hasError && _playerError == null) {
          _handlePlaybackFailure(generation,
              player.value.errorDescription ?? 'Stream playback error.');
        }
      });
      await player.initialize().timeout(const Duration(seconds: 20));
      if (!mounted || generation != _playbackGeneration) return;
      // Sound but no picture: the master playlist often hides the video in
      // a variant, or uses HEVC. Retry once with a TV-friendly variant.
      if (isHls && !variantTried && player.value.size.width <= 0) {
        HlsVariant? variant;
        try {
          variant = HlsVariants.playableFallback(
              await HlsVariants.fetch(uri, headers: headers));
        } catch (_) {}
        if (!mounted || generation != _playbackGeneration) return;
        if (variant != null && variant.uri != uri) {
          variantRetry = variant.uri;
          CrashReporter.stage('Audio-only stream, retrying a variant');
          return; // `finally` releases this player before the retry
        }
      }
      setState(() {
        _controller = next;
        _playerLoading = false;
        _reconnectNote = null;
        _audioOnly = player.value.size.width <= 0;
      });
      _syncScreenAwake();
      await player.play();
      ready = true;
      _startWatchdog(player, generation);
      CrashReporter.stage('Native video player playback started');
      if (_resumeGuardSet) {
        _resumeGuardSet = false;
        unawaited(_repository.storeResumeGuard(false));
      }
    } catch (error, trace) {
      CrashReporter.error('Video player failure', error, trace);
      // An expired IPTVIDN token: look the stream up again next time.
      if (iptvPage != null) {
        if (IptvIdn.isChannelPage(iptvPage)) IptvIdn.forget(iptvPage);
        if (NaturalBd.isChannelPage(iptvPage)) NaturalBd.forget(iptvPage);
        if (Rangdhonu.isChannelUrl(iptvPage)) Rangdhonu.forget(iptvPage);
      }
      debugPrint('TV playback error: $error\n$trace');
      if (mounted && generation == _playbackGeneration) {
        _handlePlaybackFailure(generation,
            'Playback failed. Check the stream URL/TV codec.\n$error');
      }
    } finally {
      if (!ready && next != null) {
        if (identical(_activePlayer, next)) _activePlayer = null;
        try {
          await next.dispose();
        } catch (error) {
          debugPrint('Failed to release unusable TV player: $error');
        }
      }
    }
    final retry = variantRetry;
    if (retry != null && mounted && generation == _playbackGeneration) {
      await _startPlaybackSerial(retry, generation,
          headers: headers, iptvPage: iptvPage, forceHls: true, variantTried: true);
    }
  }

  void _changeChannel(int offset) {
    if (_channels.isEmpty) return;
    final next = wrapChannelIndex(_currentIndex == -1 ? 0 : _currentIndex,
        offset, _channels.length);
    _tune(next);
  }

  void _showInfo() {
    _infoTimer?.cancel();
    if (mounted) setState(() => _infoVisible = true);
    _infoTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _infoVisible = false);
    });
  }

  void _openDrawer() {
    if (_channels.isEmpty) {
      unawaited(_openSettings());
      return;
    }
    final visible = _visibleIndices;
    setState(() {
      _drawerVisible = true;
      _guideSection = visible.isEmpty ? GuideSection.search : GuideSection.channels;
      _toolbarIndex = 0;
      _highlightIndex = visible.indexOf(_currentIndex);
      if (_highlightIndex < 0) _highlightIndex = 0;
      _infoVisible = false;
    });
    _ensureHighlightedVisible();
    _focus.requestFocus();
  }

  void _ensureHighlightedVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listScroll.hasClients) return;
      final desired = (_highlightIndex * 63.0)
          .clamp(0.0, _listScroll.position.maxScrollExtent).toDouble();
      unawaited(_listScroll.animateTo(desired,
          duration: const Duration(milliseconds: 140), curve: Curves.easeOut));
    });
  }

  void _toggleFavorites() {
    final current = _currentChannel;
    if (current == null) return;
    final next = Set<String>.from(_favorites);
    final key = stableChannelKey(_channels, _currentIndex);
    if (!next.add(key)) next.remove(key);
    setState(() => _favorites = next);
    unawaited(_repository.storeFavoriteIds(next));
    _showInfo();
  }

  void _toggleFilter() {
    setState(() {
      _favoritesOnly = !_favoritesOnly;
      _highlightIndex = 0;
    });
    if (_visibleIndices.isEmpty) {
      setState(() => _guideSection = GuideSection.search);
    }
    _ensureHighlightedVisible();
  }

  void _updateSearch(String query) {
    setState(() {
      _searchQuery = query;
      _highlightIndex = 0;
    });
    _ensureHighlightedVisible();
  }

  void _clearSearch() {
    _searchController.clear();
    _updateSearch('');
  }

  void _startSearchEditing() {
    setState(() => _guideSection = GuideSection.search);
    _searchFocus.requestFocus();
  }

  void _finishSearchEditing() {
    _searchFocus.unfocus();
    if (!mounted) return;
    setState(() => _guideSection = GuideSection.search);
    _focus.requestFocus();
  }

  void _onBack() {
    if (_searchFocus.hasFocus) {
      _finishSearchEditing();
      return;
    }
    if (_drawerVisible) {
      setState(() => _drawerVisible = false);
    } else if (_infoVisible) {
      setState(() => _infoVisible = false);
    } else {
      _handleRootBack();
      return;
    }
    _focus.requestFocus();
  }

  /// Back on the main screen: first press shows a hint, a second press
  /// within 2 s opens the exit confirmation.
  void _handleRootBack() {
    final now = DateTime.now();
    final last = _lastBackAt;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      _lastBackAt = null;
      unawaited(_confirmExit());
      return;
    }
    _lastBackAt = now;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('Press back again to exit'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _confirmExit() async {
    if (_dialogOpen) return;
    setState(() => _dialogOpen = true);
    final exit = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: const Text('Exit app?'),
        content: const Text('Do you want to close Live TV Remote?'),
        actions: <Widget>[
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Exit'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _dialogOpen = false);
    if (exit == true) {
      await SystemNavigator.pop();
    } else {
      _focus.requestFocus();
    }
  }

  void _moveGuideFocus(GuideDirection direction) {
    final selection = moveGuideSelection(
      selection: GuideSelection(
        section: _guideSection,
        actionIndex: _toolbarIndex,
        channelIndex: _highlightIndex,
      ),
      direction: direction,
      actionCount: _guideActionCount,
      channelCount: _visibleIndices.length,
    );
    if (selection.closeGuide) {
      setState(() => _drawerVisible = false);
      return;
    }
    setState(() {
      _guideSection = selection.section;
      _toolbarIndex = selection.actionIndex;
      _highlightIndex = selection.channelIndex;
    });
    if (_guideSection == GuideSection.channels) _ensureHighlightedVisible();
  }

  void _onDirectional(int delta) {
    if (_drawerVisible) {
      _moveGuideFocus(delta < 0 ? GuideDirection.up : GuideDirection.down);
    } else {
      _changeChannel(delta);
    }
  }

  void _activateToolbarAction(int index) {
    switch (index) {
      case 0:
        _toggleFilter();
        break;
      case 1:
        if (_playlistUrl.isNotEmpty && !_refreshing) {
          unawaited(_refreshChannels(_playlistUrl));
        }
        break;
      case 2:
        unawaited(_openServerPicker());
        break;
      case 3:
        unawaited(_openQualityPicker());
        break;
      case 4:
        unawaited(_openSettings());
        break;
      case 5:
        setState(() => _drawerVisible = false);
        break;
    }
    if (mounted && !_dialogOpen) _focus.requestFocus();
  }

  void _onSelect() {
    if (!_drawerVisible) {
      _openDrawer();
      return;
    }
    if (_guideSection == GuideSection.toolbar) {
      _activateToolbarAction(_toolbarIndex);
      return;
    }
    if (_guideSection == GuideSection.search) {
      _startSearchEditing();
      return;
    }
    final visible = _visibleIndices;
    if (visible.isEmpty) {
      setState(() => _guideSection = GuideSection.search);
      return;
    }
    _tune(visible[_highlightIndex.clamp(0, visible.length - 1).toInt()]);
    _focus.requestFocus();
  }

  void _onDigit(String digit) {
    if (_channels.isEmpty) return;
    _numberTimer?.cancel();
    final next = '$_numberBuffer$digit';
    setState(() {
      _numberBuffer = next.length > 4 ? digit : next;
      _infoVisible = true;
    });
    _numberTimer = Timer(const Duration(milliseconds: 1050), () {
      final number = int.tryParse(_numberBuffer);
      if (number != null && number > 0 && number <= _channels.length) {
        _tune(number - 1);
      } else {
        if (mounted) setState(() => _numberBuffer = '');
        _showInfo();
      }
    });
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (_dialogOpen || event is! KeyDownEvent) return KeyEventResult.ignored;
    // Any remote key at startup means the viewer is choosing: no auto-resume.
    if (!_userActedAtStartup) {
      _userActedAtStartup = true;
      _autoResumeTimer?.cancel();
    }
    final key = event.logicalKey;
    // While the TV IME is active the TextField must receive typing, arrows,
    // deletion and OK. Otherwise the global remote handler would switch TV
    // channels or interpret search digits as channel-number shortcuts.
    if (_searchFocus.hasFocus) {
      if (key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack) {
        _finishSearchEditing();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_drawerVisible && _guideSection == GuideSection.search &&
        (key == LogicalKeyboardKey.delete ||
         key == LogicalKeyboardKey.backspace)) {
      _clearSearch();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _onDirectional(-1);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _onDirectional(1);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (_drawerVisible) {
        _moveGuideFocus(GuideDirection.left);
      } else {
        _openDrawer();
      }
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (_drawerVisible) {
        _moveGuideFocus(GuideDirection.right);
      } else if (_infoVisible && _currentIndex >= 0) {
        unawaited(_openQualityPicker()); // → twice
      } else {
        _showInfo();
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      _onSelect();
    } else if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.backspace) {
      _onBack();
    } else if (key == LogicalKeyboardKey.keyF) {
      _toggleFavorites();
    } else if (key == LogicalKeyboardKey.keyM) {
      unawaited(_openSettings());
    } else if (RegExp(r'^\d$').hasMatch(event.character ?? key.keyLabel)) {
      _onDigit(event.character ?? key.keyLabel);
    } else {
      return KeyEventResult.ignored; // especially volume is handled by Android
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    _autoResumeTimer?.cancel();
    _updateTimer?.cancel();
    _reconnectTimer?.cancel();
    _watchdog?.cancel();
    _infoTimer?.cancel();
    _numberTimer?.cancel();
    _playbackGeneration++;
    unawaited(_requestScreenAwake(false));
    _remote.setMethodCallHandler(null);
    _queuePlayerCleanup();
    _focus.dispose();
    _listScroll.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_dialogOpen) _onBack();
      },
      child: Scaffold(
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _handleKey,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              ExcludeFocus(excluding: _drawerVisible, child: _buildPlayer()),
              if (_infoVisible && _currentChannel != null && !_drawerVisible)
                _buildInfoOverlay(),
              if (_drawerVisible) _buildChannelDrawer(),
              if (_numberBuffer.isNotEmpty)
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xE8202540),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                        child: Text('Channel $_numberBuffer',
                            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlayer() {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            CircularProgressIndicator(),
            SizedBox(height: 18),
            Text('Loading channels…'),
          ],
        ),
      );
    }
    if (_channels.isEmpty) {
      return DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: <Color>[Color(0xFF1B1547), Color(0xFF070C17)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 750),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(Icons.live_tv_rounded, size: 86, color: Color(0xFFAA9BFF)),
                const SizedBox(height: 18),
                const Text('LIVE TV REMOTE',
                    style: TextStyle(fontSize: 43, fontWeight: FontWeight.w800,
                        letterSpacing: 2.5)),
                const SizedBox(height: 12),
                const Text('TV-style channel surfing with your remote',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 20, color: Color(0xFFB8C3D9))),
                const SizedBox(height: 32),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 14,
                  runSpacing: 12,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: () => unawaited(_openServerPicker()),
                      icon: const Icon(Icons.dns_rounded),
                      label: const Text('Switch server'),
                    ),
                    if (_playlistUrl.isNotEmpty)
                      OutlinedButton.icon(
                        onPressed: _refreshing
                            ? null
                            : () => unawaited(_refreshChannels(_playlistUrl)),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                const Text('Channels load online. A saved copy is used only if the connection fails.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF93A0B8))),
                if (_sourceError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_sourceError!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFFFF9999))),
                  ),
                if (_playerError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_playerError!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFFFF9999))),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    final video = _controller;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        const ColoredBox(color: Colors.black),
        if (_currentIndex < 0 && !_playerLoading && !_resumePending)
          const Center(
            child: Padding(
              padding: EdgeInsets.only(left: 410),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.live_tv_rounded, size: 66, color: Color(0xFFAFA0FF)),
                  SizedBox(height: 16),
                  Text('LIVE TV REMOTE',
                      style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold)),
                  SizedBox(height: 10),
                  Text('Select a channel with ↑ ↓ and press OK to watch',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 19, color: Color(0xFFB8C3D9))),
                ],
              ),
            ),
          ),
        if (video != null && video.value.isInitialized)
          Center(
            child: AspectRatio(
              aspectRatio: video.value.aspectRatio > 0
                  ? video.value.aspectRatio
                  : 16 / 9,
              child: VideoPlayer(video),
            ),
          ),
        if (_playerLoading)
          Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
              const CircularProgressIndicator(strokeWidth: 4),
              if (_reconnectNote != null) ...<Widget>[
                const SizedBox(height: 16),
                Text(_reconnectNote!,
                    style: const TextStyle(fontSize: 18, color: Color(0xFFE6E9F2))),
              ],
            ]),
          ),
        if (_audioOnly && video != null && !_playerLoading && _playerError == null)
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.only(bottom: 40),
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              constraints: const BoxConstraints(maxWidth: 720),
              decoration: BoxDecoration(
                color: const Color(0xEE2A2110),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE0A43A)),
              ),
              child: const Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
                Icon(Icons.volume_up_rounded, color: Color(0xFFE0A43A)),
                SizedBox(width: 12),
                Flexible(
                  child: Text(
                    "Audio only: this TV can't show this channel's video "
                    '(often HEVC/H.265). Press → twice to try another quality.',
                    style: TextStyle(fontSize: 15.5),
                  ),
                ),
              ]),
            ),
          ),
        if (_playerError != null)
          Center(
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.all(22),
              constraints: const BoxConstraints(maxWidth: 630),
              decoration: BoxDecoration(
                color: const Color(0xF01A2030),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                const Icon(Icons.signal_wifi_statusbar_connected_no_internet_4,
                    size: 52, color: Color(0xFFFF9999)),
                const SizedBox(height: 14),
                Text(_playerError!, textAlign: TextAlign.center),
                const SizedBox(height: 15),
                FilledButton.icon(
                  onPressed: () => _tune(_currentIndex),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry stream'),
                ),
              ]),
            ),
          ),
        Positioned(
          right: 26,
          top: 22,
          child: Opacity(
            opacity: _infoVisible ? 1 : 0.55,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.circle, color: Color(0xFFFF555E), size: 10),
                SizedBox(width: 7),
                Text('TV', style: TextStyle(fontWeight: FontWeight.bold,
                    letterSpacing: 2)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInfoOverlay() {
    final channel = _currentChannel!;
    return IgnorePointer(
      ignoring: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(28, 28, 28, 23),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[Color(0x00131A30), Color(0xF5080C18)],
            ),
          ),
          child: Row(children: <Widget>[
            Container(
              width: 72, height: 65,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFF6D53DC),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('${_currentIndex + 1}',
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3),
                  Text('${channel.group}  •  ${_channels.length} channels',
                      style: const TextStyle(fontSize: 15, color: Color(0xFFC1CEE3))),
                  const SizedBox(height: 6),
                  const Text('CH +/− change  •  OK guide  •  → quality  •  0-9 channel number',
                      style: TextStyle(color: Color(0xFF91A2C4), fontSize: 13)),
                ],
              ),
            ),
            IconButton.filledTonal(
              tooltip: 'Favorite (F)',
              onPressed: _toggleFavorites,
              icon: Icon(_favorites.contains(stableChannelKey(_channels, _currentIndex))
                  ? Icons.star : Icons.star_border),
            ),
            const SizedBox(width: 10),
            IconButton.filledTonal(
              tooltip: 'Channel guide',
              onPressed: _openDrawer,
              icon: const Icon(Icons.list),
            ),
          ]),
        ),
      ),
    );
  }

  // Keys are handled by the parent Focus widget. These buttons intentionally
  // exclude Flutter's automatic focus traversal so inexpensive TV remotes work
  // predictably even if a player surface would otherwise steal focus.
  Widget _guideAction({
    required int index,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    final selected = _guideSection == GuideSection.toolbar &&
        _toolbarIndex == index;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Semantics(
          label: label,
          button: true,
          selected: selected,
          enabled: onPressed != null,
          child: ExcludeFocus(
            child: Tooltip(
              message: label,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: Key('guide_action_$index'),
                  onTap: onPressed,
                  borderRadius: BorderRadius.circular(12),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 115),
                    height: 54,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: selected
                          ? const Color(0xFF3659C8)
                          : const Color(0xFF222B45),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFFF7FAFF)
                            : const Color(0xFF46526B),
                        width: selected ? 2.5 : 1,
                      ),
                      boxShadow: selected
                          ? const [BoxShadow(color: Color(0x885E90FF), blurRadius: 14)]
                          : null,
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, color: onPressed == null
                        ? const Color(0xFF79859C)
                        : Colors.white, size: 28),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChannelDrawer() {
    final indices = _visibleIndices;
    final listFocused = _guideSection == GuideSection.channels;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        width: 440,
        margin: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xF50F1525),
          border: Border.all(color: const Color(0xFF343C59)),
          borderRadius: BorderRadius.circular(19),
          boxShadow: const <BoxShadow>[
            BoxShadow(color: Color(0x99000000), blurRadius: 32),
          ],
        ),
        child: Column(children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 14, 15, 8),
            child: Row(children: <Widget>[
              const Icon(Icons.live_tv, color: Color(0xFFAFA0FF)),
              const SizedBox(width: 9),
              const Text('CHANNEL GUIDE',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
              const Spacer(),
              if (_guideSection == GuideSection.toolbar)
                const Text('← →  OK',
                    style: TextStyle(color: Color(0xFFBCD2FF), fontSize: 14)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
            child: Row(children: <Widget>[
              _guideAction(
                index: 0,
                icon: _favoritesOnly ? Icons.star : Icons.star_border,
                label: _favoritesOnly ? 'Show all channels' : 'Favorites only',
                onPressed: _toggleFilter,
              ),
              _guideAction(
                index: 1,
                icon: Icons.refresh,
                label: 'Refresh channels',
                onPressed: _playlistUrl.isEmpty || _refreshing
                    ? null : () => unawaited(_refreshChannels(_playlistUrl)),
              ),
              _guideAction(
                index: 2,
                icon: Icons.dns_rounded,
                label: 'Switch server ($_serverName)',
                onPressed: () => unawaited(_openServerPicker()),
              ),
              _guideAction(
                index: 3,
                icon: Icons.high_quality_rounded,
                label: 'Video quality',
                onPressed: () => unawaited(_openQualityPicker()),
              ),
              _guideAction(
                index: 4,
                icon: Icons.settings,
                label: 'Settings',
                onPressed: _openSettings,
              ),
              _guideAction(
                index: 5,
                icon: Icons.close,
                label: 'Close channel guide',
                onPressed: () => setState(() => _drawerVisible = false),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 2, 15, 10),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: _guideSection == GuideSection.search
                    ? const Color(0xFF263A6B) : const Color(0xFF1C263B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _guideSection == GuideSection.search
                      ? const Color(0xFFFFFFFF) : const Color(0xFF46526B),
                  width: _guideSection == GuideSection.search ? 2 : 1,
                ),
              ),
              child: Row(children: <Widget>[
                const Icon(Icons.search, color: Color(0xFFC9D8FA)),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    key: const Key('guide_search_field'),
                    controller: _searchController,
                    focusNode: _searchFocus,
                    onTap: () => setState(() => _guideSection = GuideSection.search),
                    onChanged: _updateSearch,
                    onSubmitted: (_) => _finishSearchEditing(),
                    textInputAction: TextInputAction.search,
                    textCapitalization: TextCapitalization.none,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                    decoration: const InputDecoration(
                      hintText: 'Search channels or categories (OK)',
                      hintStyle: TextStyle(color: Color(0xFFA8B9D7), fontSize: 14),
                      border: InputBorder.none,
                      isDense: true,
                    ),
                  ),
                ),
                if (_searchQuery.isNotEmpty)
                  ExcludeFocus(
                    child: IconButton(
                      key: const Key('guide_clear_search'),
                      tooltip: 'Clear search',
                      onPressed: _clearSearch,
                      icon: const Icon(Icons.close, size: 20),
                    ),
                  ),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _sourceError != null ? '$_serverName unavailable • saved list shown'
                  : _refreshing ? 'Checking $_serverName for channel updates…'
                  : _searchQuery.trim().isNotEmpty
                    ? '${indices.length} results for “${_searchQuery.trim()}”'
                  : _favoritesOnly ? '${indices.length} favorites'
                  : _playlistUrl == PlaylistRepository.defaultChannelsUrl
                    ? '${indices.length} channels • $_serverName • ${_onlineConfirmed ? 'synced' : 'saved copy • syncing'} • auto-refresh 2 min'
                    : '${indices.length} channels • $_serverName',
                style: const TextStyle(color: Color(0xFF9DAEC9)),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: indices.isEmpty
                ? Center(child: Padding(
                    padding: const EdgeInsets.all(15),
                    child: Text(
                      _searchQuery.trim().isNotEmpty
                          ? 'No channels match your search. Select Search and clear the text.'
                          : 'No favorites yet. Use the star icon at the top to show all.',
                      textAlign: TextAlign.center),
                  ))
                : ListView.builder(
                    controller: _listScroll,
                    itemCount: indices.length,
                    itemExtent: 63,
                    itemBuilder: (context, listIndex) {
                      final channelIndex = indices[listIndex];
                      final channel = _channels[channelIndex];
                      final highlighted = listIndex == _highlightIndex;
                      final playing = channelIndex == _currentIndex;
                      return ExcludeFocus(
                        child: InkWell(
                          onTap: () => _tune(channelIndex),
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                            padding: const EdgeInsets.symmetric(horizontal: 13),
                            decoration: BoxDecoration(
                              color: highlighted
                                  ? (listFocused ? const Color(0xFF5946A8)
                                      : const Color(0xFF303A5D))
                                  : playing ? const Color(0xFF242D48) : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                              border: highlighted && listFocused
                                  ? Border.all(color: const Color(0xFFDDD2FF), width: 2)
                                  : null,
                            ),
                            child: Row(children: <Widget>[
                              SizedBox(
                                width: 40,
                                child: Text('${channelIndex + 1}',
                                    style: const TextStyle(fontSize: 16,
                                        fontWeight: FontWeight.bold)),
                              ),
                              if (channel.logo.isNotEmpty) ...<Widget>[
                                Image.network(
                                  channel.logo,
                                  width: 34,
                                  height: 34,
                                  fit: BoxFit.contain,
                                  errorBuilder: (context, error, stackTrace) =>
                                      const Icon(Icons.tv, size: 27),
                                ),
                                const SizedBox(width: 9),
                              ],
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(channel.name, maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontWeight: FontWeight.w600)),
                                    Text(channel.group,
                                        maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11,
                                            color: Color(0xFFADB9D2))),
                                  ],
                                ),
                              ),
                              if (_favorites.contains(stableChannelKey(_channels, channelIndex)))
                                const Icon(Icons.star, color: Color(0xFFFFCC63), size: 19),
                              if (playing) ...<Widget>[
                                const SizedBox(width: 5),
                                const Icon(Icons.graphic_eq, size: 20,
                                    color: Color(0xFFBEADFF)),
                              ],
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('↑ channels → Search → toolbar • OK search/choose • ← → icons • BACK close',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: Color(0xFF97A9C8))),
          ),
        ]),
      ),
    );
  }

}
