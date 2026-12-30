import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'continuity_import.dart';
import 'continuity_protocol.dart';
import 'p2_capsule.dart';

typedef LocalLink = ({InternetAddress ip, int prefix});
typedef NearbyEndpoint = ({InternetAddress ip, int port});

abstract interface class LanDiscovery {
  Future<LocalLink> wifi();
  Future<void> advertise(String name, int port);
  Future<NearbyEndpoint> find(List<String> names);
  Future<void> close();
}

class AndroidLanDiscovery implements LanDiscovery {
  static const _channel = MethodChannel('pocket_agent/continuity_lan');
  final _id = _nonce();

  @override
  Future<LocalLink> wifi() async {
    final value =
        (await _channel.invokeMapMethod<String, Object?>('wifi', {'id': _id}))!;
    return (
      ip: InternetAddress(value['ip'] as String),
      prefix: value['prefix'] as int
    );
  }

  @override
  Future<void> advertise(String name, int port) async {
    await _channel.invokeMethod<bool>(
        'advertise', {'id': _id, 'name': name, 'port': port});
  }

  @override
  Future<NearbyEndpoint> find(List<String> names) async {
    final value = (await _channel.invokeMapMethod<String, Object?>(
        'find', {'id': _id, 'names': names}))!;
    return (
      ip: InternetAddress(value['ip'] as String),
      port: value['port'] as int
    );
  }

  @override
  Future<void> close() => _channel.invokeMethod<void>('close', {'id': _id});
}

String _nonce() {
  final random = Random.secure();
  return base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
}

bool _sameSubnet(LocalLink link, InternetAddress target) {
  final a = link.ip.rawAddress;
  final b = target.rawAddress;
  if (a.length != 4 || b.length != 4 || link.prefix < 8 || link.prefix > 32)
    return false;
  for (var i = 0; i < link.prefix; i++) {
    if ((a[i ~/ 8] ^ b[i ~/ 8]) & (128 >> (i % 8)) != 0) return false;
  }
  return true;
}

/// Single-use rendezvous. Receipt means the peer has a verified preview,
/// not that the user has approved or persisted a new chat.
class ContinuityLan {
  final String localId;
  final String peerId;
  final ContinuityPeerKeyLeaseStore peers;
  final LanDiscovery discovery;
  final P2CapsuleCipher cipher;
  ServerSocket? _listener;
  Socket? _connection;
  bool _closed = false;
  bool _started = false;

  ContinuityLan({
    required this.localId,
    required this.peerId,
    required this.peers,
    LanDiscovery? discovery,
    P2CapsuleCipher? cipher,
  })  : discovery = discovery ?? AndroidLanDiscovery(),
        cipher = cipher ?? AndroidPassphraseCapsuleCipher();

  static const _maxCapsule = P2CapsuleCodec.maxPlaintextBytes * 2;

  void _active() {
    if (_closed) throw const SocketException('closed');
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _connection?.destroy();
    await _listener?.close();
    try {
      await discovery.close();
    } catch (_) {
      // Android also unregisters on pause, timeout and activity destruction.
    }
  }

  Future<T> _run<T>(Future<T> Function() task, int seconds) async {
    if (_started) throw StateError('Transfer already started');
    _active();
    _started = true;
    try {
      return await task().timeout(Duration(seconds: seconds));
    } finally {
      await close();
    }
  }

  Future<List<int>> _key() async {
    final key = await peers.keyForPeer(peerId);
    _active();
    if (key == null || key.length < 32)
      throw const FormatException('Pairing unavailable');
    return key;
  }

  String _mac(List<int> key, List<Object> fields) => Hmac(sha256, key)
      .convert(utf8.encode(jsonEncode(['lumo.lan.v1', ...fields])))
      .toString();

  List<String> _names(List<int> key, String source, String target) {
    final slot = DateTime.now().millisecondsSinceEpoch ~/ 120000;
    return [
      for (final offset in [0, -1, 1])
        'Lumo-' +
            _mac(key, ['find', source, target, slot + offset]).substring(0, 32)
    ];
  }

  void _check(String expected, String actual) {
    if (actual.length != expected.length)
      throw const FormatException('Invalid response');
    int diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= actual.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    if (diff != 0) throw const FormatException('Unauthenticated response');
  }

  Future<void> send(String capsule) => _run(() async {
        if (!capsule.startsWith(P2CapsuleCodec.format) ||
            capsule.length > _maxCapsule ||
            capsule.contains('\n') ||
            capsule.contains('\r')) {
          throw const FormatException('Invalid capsule');
        }
        final link = await discovery.wifi();
        final key = await _key();
        final remote = await discovery.find(_names(key, localId, peerId));
        _active();
        if (!_sameSubnet(link, remote.ip) ||
            remote.port < 1024 ||
            remote.port > 65535) {
          throw const SocketException('Unavailable endpoint');
        }
        final socket = await Socket.connect(remote.ip, remote.port,
            sourceAddress: link.ip, timeout: const Duration(seconds: 5));
        await _exchange(socket, 160, (wire) async {
          final challenge = _nonce();
          final digest = sha256.convert(ascii.encode(capsule)).toString();
          final context = [localId, peerId, challenge, digest];
          await wire.write('$challenge $digest');
          final proof = await wire.read();
          _check(_mac(key, ['receiver', ...context]), proof);
          _check(_mac(await _key(), ['receiver', ...context]), proof);
          await wire.write(_mac(key, ['sender', ...context]));
          await wire.write(capsule);
          _check(_mac(key, ['preview', ...context]), await wire.read());
        });
      }, 36);

  Future<ContinuityImport> receive() => _run(() async {
        final link = await discovery.wifi();
        final key = await _key();
        final listener = await ServerSocket.bind(link.ip, 0, backlog: 1);
        if (_closed) await listener.close();
        _active();
        _listener = listener;
        await discovery.advertise(
            _names(key, peerId, localId).first, listener.port);
        _active();
        final socket = await listener.first;
        if (!_sameSubnet(link, socket.remoteAddress)) {
          socket.destroy();
          throw const SocketException('Unavailable source');
        }
        return _exchange(socket, _maxCapsule + 200, (wire) async {
          final hello = await wire.read();
          if (!RegExp(r'^[A-Za-z0-9_-]{32} [a-f0-9]{64}$').hasMatch(hello)) {
            throw const FormatException('Invalid greeting');
          }
          final parts = hello.split(' ');
          final context = [peerId, localId, ...parts];
          await wire.write(_mac(await _key(), ['receiver', ...context]));
          _check(_mac(key, ['sender', ...context]), await wire.read());
          final capsule = await wire.read();
          _check(parts.last, sha256.convert(ascii.encode(capsule)).toString());
          final preview = await ContinuityImport.preview(
            capsule: capsule,
            localId: localId,
            peerId: peerId,
            peers: peers,
            cipher: cipher,
          );
          _active();
          if (preview == null)
            throw const FormatException('Cannot verify checkpoint');
          await wire.write(_mac(key, ['preview', ...context]));
          return preview;
        });
      }, 60);

  Future<T> _exchange<T>(
      Socket socket, int limit, Future<T> Function(_Wire) task) async {
    if (_closed) socket.destroy();
    _active();
    _connection = socket;
    final wire = _Wire(socket, limit);
    try {
      return await task(wire).timeout(const Duration(seconds: 15));
    } finally {
      await wire.lines.cancel();
    }
  }
}

class _Wire {
  final Socket socket;
  final StreamIterator<String> lines;

  _Wire(this.socket, int remaining)
      : lines = StreamIterator(socket
            .map<List<int>>((chunk) {
              remaining -= chunk.length;
              if (remaining < 0)
                throw const FormatException('Transfer too large');
              return chunk;
            })
            .transform(ascii.decoder)
            .transform(const LineSplitter()));

  Future<String> read() async {
    if (!await lines.moveNext()) throw const SocketException('Disconnected');
    return lines.current;
  }

  Future<void> write(String text) async {
    socket.writeln(text);
    await socket.flush();
  }
}
