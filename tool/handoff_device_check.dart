import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/assistant_turns.dart';
import 'package:pocket_agent/continuity_checkpoint_bundle.dart';
import 'package:pocket_agent/continuity_device_identity.dart';
import 'package:pocket_agent/continuity_import.dart';
import 'package:pocket_agent/continuity_lan.dart';
import 'package:pocket_agent/continuity_pairing.dart';
import 'package:pocket_agent/continuity_peer_store.dart';
import 'package:pocket_agent/continuity_replay_guard.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/theme.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/p2_capsule.dart';
import 'package:pocket_agent/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Two logical endpoints on ONE Android device. No second physical device,
// user chat, external action, internet request or camera access.
const _sender = 'dev_12345678901234567890123456789012';
void report(String message) => debugPrint('LUMO1230 $message');

void check(bool value, String name) {
  if (!value) throw StateError(name);
  report('$name PASS');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setPrefix('lumo_qa_1230_isolated_v2.');
  final prefs = await SharedPreferences.getInstance();
  final store = AppStore();
  await store.load();
  store.onboardingDone = true;
  store.askPermissionsOnLaunch = false;
  final local = await ContinuityDeviceIdentityStore().currentDeviceId();
  final peers = EncryptedContinuityPeerKeyStore(
      cipher: const AndroidKeyStoreContinuitySecretCipher());
  final cipher = AndroidPassphraseCapsuleCipher();
  Future<ContinuityImport?> inspect(String capsule) => ContinuityImport.preview(
        capsule: capsule,
        localId: local,
        peerId: _sender,
        peers: peers,
        cipher: cipher,
      );
  Future<HandoffResult> accept(ContinuityImport preview, bool confirmed) =>
      preview.restore(
          confirmed: confirmed,
          localId: local,
          store: store,
          replayGuard: PersistentContinuityReplayGuard());
  var stage = 'start';
  final previous = prefs.getString('fixture');
  if (previous != null) {
    runApp(const MaterialApp(
        home: Scaffold(body: Center(child: Text('Lumo · 恢复检查')))));
    try {
      final preview = await inspect(previous);
      check(preview != null, 'keystore_after_restart');
      final restored = store.currentSession!;
      check(
          restored.messages.length == 6 &&
              restored.permissionMode == 'readonly' &&
              restored.preset == 'chat' &&
              restored.messages
                  .every((m) => m.toolCall == null && m.images.isEmpty) &&
              restored.messages.first.handoffPreviews.length == 1,
          'copy_after_restart');
      check(await accept(preview!, true) == HandoffResult.alreadyUsed,
          'replay_after_restart');
      await peers.revokePeer(_sender);
      check(await accept(preview, true) == HandoffResult.invalid,
          'revoke_after_preview');
    } catch (error) {
      report('restart FAIL type=' + error.runtimeType.toString());
    } finally {
      for (final key in prefs.getKeys().toList()) {
        await prefs.remove(key);
      }
      await prefs.reload();
      check(prefs.getKeys().isEmpty, 'isolated_cleanup');
    }
    return;
  }
  final session = store.createSession(title: '项目周报');
  final fixture = await Directory.systemTemp.createTemp('lumo_qa_1230_');
  final file = File(fixture.path + '/sample.png');
  await file.writeAsBytes(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
  session.messages.addAll([
    ChatMessage(id: 'q1', role: 'user', content: '这周我还要做什么？请按优先级整理。'),
    for (final i in [1, 2]) ...[
      ChatMessage(
          id: 'step$i',
          role: 'assistant',
          content: i == 1 ? '先核对本周计划。' : '再按截止时间排序。',
          toolCall: ToolCallInfo(
              id: 'c$i', name: i == 1 ? '查看计划' : '整理清单', arguments: '{}'),
          toolStatus: 'allowed'),
      ChatMessage(
          id: 'r$i',
          role: 'tool',
          toolCallId: 'c$i',
          content: i == 1 ? '还有两项待办' : '已按截止时间排序'),
    ],
    ChatMessage(
        id: 'answer',
        role: 'assistant',
        content:
            '本周还有 **2 项待办**。建议先处理周三要交的初稿。\n\n1. **周三前**  完成项目周报初稿。\n2. **周五前**  核对下周的交付清单。'),
  ]);
  runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      home: ChatPage(store: store, session: session)));
  try {
    stage = 'source';
    final rows = chatDisplayRows(session.messages, {});
    check(rows.length == 3 && rows[1].actions == 2 && rows[1].count == 4,
        'assistant_group');
    final copy = ChatSession(
        id: 'fixture',
        title: '接续检查',
        messages: session.messages
            .map((m) => ChatMessage.fromJson(m.toJson()))
            .toList());
    copy.messages.first.images.add(file.path);
    store.sessions.add(copy);
    final cp = store.createCheckpoint(copy, label: '小图与消息')!;
    final key =
        ContinuityPairingInvite.create(sourceDeviceId: _sender).sharedKey;
    for (final id in [_sender, local]) {
      check(
          await peers.trustPeerKey(
              peerDeviceId: id, sharedKey: key, userConfirmedPairing: true),
          'synthetic_peer_key');
    }
    stage = 'seal';
    final capsule = await ContinuityCheckpointBundleCodec.seal(
        sourceDeviceId: _sender,
        targetDeviceId: local,
        checkpoint: cp,
        messages: copy.messages,
        pairwiseKey: key,
        cipher: cipher,
        includePreviews: true);
    await file.delete();
    final manual = await inspect(capsule);
    check(
        manual != null &&
            manual.bundle.messages.first.images.isEmpty &&
            manual.bundle.messages.first.handoffPreviews.length == 1,
        'native_cipher_thumbnail');
    check(
        await accept(manual!, false) == HandoffResult.cancelled &&
            store.currentSession == session,
        'cancel_no_copy');
    stage = 'discovery';
    final receiver =
        ContinuityLan(localId: local, peerId: _sender, peers: peers);
    final sender = ContinuityLan(localId: _sender, peerId: local, peers: peers);
    ContinuityImport? incoming;
    try {
      await AndroidLanDiscovery().wifi();
      report('local_wifi_ipv4 true');
      await Future.wait<void>([
        receiver.receive().then((item) {
          incoming = item;
        }),
        sender.send(capsule),
      ], eagerError: true)
          .timeout(const Duration(seconds: 30));
      check(incoming?.bundle.offer.transferId == manual.bundle.offer.transferId,
          'same_phone_nsd_tcp');
    } catch (error) {
      report('same_phone_nsd_tcp FAIL type=' + error.runtimeType.toString());
    } finally {
      await receiver.close();
      await sender.close();
    }
    stage = 'restore';
    check(await accept(incoming ?? manual, true) == HandoffResult.saved,
        'approved_copy');
    check(
        store.currentSession!.permissionMode == 'readonly' &&
            store.currentSession!.messages.length == 6 &&
            session.messages.length == 6,
        'copy_and_original');
    await prefs.setString('fixture', capsule);
    report('READY_RESTART');
  } catch (error, stack) {
    report('FAIL stage=$stage type=' +
        error.runtimeType.toString() +
        ' ' +
        stack.toString().split('\n').first);
    for (final key in prefs.getKeys().toList()) {
      await prefs.remove(key);
    }
  } finally {
    if (await file.exists()) await file.delete();
    await fixture.delete();
  }
}
