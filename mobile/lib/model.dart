// One paired computer's live state: the connection, its windows and workspace tree, refreshed from the app's events.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'assistant/assistant_model.dart';
import 'chat/attachments.dart';
import 'ble_transport.dart';
import 'client.dart';
import 'link/mux.dart';
import 'watch.dart';

// the computer's home folder: /home/<name> on Linux, /Users/<name> on macOS
final homePrefix = RegExp(r'^/(home|Users)/[^/]+');
String shortHome(String path) => path.replaceFirst(homePrefix, '~');
String expandHome(String path, String home) => path.replaceFirst(RegExp(r'^~(?=/|$)'), home);

// The macOS tree reports no `agent`, only the pane's foreground argv: name the agent the way its
// SessionLauncher.agent(argv:) does, including a script install run as `node /path/claude`.
String agentOf(List<String> argv) {
  const commands = {'claude': 'claude', 'codex': 'codex', 'opencode': 'opencode', 'agy': 'antigravity'};
  String base(String a) => a.split('/').last;
  if (argv.isEmpty) return '';
  if (commands[base(argv.first)] case final a?) return a;
  if (!const {'node', 'bun', 'deno'}.contains(base(argv.first))) return '';
  final script = argv.skip(1).where((a) => !a.startsWith('-')).firstOrNull;
  return script == null ? '' : commands[base(script)] ?? '';
}

class Session {
  Session(Map m, this.workspaceId, this.workspaceName, {this.server = false})
      : id = m['id'] ?? '',
        handle = m['handle'] ?? '',
        name = (m['name'] as String?)?.isNotEmpty == true ? m['name'] : 'New session',
        status = m['status'] ?? 'idle',
        agent = (m['agent'] as String?)?.isNotEmpty == true ? m['agent'] : agentOf((m['foreground'] as List?)?.cast<String>() ?? const []),
        liveAgent = m['agent'] ?? '',
        agentSessionId = m['agentSessionId'] ?? '',
        agentPane = m['agentPane'] ?? 'left',
        remoteHost = m['remoteHost'] ?? '',
        remote = (m['remoteHost'] as String?)?.isNotEmpty == true,
        cwd = m['cwd'] ?? '',
        parent = m['parent'] ?? '',
        context = m['context'] ?? '',
        tint = m['tint'] ?? '',
        unseen = (m['unseen'] as num?)?.toInt() ?? 0,
        flagged = m['flagged'] == true,
        active = m['active'] == true,
        blink = (m['blink'] ?? m['statusBlink']) == true,
        hasSplit = m['hasSplit'] == true,
        pageOpen = (m['htmlOverlays'] as List? ?? const []).any((o) => o is Map && o['pane'] == null),
        livePanes = {
          for (final f in (m['surfaces'] as List? ?? const []))
            // a remote terminal row runs on its origin's zmx, which the Mac's own backedByZmx never reports
            if (f is Map && (f['backedByZmx'] == true || (m['remoteHost'] as String?)?.isNotEmpty == true && m['content'] != 'page'))
              '${f['kind']}',
        },
        split = m['split'] == true,
        collapsed = m['collapsed'] == true,
        progress = ((m['progress'] as Map?)?['fraction'] as num?)?.toDouble().clamp(0.0, 1.0),
        indeterminate = m['progress'] is Map && (m['progress'] as Map)['fraction'] == null;

  final String liveAgent; // the tree's own `agent`; `agent` above also guesses from the foreground
  final String agentSessionId, agentPane, remoteHost;
  final bool remote;
  final bool server; // in an elis-server window, not a row attached from another Mac
  final String handle;
  final String id, name, status, agent, cwd, parent, context, tint, workspaceId, workspaceName;
  final int unseen;
  final bool flagged, active, blink, hasSplit, split, collapsed;
  final bool pageOpen; // the session-wide overlay slot holds a page, not a program
  final Set<String> livePanes; // the panes (`left`, `right`) a zmx daemon backs: the phone can watch them as a terminal
  final double? progress; // the tree's `progress.fraction`; null when none or indeterminate
  final bool indeterminate;

  // as on the desktop: a blocked row shows only its status, and an indeterminate progress runs the wave
  double? get fill => status == 'blocked' ? null : progress;
  bool get waves => status == 'active' || indeterminate && status != 'blocked';

  bool get needsYou => status == 'blocked' || status == 'completed';
  String get shortCwd => shortHome(cwd);
}

class Workspace {
  Workspace(Map m, {bool server = false})
      : id = m['id'] ?? '',
        handle = m['handle'] ?? '',
        name = m['name'] ?? '',
        folder = m['rememberedFolder'] ?? '',
        tint = m['tint'] ?? '',
        active = m['active'] == true,
        sessions = [for (final s in (m['sessions'] as List? ?? const [])) Session(s as Map, m['id'] ?? '', m['name'] ?? '', server: server)];

  final String id, handle, name, folder, tint;
  final bool active;
  final List<Session> sessions;
}

class AgWindow {
  AgWindow(Map m)
      : id = m['id'] ?? '',
        name = m['name'] ?? '',
        open = m['open'] == true,
        active = m['active'] == true;
  final String id, name;
  final bool open, active;
}

/// Fit to phone while a session screen is in front: the grid follows the phone only while someone looks at it there,
/// and goes back to the computer's view when the screen closes or the app leaves the foreground.
class AutoFit {
  bool wanted = true; // off once the phone's button or the computer gives the grid back, so neither side fights the other

  /// The grid change to make now: true to fit, false to give the grid back, null for none.
  bool? next({required bool fitted, required bool visible}) => switch ((wanted && visible, fitted)) {
        (true, false) => true,
        (false, true) => false,
        _ => null,
      };
}

/// Something worth telling the user about: an agent blocked or finished, or a notification it raised.
class Alert {
  Alert(this.sessionId, this.title, this.body, this.status);
  final String sessionId, title, body, status;

  /// The alert an app event raises, if any.
  static Alert? of(Map<String, dynamic> e) {
    final p = (e['payload'] as Map?)?.cast<String, dynamic>() ?? {};
    final sid = e['session'] as String? ?? '';
    return switch (e['kind']) {
      'status' when p['status'] == 'blocked' || p['status'] == 'completed' =>
        Alert(sid, '${p['name'] ?? 'Session'}', p['status'] == 'blocked' ? 'needs your input' : 'finished', p['status']),
      // the session names the alert, as the status alerts do; a terminal title ("Claude Code") is only a fallback body
      'notify' => Alert(sid, '${p['name'] ?? p['title'] ?? 'Notification'}',
          '${(p['body'] as String?)?.isNotEmpty == true ? p['body'] : p['name'] != null && p['title'] != p['name'] ? p['title'] ?? '' : ''}', 'notify'),
      _ => null,
    };
  }
}

/// The pairings live in the platform keystore: each one carries the secret token.
class PairingStore {
  static const _storage = FlutterSecureStorage();
  static const _key = 'pairings';

  static Future<List<Pairing>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return [];
    return decode(raw);
  }

  // pairings were keyed by host:port before Bluetooth; two of them for one certificate keep the first (the newest)
  @visibleForTesting
  static List<Pairing> decode(String raw) {
    final seen = <String>{};
    return [
      for (final j in jsonDecode(raw) as List)
        if (Pairing.fromJson((j as Map).cast<String, dynamic>()) case final p when seen.add(p.key)) p,
    ];
  }

  static Future<void> save(List<Pairing> all) => _storage.write(key: _key, value: jsonEncode([for (final p in all) p.toJson()]));
}

/// "Prefer Bluetooth": try it before TLS.
class BluetoothPref {
  static const _storage = FlutterSecureStorage();
  static const _key = 'preferBluetooth';
  static bool prefer = false;

  static Future<void> load() async => prefer = await _storage.read(key: _key) == 'on';

  static Future<void> set(bool v) async {
    prefer = v;
    await _storage.write(key: _key, value: v ? 'on' : 'off');
  }
}

/// "Show composer": the session screen's text field under the key row.
class ComposerPref {
  static const _storage = FlutterSecureStorage();
  static const _key = 'showComposer';
  static bool shown = false;

  static Future<void> load() async => shown = await _storage.read(key: _key) == 'on';

  static Future<void> set(bool v) async {
    shown = v;
    await _storage.write(key: _key, value: v ? 'on' : 'off');
  }
}

/// What the screen says when no transport connected; [unseen] is how long no Bluetooth scan has matched.
String connectError(Object e, Pairing p, Duration unseen) => switch (e) {
      ElisError() => e.message,
      BleNotFound() when unseen >= const Duration(minutes: 2) =>
        "Can't find ${p.name}: out of range, Bluetooth off, or the pairing was reset.",
      BleNotFound() => 'Looking for ${p.name} over Bluetooth…',
      _ when p.host == null => 'Cannot reach ${p.name} over Bluetooth. Is phone access on?',
      _ => 'Cannot reach ${p.host}:${p.port}. Is `elisctl mobile serve` running?',
    };

enum LinkState { connecting, connected, offline }

Duration _defaultWifiProbeDelay(int attempt, {required bool background}) {
  const steps = [5, 10, 20, 30];
  final seconds = attempt < steps.length ? steps[attempt] : (background ? 60 : 30);
  return Duration(seconds: seconds);
}

Stream<void> _androidNetworkChanges() => const EventChannel('elis/network').receiveBroadcastStream().map<void>((_) {});

class ElisModel extends ChangeNotifier {
  ElisModel(
    this.pairing, {
    @visibleForTesting this.open = Connection.open,
    @visibleForTesting this.openWifi = Connection.openWifi,
    @visibleForTesting this.wifiProbeDelay = _defaultWifiProbeDelay,
    @visibleForTesting this.networkChanges,
  }) {
    _lifecycle = AppLifecycleListener(onResume: resume, onPause: _background);
  }

  final Pairing pairing;
  final Future<Connection> Function(Pairing p, {bool preferBluetooth}) open;
  final Future<Connection> Function(Pairing p) openWifi;
  final Duration Function(int attempt, {required bool background}) wifiProbeDelay;
  final Stream<void>? networkChanges;
  void Function({bool resetBackoff})? _triggerWifiProbe;
  VoidCallback? _syncWifiProbe;
  VoidCallback? _stopWifiProbe;
  late final AppLifecycleListener _lifecycle;
  Connection? _c;
  Mux? mux; // null on a relay before the mux (M4a): screens keep the text view
  bool muxing = false; // the link has a mux that [mux] is not set to yet
  LinkState state = LinkState.connecting;
  String via = ''; // the live transport's badge: 'Wi-Fi' or 'BT'
  @visibleForTesting
  DateTime seen = DateTime.now(); // the last Bluetooth scan match, connect or resume: "Can't find" needs 2 real minutes
  String? error;
  List<AgWindow> windows = [];
  String? windowId; // null = the frontmost window
  List<Workspace> workspaces = [];
  List<String> launcherIds = const ['terminal']; // what the computer's "+" menu offers
  bool loaded = false;
  AssistantState? assistant; // null on a host without the assistant
  List<AssistantEntry> assistantEntries = [];
  bool assistantOpen = false; // set by the sheet: a message that arrives meanwhile is read at once
  final _alerts = StreamController<Alert>.broadcast();
  Stream<Alert> get alerts => _alerts.stream;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _events.stream; // every event read, alerting or not
  bool _running = false, _disposed = false;
  final fitted = <String, (int, int)>{}; // "session/pane" whose grid is set to this phone's → its columns and rows
  bool background = false; // in the background with the connection kept up for alerts: screens stop polling
  int _generation = 0; // bumps on every (re)connect, so a stale loop stops
  String? _run; // the events cursor outlives a reconnect, so what happened while offline still alerts
  String _next = '0';
  Timer? _refreshSoon;

  Iterable<Session> get sessions => workspaces.expand((w) => w.sessions);
  Session? session(String id) => sessions.where((s) => s.id == id).firstOrNull;
  AgWindow? get window => windows.where((w) => w.id == windowId).firstOrNull ?? windows.where((w) => w.active).firstOrNull;

  void start() {
    if (_running) return;
    _running = true;
    _connectLoop();
  }

  void pause() {
    _running = false;
    fitted.clear(); // the computer gives back every grid this phone set when the link closes
    _run = null; // not watching: back in the foreground, only new events matter
    _generation++;
    _stopWifiProbe?.call();
    _c?.close();
    _c = null;
    mux = null;
    muxing = false;
  }

  void resume() {
    if (background) Watch.stop();
    background = false;
    seen = DateTime.now();
    Watch.check();
    start();
    probeWifi(resetBackoff: true);
    unawaited(rereadAssistant()); // the background read nothing for an open sheet; a reconnect re-reads after its refresh
  }

  void probeWifi({bool resetBackoff = false}) => _triggerWifiProbe?.call(resetBackoff: resetBackoff);

  void onPreferBluetoothChanged() {
    _syncWifiProbe?.call();
    if (!BluetoothPref.prefer) _triggerWifiProbe?.call(resetBackoff: true);
  }

  void _background() {
    if (!Watch.on) return pause();
    background = true;
    Watch.start(pairing.name).onError((_, _) => pause()); // not allowed to start from the background here: plain pause
  }

  Future<void> _connectLoop() async {
    var backoff = 1;
    ({Connection connection, Mux? mux})? ready;
    while (_running && !_disposed) {
      final gen = ++_generation;
      final upgraded = ready;
      ready = null;
      if (upgraded == null) _set(LinkState.connecting);
      try {
        final c = upgraded?.connection ?? await open(pairing, preferBluetooth: BluetoothPref.prefer);
        if (gen != _generation) return c.close();
        // first, before any other call: a large answer in flight could push the upgrade answer past its timeout
        final mx = upgraded != null ? upgraded.mux : await Mux.upgrade(c);
        if (gen != _generation) return c.close();
        // rows can be lost (`{"dropped":N}`, `{"gap":true}`), tree rows among them: re-read the tree
        mx?.events.where(rereadsTree).listen((_) {
          scheduleRefresh(Duration.zero);
          unawaited(rereadAssistant());
        });
        _c = c;
        via = c.via;
        error = null;
        backoff = 1;
        seen = DateTime.now();
        muxing = mx != null;
        _set(LinkState.connected);
        await refresh();
        if (gen != _generation) return c.close();
        // only now: a screen that saw the mux earlier would open panes from the tree of the link before
        mux = mx;
        AttachBlocks.tooOld.clear(); // a refusal holds until the phone reconnects
        if (!_disposed) notifyListeners();
        unawaited(rereadAssistant());
        unawaited(_eventLoop(gen));
        ready = await _waitOrUpgrade(c, gen);
      } catch (e) {
        ready?.connection.close();
        ready = null;
        if (e is! BleNotFound) seen = DateTime.now();
        error = connectError(e, pairing, DateTime.now().difference(seen));
        if (e is Revoked) _running = false; // no transport can succeed: wait for a new pairing or a resume
      }
      if (gen != _generation || _disposed) {
        ready?.connection.close();
        return;
      }
      _c?.close(); // a failure after connecting (e.g. in refresh) must not leak the connection
      _c = null;
      mux = null;
      muxing = false;
      fitted.clear();
      if (ready != null) continue;
      _set(LinkState.offline);
      await Future.delayed(Duration(seconds: backoff));
      if (gen != _generation || _disposed) return; // paused and resumed meanwhile: the new loop runs
      backoff = (backoff * 2).clamp(1, 15);
    }
  }

  Future<({Connection connection, Mux? mux})?> _waitOrUpgrade(Connection c, int gen) {
    if (c.via != 'BT' || pairing.host == null) return c.closed.then((_) => null);
    final done = Completer<({Connection connection, Mux? mux})?>();
    Timer? timer;
    StreamSubscription<void>? netSub;
    var attempt = 0;
    var probing = false;
    var probeAgain = false;

    bool active() => !done.isCompleted && gen == _generation && _running && !_disposed;

    void finish(({Connection connection, Mux? mux})? upgrade, [Object? err]) {
      if (done.isCompleted) {
        upgrade?.connection.close();
        return;
      }
      timer?.cancel();
      timer = null;
      netSub?.cancel();
      netSub = null;
      _triggerWifiProbe = null;
      _syncWifiProbe = null;
      _stopWifiProbe = null;
      if (err != null) {
        done.completeError(err);
      } else {
        done.complete(upgrade);
      }
    }

    late final Future<void> Function() probe;

    void schedule() {
      timer?.cancel();
      timer = null;
      if (!active() || BluetoothPref.prefer) return;
      timer = Timer(wifiProbeDelay(attempt, background: background), () => unawaited(probe()));
    }

    probe = () async {
      if (!active() || BluetoothPref.prefer) return;
      if (probing) {
        probeAgain = true;
        return;
      }
      probing = true;
      timer?.cancel();
      timer = null;
      Connection? wifi;
      try {
        wifi = await openWifi(pairing);
        final mx = await Mux.upgrade(wifi);
        if (!active() || BluetoothPref.prefer || wifi.isClosed) {
          wifi.close();
          return;
        }
        final ready = wifi;
        wifi = null;
        finish((connection: ready, mux: mx));
        return;
      } on Revoked catch (e) {
        wifi?.close();
        finish(null, e);
        return;
      } catch (_) {
        wifi?.close();
        attempt++;
      } finally {
        probing = false;
      }
      if (active() && !BluetoothPref.prefer) {
        if (probeAgain) {
          probeAgain = false;
          unawaited(probe());
        } else {
          schedule();
        }
      }
    };

    void trigger({bool resetBackoff = false}) {
      if (!active() || BluetoothPref.prefer) return;
      if (resetBackoff) attempt = 0;
      unawaited(probe());
    }

    void sync() {
      if (!active()) return;
      if (BluetoothPref.prefer) {
        timer?.cancel();
        timer = null;
        netSub?.cancel();
        netSub = null;
        probeAgain = false;
      } else {
        netSub ??= (networkChanges ?? _androidNetworkChanges()).listen((_) => trigger(resetBackoff: true), onError: (_, _) {});
        if (timer == null && !probing) schedule();
      }
    }

    _triggerWifiProbe = trigger;
    _syncWifiProbe = sync;
    _stopWifiProbe = () => finish(null);
    unawaited(c.closed.then((_) => finish(null)));
    sync();
    return done.future;
  }

  void _set(LinkState s) {
    state = s;
    if (!_disposed) notifyListeners();
  }

  /// A control command; window-addressed commands go to the window on screen.
  Future<Map<String, dynamic>> call(String cmd, {String? target, Map<String, dynamic>? args, bool windowed = true}) {
    final c = _c;
    if (c == null || state != LinkState.connected) return Future.error(ElisError('Not connected'));
    return c.call(cmd, target: target, args: args, window: windowed ? windowId : null);
  }

  /// Run a command, then refresh the tree; the error text on failure, null on success.
  Future<String?> act(String cmd, {String? target, Map<String, dynamic>? args, bool windowed = true}) async {
    try {
      await call(cmd, target: target, args: args, windowed: windowed);
      scheduleRefresh(const Duration(milliseconds: 150));
      return null;
    } on ElisError catch (e) {
      return e.message;
    } on TimeoutException {
      return 'The computer did not answer';
    }
  }

  Future<void> refresh() async {
    try {
      final w = await call('window.list', windowed: false);
      windows = [for (final m in (w['windows'] as List? ?? const [])) AgWindow(m as Map)];
      if (windowId != null && !windows.any((x) => x.id == windowId && x.open)) windowId = null;
      final t = await call('tree');
      final tree = t['tree'] as Map?, remote = tree?['remote'];
      // shortcut: `origin` is omitted for elis-server and also before a Mac origin answers; upgrade if Mac rows show early
      final server = remote is Map && remote['origin'] != 'mac';
      workspaces = [for (final m in (tree?['workspaces'] as List? ?? const [])) Workspace(m as Map, server: server)];
      launcherIds = (tree?['launchers'] as List?)?.cast<String>() ?? const ['terminal'];
      assistant = tree?['assistant'] is Map ? AssistantState.fromJson(tree!['assistant'] as Map) : null;
      _pollRunning();
      loaded = true;
      if (background) Watch.clear(Watch.posted.read(sessions));
      if (!_disposed) notifyListeners();
    } on ElisError catch (e) {
      error = e.message;
      if (!_disposed) notifyListeners();
      // a failed read must not end the poll that shows Elis working; a closed link's reconnect refreshes instead
      if (e.message != 'Not connected' && e.message != 'Disconnected') _pollRunning();
    } on TimeoutException {
      _pollRunning(); // the next event or poll retries
    }
  }

  void _pollRunning() {
    if (assistant?.running == true && !_disposed) scheduleRefresh(const Duration(seconds: 2));
  }

  /// Whether the transcript was read; a failure keeps the old one for the next event to retry.
  Future<bool> readAssistant({int last = 100}) async {
    try {
      final r = await call('assistant.read', args: {'last': last}, windowed: false);
      assistantEntries = [for (final e in ((r['assistant'] as Map?)?['entries'] as List? ?? const [])) AssistantEntry.fromJson(e as Map)];
      if (!_disposed) notifyListeners();
      return true;
    } on ElisError {
      return false;
    } on TimeoutException {
      return false;
    }
  }

  Future<String?> askAssistant(String text) => act('assistant.ask', args: {'text': text}, windowed: false);

  Future<String?> setProvider(String name) => act('assistant.provider', args: {'provider': name}, windowed: false);

  /// Empties the chat on the computer and re-reads it at once, not at the next event poll.
  Future<String?> clearAssistant() async {
    final error = await act('assistant.clear', windowed: false);
    if (error == null) await readAssistant();
    return error;
  }

  /// Re-reads the transcript and marks it seen, only while the sheet is on screen and the app in front.
  Future<void> rereadAssistant() async {
    if (!assistantOpen || background) return;
    // a failed read showed nothing new, so nothing is marked seen
    if (await readAssistant() && assistantOpen && !background) await markAssistantSeen();
  }

  Future<void> markAssistantSeen() async {
    try {
      await call('assistant.seen', windowed: false);
      scheduleRefresh();
    } on ElisError {
      // best effort
    } on TimeoutException {
      // best effort
    }
  }

  void scheduleRefresh([Duration delay = const Duration(milliseconds: 250)]) {
    _refreshSoon?.cancel();
    _refreshSoon = Timer(delay, refresh);
  }

  void selectWindow(String? id) {
    windowId = id;
    loaded = false;
    notifyListeners();
    refresh();
  }

  // polls events.read with elisctl's cursor rules: anchor with no cursor, then {run, after: "<next>"}
  Future<void> _eventLoop(int gen) async {
    while (gen == _generation && !_disposed) {
      try {
        final r = await call('events.read', args: _run == null ? {} : {'run': _run, 'after': _next, 'limit': 200}, windowed: false);
        final ev = r['events'] as Map;
        _run = ev['run'];
        _next = '${ev['next']}';
        final items = ev['items'] as List? ?? const [];
        if (items.isNotEmpty) {
          for (final e in items) {
            _onEvent((e as Map).cast<String, dynamic>());
          }
          scheduleRefresh();
        }
        await Future.delayed(Duration(milliseconds: items.isEmpty ? 1000 : 150));
      } on ElisError catch (e) {
        if (e.message == 'Disconnected' || e.message == 'Not connected') return;
        _run = null; // "event run changed" (the app restarted) or "event cursor expired": start over
        scheduleRefresh(Duration.zero);
        unawaited(rereadAssistant());
        await Future.delayed(const Duration(seconds: 1));
      } on TimeoutException {
        await Future.delayed(const Duration(seconds: 1));
      } catch (_) {
        _run = null; // a malformed reply: start over rather than stop watching
        scheduleRefresh(Duration.zero);
        unawaited(rereadAssistant());
        await Future.delayed(const Duration(seconds: 1));
      }
    }
  }

  @visibleForTesting
  void onEvent(Map<String, dynamic> e) => _onEvent(e);

  void _onEvent(Map<String, dynamic> e) {
    _events.add(e);
    // closed, the badge counts it from the tree
    if (e['kind'] == 'assistant.message' || e['kind'] == 'assistant.cleared') unawaited(rereadAssistant());
    if (background && e['kind'] == 'session.closed') Watch.clear(Watch.posted.closed(e['session'] as String? ?? ''));
    final a = Alert.of(e);
    if (a == null) return;
    background ? Watch.show(a, session(a.sessionId)?.workspaceName ?? '') : _alerts.add(a);
  }

  @override
  void dispose() {
    _disposed = true;
    _running = false;
    _generation++;
    _stopWifiProbe?.call();
    _refreshSoon?.cancel();
    _lifecycle.dispose();
    _c?.close();
    _alerts.close();
    _events.close();
    super.dispose();
  }
}
