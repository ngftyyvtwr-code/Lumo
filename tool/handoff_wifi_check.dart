import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:pocket_agent/continuity_checkpoint_bundle.dart';
import 'package:pocket_agent/continuity_device_identity.dart';
import 'package:pocket_agent/continuity_import.dart';
import 'package:pocket_agent/continuity_lan.dart';
import 'package:pocket_agent/continuity_peer_store.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/p2_capsule.dart';
import 'package:pocket_agent/pages/chat_page.dart';
import 'package:pocket_agent/pages/continuity_checkpoint_import_page.dart';
import 'package:pocket_agent/pages/continuity_transfer_dialog.dart';
import 'package:pocket_agent/store.dart';
import 'package:pocket_agent/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The default fixture exchanges only QA trust and the address by USB.
// USB control mode explicitly uses loopback, without NSD or LAN claims.
class _FixtureDiscovery extends AndroidLanDiscovery {
  final File handback;
  final String target;
  final bool usb;
  _FixtureDiscovery(this.handback, this.target, this.usb);

  @override
  Future<LocalLink> wifi() async {
    if (usb) return (ip: InternetAddress.loopbackIPv4, prefix: 8);
    return super.wifi();
  }

  @override
  Future<void> advertise(String name, int port) async {
    if (!usb) await super.advertise(name, port);
    final link = await wifi();
    await handback.writeAsString(
        jsonEncode({
          'target': target,
          'ip': link.ip.address,
          'port': port,
          'name': name,
        }),
        flush: true);
  }
}

void log(String text) => debugPrint('LUMOWIFI $text');

// The PC fixture binds only to the existing Windows mobile hotspot.
// The port is supplied over USB. No messages are sent over USB in this mode.
class _HotspotDiscovery extends AndroidLanDiscovery {
  final int port;
  _HotspotDiscovery(this.port);

  @override
  Future<NearbyEndpoint> find(List<String> names) async =>
      (ip: InternetAddress('192.168.137.1'), port: port);
}

Future<void> _sendToPc(AppStore store, EncryptedContinuityPeerKeyStore peers,
    String local, String pc, int port, File handback) async {
  runApp(const MaterialApp(
      home: Scaffold(body: Center(child: Text('Lumo · 发送合成检查点到本机热点')))));
  final lan = ContinuityLan(
      localId: local,
      peerId: pc,
      peers: peers,
      discovery: _HotspotDiscovery(port));
  try {
    final session = store.createSession(title: '发送测试');
    session.messages.addAll([
      ChatMessage(id: 'q', role: 'user', content: '安排本周任务'),
      ChatMessage(id: 'a', role: 'assistant', content: '周五核对清单'),
    ]);
    final capsule = await ContinuityCheckpointBundleCodec.seal(
        sourceDeviceId: local,
        targetDeviceId: pc,
        checkpoint: store.createCheckpoint(session)!,
        messages: session.messages,
        pairwiseKey: (await peers.keyForPeer(pc))!,
        cipher: AndroidPassphraseCapsuleCipher());
    await handback.writeAsString(jsonEncode({'source': local}), flush: true);
    log('outbound_ready transport=WIFI');
    await lan.send(capsule);
    log('outbound_verified_preview=true');
  } catch (error, stack) {
    final line = RegExp(r'continuity_lan\.dart:(\d+)')
        .firstMatch(stack.toString())
        ?.group(1);
    log('outbound_failed type=${error.runtimeType} line=$line');
  } finally {
    await lan.close();
  }
}

Future<void> _clearTest(SharedPreferences prefs) async {
  for (final key in prefs.getKeys().toList()) {
    await prefs.remove(key);
  }
  await prefs.reload();
  log('isolated_cleanup=${prefs.getKeys().isEmpty}');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setPrefix('lumo_qa_pc_1230.');
  final prefs = await SharedPreferences.getInstance();
  final store = AppStore();
  await store.load();
  // Match the private run-as cache used by the existing workstation fixture.
  const root = '/data/user/0/com.pocketagent.pocket_agent.debug/cache';
  final bootstrap = File('$root/lumo_pc_1230_init.json');
  final handback = File('$root/lumo_pc_1230_ready.json');
  final peers = EncryptedContinuityPeerKeyStore(
      cipher: const AndroidKeyStoreContinuitySecretCipher());
  if (!await bootstrap.exists()) {
    runApp(const MaterialApp(
        home: Scaffold(body: Center(child: Text('Lumo · 跨设备恢复检查')))));
    final saved = store.currentSession;
    final valid = saved != null &&
        saved.title == '本周待办 · 接续' &&
        saved.messages.length == 4 &&
        saved.permissionMode == 'readonly' &&
        saved.preset == 'chat' &&
        saved.messages.last.id == 'answer' &&
        saved.messages.every((m) => m.toolCall == null && m.images.isEmpty);
    log('cold_restart_valid=$valid');
    await _clearTest(prefs);
    if (await handback.exists()) await handback.delete();
    return;
  }
  final config = jsonDecode(await bootstrap.readAsString());
  await bootstrap.delete();
  final local = await ContinuityDeviceIdentityStore().currentDeviceId();
  final source = config['source'] as String;
  final ok = await peers.trustPeerKey(
      peerDeviceId: source,
      sharedKey: base64Url.decode(config['key'] as String),
      userConfirmedPairing: true);
  if (!ok) throw StateError('QA key storage');
  final pcPort = config['pcPort'];
  if (pcPort is int && pcPort > 1023 && pcPort <= 65535) {
    try {
      await _sendToPc(store, peers, local, source, pcPort, handback);
    } finally {
      await _clearTest(prefs);
    }
    return;
  }
  final usb = config['usbControl'] == true;
  log('transport=${usb ? "USB_CONTROL" : "WIFI"}');
  final lan = ContinuityLan(
      localId: local,
      peerId: source,
      peers: peers,
      discovery: _FixtureDiscovery(handback, local, usb));
  store.onboardingDone = true;
  store.askPermissionsOnLaunch = false;
  final navigator = GlobalKey<NavigatorState>();
  runApp(MaterialApp(
    navigatorKey: navigator,
    theme: buildAppTheme(Brightness.light),
    debugShowCheckedModeBanner: false,
    home: AnimatedBuilder(
        animation: store,
        builder: (_, __) {
          final session = store.currentSession!;
          if (session.title != '本周待办 · 接续') {
            return const Scaffold(body: Center(child: Text('Lumo · 合成接续验收')));
          }
          return ChatPage(
              key: ValueKey(session.id), store: store, session: session);
        }),
  ));
  await WidgetsBinding.instance.endOfFrame;
  final nav = navigator.currentState!;
  final incoming = await runNearbyTransfer<ContinuityImport>(
    nav.overlay!.context,
    lan: lan,
    receiving: true,
    start: () async {
      try {
        return await lan.receive();
      } catch (error, stack) {
        final line = RegExp(r'continuity_lan\.dart:(\d+)')
            .firstMatch(stack.toString())
            ?.group(1);
        log('receiver_failed type=${error.runtimeType} line=$line');
        rethrow;
      }
    },
  );
  if (await handback.exists()) await handback.delete();
  if (incoming == null) {
    log('preview_not_received');
    return;
  }
  log('preview_authenticated=true count=' +
      incoming.bundle.messages.length.toString());
  await nav.push(MaterialPageRoute(
      builder: (_) =>
          ContinuityCheckpointImportPage(store: store, received: incoming)));
  final saved = store.currentSession!;
  log('copy_saved=' +
      (saved.permissionMode == 'readonly' && saved.messages.length == 4)
          .toString());
}
