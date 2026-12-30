import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/assistant_turns.dart';
import 'package:pocket_agent/continuity_checkpoint_bundle.dart';
import 'package:pocket_agent/continuity_import.dart';
import 'package:pocket_agent/continuity_lan.dart';
import 'package:pocket_agent/continuity_peer_store.dart';
import 'package:pocket_agent/continuity_replay_guard.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/p2_capsule.dart';
import 'package:pocket_agent/pages/continuity_transfer_dialog.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Secrets implements ContinuitySecretCipher {
  @override
  Future<String?> encrypt(String plaintext) async => 'enc1:$plaintext';
  @override
  Future<String?> decrypt(String ciphertext) async => ciphertext.substring(5);
}

class _Loopback implements LanDiscovery {
  final ready = Completer<({String name, int port})>();
  final bool ignoreName;
  int closed = 0;
  _Loopback({this.ignoreName = false});

  @override
  Future<LocalLink> wifi() async =>
      (ip: InternetAddress.loopbackIPv4, prefix: 8);
  @override
  Future<void> advertise(String name, int port) async =>
      ready.complete((name: name, port: port));
  @override
  Future<NearbyEndpoint> find(List<String> names) async {
    final endpoint = await ready.future;
    if (!ignoreName) expect(names, contains(endpoint.name));
    return (ip: InternetAddress.loopbackIPv4, port: endpoint.port);
  }

  @override
  Future<void> close() async {
    closed++;
  }
}

class _EnvelopeTestCipher implements P2CapsuleCipher {
  @override
  Future<String> encrypt(String plaintext, String passphrase) async {
    final payload = base64Url.encode(utf8.encode(plaintext));
    final mac = sha256.convert(utf8.encode('$passphrase:$plaintext'));
    return 'test1:$mac:$payload';
  }

  @override
  Future<String> decrypt(String ciphertext, String passphrase) async {
    final parts = ciphertext.split(':');
    if (parts.length != 3 || parts.first != 'test1') {
      throw const FormatException('bad test envelope');
    }
    final plaintext = utf8.decode(base64Url.decode(parts[2]));
    final expected = sha256.convert(utf8.encode('$passphrase:$plaintext'));
    if (parts[1] != expected.toString()) {
      throw const FormatException('wrong pairwise key');
    }
    return plaintext;
  }
}

const _source = 'dev_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _target = 'dev_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
final _pairwiseKey = List<int>.generate(32, (index) => 255 - index);

List<ChatMessage> _messages() => [
      ChatMessage(
        id: 'user_1',
        role: 'user',
        content: 'continue the synthetic task',
        time: DateTime.utc(2026, 12, 29, 12),
      ),
      ChatMessage(
        id: 'assistant_1',
        role: 'assistant',
        toolCall: ToolCallInfo(
          id: 'call_1',
          name: 'open_app',
          arguments: '{"package":"synthetic"}',
        ),
        time: DateTime.utc(2026, 12, 29, 12, 1),
      ),
      ChatMessage(
        id: 'tool_1',
        role: 'tool',
        content: 'synthetic action completed',
        time: DateTime.utc(2026, 12, 29, 12, 1, 1),
      ),
    ];

TaskCheckpoint _checkpoint(List<ChatMessage> messages) => TaskCheckpoint(
      id: 'checkpoint_01',
      sessionId: 'session_01',
      sessionTitle: 'Synthetic task',
      label: 'safe boundary',
      version: 3,
      createdAt: DateTime.utc(2026, 12, 29, 12, 2).millisecondsSinceEpoch,
      messageCount: messages.length,
      lastMessageId: messages.last.id,
      snapshotDigest: sha256
          .convert(
              utf8.encode(jsonEncode(messages.map((m) => m.toJson()).toList())))
          .toString(),
      permissionMode: 'readonly',
      preset: 'standard',
      channelId: 'channel_not_transferred',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<String> seal(List<ChatMessage> messages,
          {DateTime? now, bool images = false}) =>
      ContinuityCheckpointBundleCodec.seal(
        sourceDeviceId: _source,
        targetDeviceId: _target,
        checkpoint: _checkpoint(messages),
        messages: messages,
        pairwiseKey: _pairwiseKey,
        cipher: _EnvelopeTestCipher(),
        now: now,
        includePreviews: images,
      );
  Future<ContinuityImport> preview() async {
    final peers = EncryptedContinuityPeerKeyStore(cipher: _Secrets());
    await peers.trustPeerKey(
        peerDeviceId: _source,
        sharedKey: _pairwiseKey,
        userConfirmedPairing: true);
    return (await ContinuityImport.preview(
        capsule: await seal(_messages()),
        localId: _target,
        peerId: _source,
        peers: peers,
        cipher: _EnvelopeTestCipher()))!;
  }

  Future<HandoffResult> restore(ContinuityImport item, AppStore store,
          {bool confirmed = true}) =>
      item.restore(
          confirmed: confirmed,
          localId: _target,
          store: store,
          replayGuard: PersistentContinuityReplayGuard());

  Future<ContinuityLan> endpoint(_Loopback network,
      {required bool sender, bool mismatch = false}) async {
    final peers = EncryptedContinuityPeerKeyStore(cipher: _Secrets());
    final peer = sender ? _target : _source;
    await peers.trustPeerKey(
        peerDeviceId: peer,
        sharedKey: mismatch ? List.filled(32, 22) : _pairwiseKey,
        userConfirmedPairing: true);
    return ContinuityLan(
      localId: sender ? _source : _target,
      peerId: peer,
      peers: peers,
      discovery: network,
      cipher: _EnvelopeTestCipher(),
    );
  }

  for (final receiving in [true, false]) {
    testWidgets('manual fallback needs an explicit tap, receiving=$receiving',
        (t) async {
      var requests = 0;
      final network = _Loopback();
      await t.binding.setSurfaceSize(const Size(320, 490));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Builder(
                  builder: (ctx) => TextButton(
                      onPressed: () async {
                        final lan = await endpoint(network, sender: !receiving);
                        if (!ctx.mounted) return;
                        await runNearbyTransfer<bool>(
                          ctx,
                          lan: lan,
                          receiving: receiving,
                          start: () async =>
                              throw TimeoutException('synthetic'),
                          onManual: () => requests++,
                        );
                      },
                      child: const Text('开始传输'))))));
      final label = receiving ? '改用手动导入' : '改为复制密文';
      for (final button in ['关闭', label]) {
        await t.tap(find.text('开始传输'));
        await t.pumpAndSettle();
        expect(find.text('未能完成传输'), findsOneWidget);
        expect(find.text(label), findsOneWidget);
        expect(requests, 0);
        await t.tap(find.text(button));
        await t.pumpAndSettle();
        expect(find.text('未能完成传输'), findsNothing);
      }
      expect(requests, 1);
      expect(network.closed, 2);
    });
  }

  test(
      'real TCP transfer returns a verified preview, and closes both endpoints',
      () async {
    final network = _Loopback();
    final sender = await endpoint(network, sender: true);
    final receiver = await endpoint(network, sender: false);
    final large = _messages();
    large.first.content = 'a' * 60000;
    final capsule = await seal(large);
    final incoming = receiver.receive();
    final pending = sender.send(capsule);
    final preview = await incoming;
    await pending;
    expect(preview.bundle.messages.first.content, large.first.content);
    expect(network.closed, 2);
    expect((await network.ready.future).name,
        matches(RegExp('^Lumo-[a-f0-9]{32}')));
    final store = AppStore();
    await store.load();
    expect(await restore(preview, store), HandoffResult.saved);
    expect(await restore(preview, store), HandoffResult.alreadyUsed);
  });

  test('same address with a different pairing key cannot accept transfer',
      () async {
    final network = _Loopback(ignoreName: true);
    final sender = await endpoint(network, sender: true);
    final receiver = await endpoint(network, sender: false, mismatch: true);
    final capsule = await seal(_messages());
    await Future.wait([
      expectLater(receiver.receive(), throwsA(isA<Exception>())),
      expectLater(sender.send(capsule), throwsFormatException),
    ]);
    expect(network.closed, 2);
  });

  test('cancelled receiver releases its port and does not issue a receipt',
      () async {
    final network = _Loopback();
    final receiver = await endpoint(network, sender: false);
    final waiting = expectLater(receiver.receive(), throwsA(anything));
    final ad = await network.ready.future;
    await receiver.close();
    await waiting;
    expect(network.closed, 1);
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, ad.port);
    await free.close();
  });

  test(
      'acceptance requires confirmation, survives reload and cannot be replayed',
      () async {
    final store = AppStore();
    await store.load();
    final item = await preview();
    final before = store.sessions.length;
    expect(
        await restore(item, store, confirmed: false), HandoffResult.cancelled);
    expect(store.sessions, hasLength(before));
    item.bundle.messages.first.content = 'modified after preview';
    expect(await restore(item, store), HandoffResult.saved);
    final again = AppStore();
    await again.load();
    expect(again.currentSession!.permissionMode, 'readonly');
    expect(again.currentSession!.preset, 'chat');
    expect(again.currentSession!.messages.first.content,
        'continue the synthetic task');
    expect(await restore(item, again), HandoffResult.alreadyUsed);
    expect(again.sessions, hasLength(before + 1));
  });

  test('revocation on a different page invalidates a pending preview',
      () async {
    final item = await preview();
    final store = AppStore();
    await store.load();
    final other = EncryptedContinuityPeerKeyStore(cipher: _Secrets());
    await other.revokePeer(_source);
    expect(await restore(item, store), HandoffResult.invalid);
    await other.trustPeerKey(
        peerDeviceId: _source,
        sharedKey: List.filled(32, 2),
        userConfirmedPairing: true);
    expect(await restore(item, store), HandoffResult.invalid);
  });

  test('a failed write leaves no empty or partial session', () async {
    final store = AppStore();
    final item = await preview();
    expect(await restore(item, store), HandoffResult.writeFailed);
    expect(store.sessions, isEmpty);
    expect(store.currentSessionId, isNull);
  });

  test('expired ciphertext is rejected before preview', () async {
    final capsule = await seal(_messages(),
        now: DateTime.now().subtract(const Duration(minutes: 11)));
    await expectLater(
        ContinuityCheckpointBundleCodec.open(
          capsule: capsule,
          localDeviceId: _target,
          expectedPeerDeviceId: _source,
          pairwiseKey: _pairwiseKey,
          cipher: _EnvelopeTestCipher(),
        ),
        throwsFormatException);
  });

  test('paths and machine receipts cannot become target attachments or prompts',
      () async {
    final messages = _messages();
    messages.first.images.add('/not/a/local/file.jpg');
    messages.add(ChatMessage(
        id: 'r',
        role: 'user',
        content: '〔Skydive 回执〕sensitive receipt',
        images: ['/shots/screen.jpg']));
    final capsule = await seal(messages);
    final opened = await ContinuityCheckpointBundleCodec.open(
      capsule: capsule,
      localDeviceId: _target,
      expectedPeerDeviceId: _source,
      pairwiseKey: _pairwiseKey,
      cipher: _EnvelopeTestCipher(),
    );
    expect(opened.messages.every((m) => m.images.isEmpty), isTrue);
    expect(opened.messages.last.role, 'assistant');
    expect(jsonEncode(opened.messages), isNot(contains('sensitive receipt')));
    expect(jsonEncode(opened.messages), isNot(contains('.jpg')));
    await expectLater(
        seal([
          ChatMessage(
              id: 'i', role: 'user', handoffPreviews: ['/remote/path.jpg'])
        ], images: true),
        throwsFormatException);
  });

  test('user quotes survive handoff and still form a separate turn', () async {
    const quote = '〔Skydive 回执〕请解释这个标记';
    final capsule = await seal([
      ChatMessage(id: 'user', role: 'user', userAuthored: true, content: quote)
    ]);
    final opened = await ContinuityCheckpointBundleCodec.open(
        capsule: capsule,
        localDeviceId: _target,
        expectedPeerDeviceId: _source,
        pairwiseKey: _pairwiseKey,
        cipher: _EnvelopeTestCipher());
    expect(opened.messages.single.userAuthored, isTrue);
    expect(opened.messages.single.content, quote);
    expect(opened.messages.single.role, 'user');
  });

  test('failed tool and device receipts stay visible after handoff', () async {
    final items = _messages();
    items[1].toolStatus = 'denied';
    items[2].content = '未执行 demo';
    items.add(ChatMessage(
        id: 'device', role: 'user', content: '〔Skydive 回执〕E11 private'));
    items.add(ChatMessage(id: 'end', role: 'assistant', content: '已结束'));
    final opened = await ContinuityCheckpointBundleCodec.open(
        capsule: await seal(items),
        localDeviceId: _target,
        expectedPeerDeviceId: _source,
        pairwiseKey: _pairwiseKey,
        cipher: _EnvelopeTestCipher());
    expect(chatDisplayRows(opened.messages, {}).every((r) => !r.isHistory),
        isTrue);
    expect(opened.messages[3].content, isNot(contains('private')));
    expect(opened.messages[3].content, startsWith('⚠'));
  });

  group('P3-031 encrypted checkpoint bundle', () {
    test('seals content with the peer key and strips executable tool calls',
        () async {
      final messages = _messages();
      final capsule = await ContinuityCheckpointBundleCodec.seal(
        sourceDeviceId: _source,
        targetDeviceId: _target,
        checkpoint: _checkpoint(messages),
        messages: messages,
        pairwiseKey: _pairwiseKey,
        cipher: _EnvelopeTestCipher(),
      );
      expect(capsule, startsWith(P2CapsuleCodec.format));
      expect(capsule, isNot(contains('continue the synthetic task')));
      expect(capsule, isNot(contains('channel_not_transferred')));

      final opened = await ContinuityCheckpointBundleCodec.open(
        capsule: capsule,
        localDeviceId: _target,
        expectedPeerDeviceId: _source,
        pairwiseKey: _pairwiseKey,
        cipher: _EnvelopeTestCipher(),
      );
      expect(opened.sourceDeviceId, _source);
      expect(opened.targetDeviceId, _target);
      expect(opened.checkpointId, 'checkpoint_01');
      expect(opened.messages, hasLength(3));
      expect(opened.messages[1].toolCall, isNull);
      expect(opened.messages[1].content, contains('不会重放'));
      expect(opened.messages[2].role, 'assistant');
      expect(
          opened.messages[2].content, contains('synthetic action completed'));
    });

    test('rejects the wrong target and wrong peer key', () async {
      final messages = _messages();
      final capsule = await ContinuityCheckpointBundleCodec.seal(
        sourceDeviceId: _source,
        targetDeviceId: _target,
        checkpoint: _checkpoint(messages),
        messages: messages,
        pairwiseKey: _pairwiseKey,
        cipher: _EnvelopeTestCipher(),
      );
      await expectLater(
        ContinuityCheckpointBundleCodec.open(
          capsule: capsule,
          localDeviceId: _source,
          expectedPeerDeviceId: _target,
          pairwiseKey: _pairwiseKey,
          cipher: _EnvelopeTestCipher(),
        ),
        throwsFormatException,
      );
      await expectLater(
        ContinuityCheckpointBundleCodec.open(
          capsule: capsule,
          localDeviceId: _target,
          expectedPeerDeviceId: _source,
          pairwiseKey: List<int>.filled(32, 0),
          cipher: _EnvelopeTestCipher(),
        ),
        throwsFormatException,
      );
    });

    test('rejects changed source checkpoint content', () async {
      final messages = _messages();
      final checkpoint = _checkpoint(messages);
      final changed = [...messages]..[0] =
          ChatMessage(id: 'user_1', role: 'user', content: 'changed');
      await expectLater(
        ContinuityCheckpointBundleCodec.seal(
          sourceDeviceId: _source,
          targetDeviceId: _target,
          checkpoint: checkpoint,
          messages: changed,
          pairwiseKey: _pairwiseKey,
          cipher: _EnvelopeTestCipher(),
        ),
        throwsStateError,
      );
    });
  });
}
