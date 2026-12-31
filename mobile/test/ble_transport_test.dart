import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elis_mobile/ble_link.dart';
import 'package:elis_mobile/ble_transport.dart';
import 'package:elis_mobile/client.dart';
import 'package:elis_mobile/model.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List hex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

const fp = 'd6804234939ad32471883bb5743cf3e435d24d0e1a02085f0adf7a51634cb443';
const token = 'B9nEPMC4LDwT26URUTdmlho5YnA9mIq2gvBL86UnvVo';

/// The relay's line protocol over an in-memory plaintext link: auth, then `{cmd}` answered with [results].
Link fakeRelay(String via, {Map<String, Object?> results = const {}}) {
  final input = StreamController<Uint8List>(); // as a SecureSocket: a Stream<Uint8List>
  final lines = StreamController<List<int>>();
  lines.stream.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    final r = jsonDecode(line) as Map;
    input.add(utf8.encode('${jsonEncode({'id': r['id'], 'ok': true, 'result': results[r['cmd']] ?? {}})}\n'));
  });
  return Link(input.stream, lines.add, () => input.close(), via: via);
}

/// A raw byte channel whose far end is [respond], fed the reassembled frame bodies; its output arrives in 5-byte pieces.
Link fakeRaw(void Function(Uint8List body, void Function(Uint8List body) reply) respond) {
  final input = StreamController<List<int>>();
  final framer = BleFramer();
  void reply(Uint8List body) {
    final wire = BleFramer.frame(body);
    for (var at = 0; at < wire.length; at += 5) {
      input.add(wire.sublist(at, at + 5 > wire.length ? wire.length : at + 5));
    }
  }

  return Link(input.stream, (bytes) {
    for (final body in framer.push(Uint8List.fromList(bytes))) {
      respond(body, reply);
    }
  }, () => input.close(), via: 'BT');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // platform channel mocks and the model's lifecycle listener
  final v =jsonDecode(File('../shared/fixtures/ble-vectors.json').readAsStringSync()) as Map<String, dynamic>;
  final hs = v['handshake'] as Map<String, dynamic>;
  BleInitiator vectorInitiator() => BleInitiator.deterministic(BleIds.psk(v['token']), hex(hs['initiatorEphemeralPrivate']));

  group('pairing link', () {
    test('h and p with b=1', () {
      final p = Pairing.parse('elis://pair?h=10.0.0.2&p=8765&t=$token&f=$fp&n=mac&b=1')!;
      expect((p.host, p.port, p.bluetooth, p.key), ('10.0.0.2', 8765, true, fp));
    });

    test('b=1 without h or p', () {
      final p = Pairing.parse('elis://pair?t=$token&f=$fp&n=mac&b=1')!;
      expect((p.host, p.port, p.bluetooth, p.name, p.address), (null, null, true, 'mac', 'Bluetooth'));
    });

    test('h without b is TLS only', () {
      expect(Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp')!.bluetooth, isFalse);
    });

    test('refuses no usable address without b', () {
      expect(Pairing.parse('elis://pair?t=$token&f=$fp&n=mac'), isNull);
      expect(Pairing.parse('elis://pair?h=h&p=0&t=$token&f=$fp'), isNull);
    });

    test('with b=1 a missing or bad port leaves the pairing Bluetooth only', () {
      for (final q in ['h=h', 'h=h&p=0', 'h=h&p=x', 'h=h&p=70000']) {
        final p = Pairing.parse('elis://pair?$q&t=$token&f=$fp&n=mac&b=1')!;
        expect((p.host, p.port, p.bluetooth), (null, null, true), reason: q);
      }
    });

    test('a Bluetooth-only pairing round-trips through JSON', () {
      final p = Pairing.parse('elis://pair?t=$token&f=$fp&n=mac&b=1')!;
      expect(Pairing.fromJson(p.toJson()).toJson(), p.toJson());
    });

    test('stored pairings from before Bluetooth load, keyed by fingerprint, one per certificate', () {
      final old = jsonEncode([
        {'name': 'a', 'host': '10.0.0.2', 'port': 8765, 'token': token, 'fingerprint': fp},
        {'name': 'b', 'host': '10.0.0.3', 'port': 8765, 'token': token, 'fingerprint': fp},
        {'name': 'c', 'host': '10.0.0.4', 'port': 1, 'token': token, 'fingerprint': '0' * 64},
      ]);
      final all = PairingStore.decode(old);
      expect([for (final p in all) (p.name, p.key, p.bluetooth, p.address)],
          [('a', fp, false, '10.0.0.2:8765'), ('c', '0' * 64, false, '10.0.0.4:1')]);
    });
  });

  group('transport order', () {
    final both = Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp&b=1')!;

    // each fake records its call, then connects or fails as [up] says
    Future<String> order({required bool tlsUp, required bool bleUp, bool prefer = false}) async {
      final calls = <String>[];
      final c = await Connection.open(both, preferBluetooth: prefer, tls: (p, t) async {
        calls.add('tls $t');
        return tlsUp ? fakeRelay('Wi-Fi') : throw const SocketException('down');
      }, ble: (p) async {
        calls.add('ble');
        return bleUp ? fakeRelay('BT') : throw BleNotFound();
      });
      c.close();
      return '${calls.join(', ')} → ${c.via}';
    }

    const tls3 = 'tls 0:00:03.000000';

    test('TLS first with 3 s, then Bluetooth', () async {
      expect(await order(tlsUp: false, bleUp: true), '$tls3, ble → BT');
      expect(await order(tlsUp: true, bleUp: true), '$tls3 → Wi-Fi');
    });

    test('Prefer Bluetooth reverses it', () async {
      expect(await order(tlsUp: true, bleUp: true, prefer: true), 'ble → BT');
      expect(await order(tlsUp: true, bleUp: false, prefer: true), 'ble, $tls3 → Wi-Fi');
    });

    test('TLS-only pairings keep the 8 s timeout and never scan', () async {
      final tlsOnly = Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp')!;
      Duration? timeout;
      final c = await Connection.open(tlsOnly, tls: (p, t) async {
        timeout = t;
        return fakeRelay('Wi-Fi');
      }, ble: (p) => fail('scanned'));
      expect(timeout, const Duration(seconds: 8));
      c.close();
    });

    test('a definite error beats not found, which beats cannot reach', () async {
      await expectLater(
          Connection.open(both, tls: (p, t) async => throw SocketException('x'), ble: (p) async => throw BleNotFound()), throwsA(isA<BleNotFound>()));
      await expectLater(Connection.open(both, tls: (p, t) async => throw ElisError('cert'), ble: (p) async => throw BleNotFound()),
          throwsA(isA<ElisError>().having((e) => e.message, 'message', 'cert')));
    });
  });

  group('messages', () {
    final ble = Pairing.parse('elis://pair?t=$token&f=$fp&n=studio&b=1')!;

    Future<Object> rejected(int code) async {
      try {
        await BleTransport.open(fakeRaw((body, reply) => reply(Uint8List.fromList([code]))), token);
      } catch (e) {
        return e;
      }
      throw 'not rejected';
    }

    test('reject 0x01 says revoked, 0x02 says busy', () async {
      expect('${await rejected(1)}', 'The pairing was revoked. Pair this computer again.');
      expect('${await rejected(2)}', 'The computer is busy with another phone.');
      expect(await rejected(3), BleLinkError.badFrame);
    });

    test("not found for 2 minutes says can't find", () {
      expect(connectError(BleNotFound(), ble, const Duration(seconds: 119)), 'Looking for studio over Bluetooth…');
      expect(connectError(BleNotFound(), ble, const Duration(minutes: 2)), "Can't find studio: out of range, Bluetooth off, or the pairing was reset.");
      expect(connectError(ElisError('x'), ble, const Duration(minutes: 5)), 'x');
    });
  });

  group('revoked', () {
    final both = Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp&b=1')!;

    test('TLS unauthorized never scans', () async {
      var scanned = false;
      await expectLater(Connection.open(both, tls: (p, t) async => throw Revoked(), ble: (p) async {
        scanned = true;
        return fakeRelay('BT');
      }), throwsA(isA<Revoked>()));
      expect(scanned, isFalse);
    });

    test('stops the reconnect loop and shows the revoked message', () async {
      var calls = 0;
      final m = ElisModel(both, open: (p, {preferBluetooth = false}) async {
        calls++;
        throw Revoked();
      })..start();
      await Future.delayed(const Duration(milliseconds: 1300)); // past the first 1 s backoff
      expect((calls, m.state, m.error), (1, LinkState.offline, revokedMessage));
      m.dispose();
    });
  });

  test("resume restarts the 2-minute clock, so can't find needs 2 real minutes", () async {
    final p = Pairing.parse('elis://pair?t=$token&f=$fp&n=studio&b=1')!;
    AndroidFlutterLocalNotificationsPlugin.registerWith(); // resume asks it whether notifications are on
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dexterous.com/flutter/local_notifications'), (_) async => null);
    final m = ElisModel(p, open: (p, {preferBluetooth = false}) async => throw BleNotFound());
    m.seen = DateTime.now().subtract(const Duration(minutes: 3));
    m.resume();
    await Future.delayed(Duration.zero);
    expect(m.error, 'Looking for studio over Bluetooth…');
    m.dispose();
  });

  group("a revoked Bluetooth pairing with a blocked address says can't find", () {
    final p = Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp&n=studio&b=1')!;
    const cantFind = "Can't find studio: out of range, Bluetooth off, or the pairing was reset.";
    const looking = 'Looking for studio over Bluetooth…';

    ElisModel model(Duration unseen) {
      AndroidFlutterLocalNotificationsPlugin.registerWith(); // resume asks it whether notifications are on
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('dexterous.com/flutter/local_notifications'), (_) async => null);
      return ElisModel(p,
          open: (p, {preferBluetooth = false}) => Connection.open(p,
              preferBluetooth: preferBluetooth, tls: (p, t) async => throw TimeoutException('tls'), ble: (p) async => throw BleNotFound()))
        ..seen = DateTime.now().subtract(unseen);
    }

    Future<String?> shown(Duration unseen, {bool resumed = false}) async {
      final m = model(unseen);
      resumed ? m.resume() : m.start();
      await Future.delayed(Duration.zero);
      m.dispose();
      return m.error;
    }

    test('while the loop runs: looking for it, then cannot find it after 2 minutes', () async {
      expect(await shown(const Duration(minutes: 1)), looking);
      expect(await shown(const Duration(minutes: 3)), cantFind);
    });

    test('when the app comes back after the revoke: looking for it, since resume restarts the clock', () async {
      expect(await shown(const Duration(minutes: 3), resumed: true), looking);
    });
  });

  group('platform channel', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final p = Pairing.parse('elis://pair?t=$token&f=$fp&n=studio&b=1')!;
    late List<String> calls;
    Map connectArgs = {};

    // the Kotlin side: permissions as [granted], and connect failing with [code]
    void android({bool granted = true, String code = 'failed', String? message}) {
      calls = [];
      messenger.setMockMethodCallHandler(const MethodChannel('elis/ble/data'), (_) async => null);
      messenger.setMockMethodCallHandler(const MethodChannel('elis/ble'), (c) async {
        calls.add(c.method);
        if (c.method == 'connect') connectArgs = c.arguments as Map;
        return switch (c.method) {
          'granted' => granted,
          'connect' => throw PlatformException(code: code, message: message),
          'permit' => Completer<bool>().future, // never answers
          _ => null,
        };
      });
    }

    Future<String> failure() async {
      try {
        await openBle(p);
      } catch (e) {
        return '$e';
      }
      return 'connected';
    }

    test('a background connect only checks the permission and skips Bluetooth without it', () async {
      android(granted: false);
      expect(await failure(), notAllowedMessage);
      expect(calls, ['granted']);
    });

    test('Bluetooth off and a failed connect have their own messages', () async {
      android(code: 'off', message: 'Bluetooth is off');
      expect(await failure(), 'Bluetooth is off.');
      android(code: 'failed', message: 'GATT timed out');
      expect(await failure(), 'Bluetooth connection failed: GATT timed out');
      expect(calls, ['granted', 'connect', 'close']);
      expect(connectArgs['services'], BleIds.serviceUuids(token, DateTime.now()));
    });

    test('a permission request with no answer counts as denied', () async {
      android();
      expect(await requestBluetooth(timeout: const Duration(milliseconds: 20)), isFalse);
      expect(calls, ['permit']);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('elis/ble'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('elis/ble/data'), null);
    });
  });

  test('end to end: Bluetooth handshake from the vectors, auth, and a command whose answer spans frames', () async {
    final phone = vectorInitiator()..start();
    final keys = phone.finish(hex(hs['message2']));
    final mac = BleTransportKeys(send: NoiseCipher(keys.receive.key), receive: NoiseCipher(keys.send.key), handshakeHash: keys.handshakeHash);
    final big = 'x' * 10000; // a 2000-line scrollback answer: three frames
    final seen = <Map>[];
    var shook = false;
    final lines = StringBuffer();

    final raw = fakeRaw((body, reply) {
      if (!shook) {
        shook = true;
        expect(BleFramer.frame(body), hex(hs['message1Wire']));
        return reply(hex(hs['message2']));
      }
      lines.write(utf8.decode(mac.open(body)));
      while (lines.toString().contains('\n')) {
        final s = lines.toString();
        final r = jsonDecode(s.substring(0, s.indexOf('\n'))) as Map;
        lines
          ..clear()
          ..write(s.substring(s.indexOf('\n') + 1));
        seen.add(r);
        final out = utf8.encode('${jsonEncode({'id': r['id'], 'ok': true, 'result': {'text': big}})}\n');
        for (var at = 0; at < out.length; at += BleTransportKeys.maxChunk) {
          reply(mac.seal(Uint8List.fromList(out.sublist(at, at + BleTransportKeys.maxChunk > out.length ? out.length : at + BleTransportKeys.maxChunk))));
        }
      }
    });

    final p = Pairing(name: 'mac', token: v['token'], fingerprint: fp, bluetooth: true); // the vector token is too short for a link
    final c = await Connection.open(p, ble: (p) => BleTransport.open(raw, p.token, initiator: vectorInitiator()));
    expect(c.via, 'BT');
    final r = await c.call('session.text', target: 's1');
    expect(r['text'], big);
    expect(seen.map((m) => m['auth'] ?? m['cmd']).toList(), [v['token'], 'session.text']);
    c.close();
  });

  group('wifi upgrade from bluetooth', () {
    final both = Pairing.parse('elis://pair?h=h&p=2&t=$token&f=$fp&n=studio&b=1')!;
    final bleOnly = Pairing.parse('elis://pair?t=$token&f=$fp&n=studio&b=1')!;

    Future<Connection> fakeBt() => Connection.open(bleOnly, ble: (p) async => fakeRelay('BT'));
    Future<Connection> fakeWifi() => Connection.openWifi(both, tls: (p, t) async => fakeRelay('Wi-Fi'));

    Future<void> waitUntil(bool Function() check, {Duration timeout = const Duration(seconds: 2)}) async {
      final deadline = DateTime.now().add(timeout);
      while (!check() && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 5));
      }
      expect(check(), isTrue);
    }

    setUp(() {
      BluetoothPref.prefer = false;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('dexterous.com/flutter/local_notifications'), (_) async => null);
    });

    tearDown(() {
      BluetoothPref.prefer = false;
    });

    test('openWifi connects over TLS, exposes isClosed, and refuses Bluetooth-only pairings', () async {
      final c = await Connection.openWifi(both, tls: (p, t) async => fakeRelay('Wi-Fi'));
      expect((c.via, c.isClosed), ('Wi-Fi', false));
      c.close();
      expect(c.isClosed, isTrue);
      await expectLater(Connection.openWifi(bleOnly, tls: (p, t) => fail('called tls')), throwsA(isA<ElisError>()));
    });

    test('periodic probe upgrades BT to Wi-Fi without going offline and stops probing after', () async {
      late Connection bt;
      var wifiCalls = 0;
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      final states = <LinkState>[];
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) async => bt = await fakeBt(),
        openWifi: (p) async {
          wifiCalls++;
          if (wifiCalls == 1) throw const SocketException('unreachable');
          return fakeWifi();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(milliseconds: 15),
        networkChanges: net.stream,
      );
      m.addListener(() {
        if (m.state == LinkState.connected || states.isNotEmpty) states.add(m.state);
      });
      m.start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      await waitUntil(() => m.via == 'Wi-Fi');
      expect(wifiCalls, 2);
      expect(bt.isClosed, isTrue);
      expect(states, everyElement(LinkState.connected));
      await Future.delayed(const Duration(milliseconds: 60));
      expect(wifiCalls, 2);
      m.dispose();
    });

    test('network change event immediately triggers Wi-Fi upgrade', () async {
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      var wifiCalls = 0;
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) => fakeBt(),
        openWifi: (p) async {
          wifiCalls++;
          return fakeWifi();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(minutes: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      expect(wifiCalls, 0);
      net.add(null);
      await waitUntil(() => m.via == 'Wi-Fi');
      expect(wifiCalls, 1);
      m.dispose();
    });

    test('network change during a failing probe triggers an immediate retry', () async {
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      final firstProbe = Completer<Connection>();
      var wifiCalls = 0;
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) => fakeBt(),
        openWifi: (p) {
          wifiCalls++;
          return wifiCalls == 1 ? firstProbe.future : fakeWifi();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(minutes: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      net.add(null);
      await waitUntil(() => wifiCalls == 1);
      net.add(null); // arrives while the first probe is still failing
      await Future.delayed(Duration.zero);
      firstProbe.completeError(const SocketException('pre-DHCP'));
      await waitUntil(() => m.via == 'Wi-Fi');
      expect(wifiCalls, 2);
      m.dispose();
    });

    test('Prefer Bluetooth suppresses probing until turned off', () async {
      BluetoothPref.prefer = true;
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      var wifiCalls = 0;
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) => fakeBt(),
        openWifi: (p) async {
          wifiCalls++;
          return fakeWifi();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(milliseconds: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      net.add(null);
      await Future.delayed(const Duration(milliseconds: 50));
      expect((wifiCalls, m.via), (0, 'BT'));
      BluetoothPref.prefer = false;
      m.onPreferBluetoothChanged();
      await waitUntil(() => m.via == 'Wi-Fi');
      expect(wifiCalls, 1);
      m.dispose();
    });

    test('Bluetooth-only pairing never probes Wi-Fi', () async {
      var wifiCalls = 0;
      final m = ElisModel(
        bleOnly,
        open: (p, {preferBluetooth = false}) => fakeBt(),
        openWifi: (p) async {
          wifiCalls++;
          return fakeWifi();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(milliseconds: 10),
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      await Future.delayed(const Duration(milliseconds: 50));
      expect((wifiCalls, m.via), (0, 'BT'));
      m.dispose();
    });

    test('resume while connected on BT immediately probes and upgrades to Wi-Fi', () async {
      var wifiCalls = 0;
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) => fakeBt(),
        openWifi: (p) async {
          wifiCalls++;
          return fakeWifi();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(minutes: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      m.resume();
      await waitUntil(() => m.via == 'Wi-Fi');
      expect(wifiCalls, 1);
      m.dispose();
    });

    test('revoked error from Wi-Fi probe closes BT, goes offline, and stops reconnecting', () async {
      late Connection bt;
      var openCalls = 0;
      var wifiCalls = 0;
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) async {
          openCalls++;
          return bt = await fakeBt();
        },
        openWifi: (p) async {
          wifiCalls++;
          throw Revoked();
        },
        wifiProbeDelay: (_, {required background}) => const Duration(milliseconds: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.offline && m.error == revokedMessage);
      expect((bt.isClosed, openCalls, wifiCalls), (true, 1, 1));
      await Future.delayed(const Duration(milliseconds: 50));
      expect((openCalls, wifiCalls), (1, 1));
      m.dispose();
    });

    test('certificate mismatch from Wi-Fi probe keeps BT connected with no error', () async {
      late Connection bt;
      var wifiCalls = 0;
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) async => bt = await fakeBt(),
        openWifi: (p) async {
          wifiCalls++;
          throw ElisError('The computer presented a different certificate. Pair it again.');
        },
        wifiProbeDelay: (_, {required background}) => const Duration(minutes: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      net.add(null);
      await waitUntil(() => wifiCalls == 1);
      await Future.delayed(const Duration(milliseconds: 30));
      expect((bt.isClosed, m.state, m.via, m.error), (false, LinkState.connected, 'BT', null));
      m.dispose();
    });

    test('dispose during in-flight Wi-Fi probe closes the late Wi-Fi connection', () async {
      final pending = Completer<Connection>();
      var wifiCalls = 0;
      final net = StreamController<void>.broadcast();
      addTearDown(net.close);
      final m = ElisModel(
        both,
        open: (p, {preferBluetooth = false}) => fakeBt(),
        openWifi: (p) {
          wifiCalls++;
          return pending.future;
        },
        wifiProbeDelay: (_, {required background}) => const Duration(minutes: 10),
        networkChanges: net.stream,
      )..start();
      await waitUntil(() => m.state == LinkState.connected && m.via == 'BT');
      net.add(null);
      await waitUntil(() => wifiCalls == 1);
      m.dispose();
      final lateWifi = await fakeWifi();
      pending.complete(lateWifi);
      await waitUntil(() => lateWifi.isClosed);
    });
  });
}
