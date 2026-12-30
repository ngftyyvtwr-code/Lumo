import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../continuity_device_identity.dart';
import '../continuity_import.dart';
import '../continuity_lan.dart';
import '../continuity_pairing.dart';
import '../continuity_pairing_replay_guard.dart';
import '../continuity_peer_store.dart';
import '../store.dart';
import 'continuity_checkpoint_import_page.dart';
import 'continuity_transfer_dialog.dart';

enum _PairingStep {
  ready,
  showInvite,
  confirmInvite,
  showResponse,
  confirmResponse,
  showFinish,
  confirmFinish,
  showReceipt,
  done,
}

/// Local QR pairing. The user compares the same short code on both devices
/// before each device trusts the peer. Pairing material never leaves the QR
/// path and is not written to logs or chat history.
class ContinuityPairingPage extends StatefulWidget {
  final AppStore? store;

  const ContinuityPairingPage({super.key, this.store});

  @override
  State<ContinuityPairingPage> createState() => _ContinuityPairingPageState();
}

class _ContinuityPairingPageState extends State<ContinuityPairingPage> {
  final _identity = ContinuityDeviceIdentityStore();
  final _peerStore = EncryptedContinuityPeerKeyStore(
    cipher: const AndroidKeyStoreContinuitySecretCipher(),
  );
  final _pairingReplayGuard = PersistentContinuityPairingReplayGuard();

  _PairingStep _step = _PairingStep.ready;
  String? _deviceId;
  List<String> _trustedPeers = const [];
  ContinuityPairingInvite? _localInvite;
  ContinuityPairingInvite? _remoteInvite;
  ContinuityPairingResponse? _localResponse;
  ContinuityPairingResponse? _remoteResponse;
  ContinuityPairingProof? _finishProof;
  String? _qrPayload;
  String? _confirmationCode;
  String? _error;
  bool _loading = true;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final id = await _identity.currentDeviceId();
      final peers = await _peerStore.trustedPeerIds();
      if (!mounted) return;
      setState(() {
        _deviceId = id;
        _trustedPeers = peers;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '无法读取本机安全设备标识，请稍后重试。';
      });
    }
  }

  Future<void> _createInvite() async {
    final id = _deviceId;
    if (id == null) return;
    try {
      final invite = ContinuityPairingInvite.create(sourceDeviceId: id);
      setState(() {
        _localInvite = invite;
        _remoteInvite = null;
        _localResponse = null;
        _remoteResponse = null;
        _finishProof = null;
        _qrPayload = invite.encode();
        _confirmationCode = null;
        _error = null;
        _step = _PairingStep.showInvite;
      });
    } catch (_) {
      _fail('生成临时配对码失败，请重试。');
    }
  }

  Future<void> _scanInvite() async {
    final raw = await _scanCode();
    if (raw == null) return;
    try {
      final invite = ContinuityPairingInvite.decode(raw);
      if (!invite.isLiveAt(DateTime.now())) {
        throw StateError('expired');
      }
      if (invite.sourceDeviceId == _deviceId) {
        throw StateError('same device');
      }
      final code = invite.confirmationCode(_deviceId!);
      setState(() {
        _remoteInvite = invite;
        _localResponse = null;
        _confirmationCode = code;
        _qrPayload = null;
        _error = null;
        _step = _PairingStep.confirmInvite;
      });
    } catch (_) {
      _fail('配对码无效或已过期。请让另一台设备重新生成配对码。');
    }
  }

  Future<void> _confirmInvite() async {
    final invite = _remoteInvite;
    final id = _deviceId;
    if (invite == null || id == null) return;
    setState(() => _working = true);
    try {
      final consumed = await _pairingReplayGuard.consumeIfNew(
        invite.inviteId,
        invite.expiresAtMs,
      );
      if (!consumed) {
        _fail('这张配对码已用过或已过期，请让发起设备重新生成。');
        return;
      }
      final response = ContinuityPairingResponse.create(
        invite: invite,
        targetDeviceId: id,
        userConfirmedCode: true,
      );
      setState(() {
        _localResponse = response;
        _qrPayload = response.encode();
        _step = _PairingStep.showResponse;
        _error = null;
      });
    } catch (_) {
      _fail('配对码已失效，请重新开始。');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _scanResponse() async {
    final invite = _localInvite;
    if (invite == null) return;
    final raw = await _scanCode();
    if (raw == null) return;
    try {
      final response = ContinuityPairingResponse.decode(raw);
      if (!response.verifies(invite, DateTime.now())) {
        throw StateError('invalid response');
      }
      setState(() {
        _remoteResponse = response;
        _confirmationCode = invite.confirmationCode(response.targetDeviceId);
        _qrPayload = null;
        _error = null;
        _step = _PairingStep.confirmResponse;
      });
    } catch (_) {
      _fail('配对回应无效或已过期。请重新扫描当前这台设备的回应码。');
    }
  }

  Future<void> _confirmResponse() async {
    final invite = _localInvite;
    final response = _remoteResponse;
    if (invite == null || response == null) return;
    try {
      final finish = ContinuityPairingProof.create(
        invite: invite,
        response: response,
        kind: 'finish',
        userConfirmedCode: true,
      );
      setState(() {
        _qrPayload = finish.encode();
        _step = _PairingStep.showFinish;
        _error = null;
      });
    } catch (_) {
      _fail('回应码已失效，请重新开始配对。');
    }
  }

  Future<void> _scanFinish() async {
    final invite = _remoteInvite;
    final response = _localResponse;
    if (invite == null || response == null) return;
    final raw = await _scanCode();
    if (raw == null) return;
    try {
      final proof = ContinuityPairingProof.decode(raw);
      if (!proof.verifies(
        invite,
        response,
        DateTime.now(),
        expectedKind: 'finish',
      )) {
        throw StateError('invalid finish');
      }
      setState(() {
        _finishProof = proof;
        _confirmationCode = invite.confirmationCode(response.targetDeviceId);
        _qrPayload = null;
        _error = null;
        _step = _PairingStep.confirmFinish;
      });
    } catch (_) {
      _fail('最终确认码无效或已过期。');
    }
  }

  Future<void> _confirmFinish() async {
    final invite = _remoteInvite;
    final response = _localResponse;
    final finish = _finishProof;
    if (invite == null || response == null || finish == null) return;
    if (!finish.verifies(
      invite,
      response,
      DateTime.now(),
      expectedKind: 'finish',
    )) {
      _fail('配对流程已过期，请重新开始。');
      return;
    }
    setState(() => _working = true);
    try {
      final trusted = await _peerStore.trustPeerKey(
        peerDeviceId: invite.sourceDeviceId,
        sharedKey: invite.sharedKey,
        userConfirmedPairing: true,
      );
      if (!trusted) throw StateError('secure store unavailable');
      final receipt = ContinuityPairingProof.create(
        invite: invite,
        response: response,
        kind: 'receipt',
        userConfirmedCode: true,
      );
      final peers = await _peerStore.trustedPeerIds();
      if (!mounted) return;
      setState(() {
        _trustedPeers = peers;
        _qrPayload = receipt.encode();
        _step = _PairingStep.showReceipt;
        _error = null;
      });
    } catch (_) {
      _fail('无法安全保存配对密钥，请确认系统安全存储可用后重试。');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _scanReceipt() async {
    final invite = _localInvite;
    final response = _remoteResponse;
    if (invite == null || response == null) return;
    final raw = await _scanCode();
    if (raw == null) return;
    try {
      final receipt = ContinuityPairingProof.decode(raw);
      if (!receipt.verifies(
        invite,
        response,
        DateTime.now(),
        expectedKind: 'receipt',
      )) {
        throw StateError('invalid receipt');
      }
      setState(() => _working = true);
      final trusted = await _peerStore.trustPeerKey(
        peerDeviceId: response.targetDeviceId,
        sharedKey: invite.sharedKey,
        userConfirmedPairing: true,
      );
      if (!trusted) throw StateError('secure store unavailable');
      final peers = await _peerStore.trustedPeerIds();
      if (!mounted) return;
      setState(() {
        _trustedPeers = peers;
        _qrPayload = null;
        _step = _PairingStep.done;
        _error = null;
      });
    } catch (_) {
      _fail('设备确认码无效或已过期。');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<String?> _scanCode() async {
    setState(() => _error = null);
    try {
      return await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const _ContinuityQrScannerPage()),
      );
    } catch (_) {
      _fail('无法打开相机，请检查 Lumo 的相机权限。');
      return null;
    }
  }

  Future<void> _revoke(String peerId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除此设备？'),
        content: const Text('移除后，这台设备将不能再验证跨设备接续请求。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final removed = await _peerStore.revokePeer(peerId);
    final peers = await _peerStore.trustedPeerIds();
    if (!mounted) return;
    setState(() {
      _trustedPeers = peers;
      _error = removed ? null : '移除设备失败，请重试。';
    });
  }

  void _reset() {
    setState(() {
      _step = _PairingStep.ready;
      _localInvite = null;
      _remoteInvite = null;
      _localResponse = null;
      _remoteResponse = null;
      _finishProof = null;
      _qrPayload = null;
      _confirmationCode = null;
      _error = null;
      _working = false;
    });
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _working = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('跨设备接续'),
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                if (_error != null) ...[
                  Card(
                    color: theme.colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                _buildStep(context),
                if (_step == _PairingStep.ready ||
                    _step == _PairingStep.done) ...[
                  const SizedBox(height: 20),
                  _trustedPeerList(context),
                ],
              ],
            ),
    );
  }

  Widget _buildStep(BuildContext context) {
    switch (_step) {
      case _PairingStep.ready:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _PairingIntro(),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _createInvite,
              icon: const Icon(Icons.qr_code_2),
              label: const Text('在这台设备显示配对码'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _scanInvite,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('扫描另一台设备的配对码'),
            ),
            if (widget.store != null) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ContinuityCheckpointImportPage(
                      store: widget.store!,
                    ),
                  ),
                ),
                icon: const Icon(Icons.move_to_inbox_outlined),
                label: const Text('导入加密检查点'),
              ),
            ],
          ],
        );
      case _PairingStep.showInvite:
        return _qrCard(
          context,
          title: '让另一台设备扫描',
          detail: '此码包含 5 分钟有效的一次性配对密钥。只在两台可信设备之间扫描，不要截图或转发。',
          actions: [
            OutlinedButton.icon(
              onPressed: _scanResponse,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('扫描回应码'),
            ),
            TextButton(onPressed: _reset, child: const Text('取消配对')),
          ],
        );
      case _PairingStep.confirmInvite:
        return _confirmationCard(
          context,
          title: '核对配对码',
          detail: '请与发起设备逐位核对。两边显示完全相同后再继续。',
          actionLabel: '代码一致，生成回应码',
          onConfirm: _confirmInvite,
          busy: _working,
        );
      case _PairingStep.showResponse:
        return _qrCard(
          context,
          title: '让发起设备扫描回应码',
          detail: '等待发起设备核对同一组数字并返回最终确认码。配对尚未完成。',
          actions: [
            OutlinedButton.icon(
              onPressed: _scanFinish,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('扫描最终确认码'),
            ),
            TextButton(onPressed: _reset, child: const Text('取消配对')),
          ],
        );
      case _PairingStep.confirmResponse:
        return _confirmationCard(
          context,
          title: '在两台设备上核对',
          detail: '回应来自另一台设备。请确认对方也显示了相同数字，再继续。',
          actionLabel: '我已核对，继续配对',
          onConfirm: _confirmResponse,
        );
      case _PairingStep.showFinish:
        return _qrCard(
          context,
          title: '让另一台设备扫描最终确认码',
          detail: '另一台设备确认后会返回确认回执。收到回执前，本机不会把对方加入可信设备。',
          actions: [
            OutlinedButton.icon(
              onPressed: _scanReceipt,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('扫描确认回执'),
            ),
            TextButton(onPressed: _reset, child: const Text('取消配对')),
          ],
        );
      case _PairingStep.confirmFinish:
        return _confirmationCard(
          context,
          title: '完成设备核对',
          detail: '请再次确认两台设备上的数字一致。确认后会保存对方设备密钥，并显示确认回执。',
          actionLabel: '代码一致，完成本机确认',
          onConfirm: _confirmFinish,
          busy: _working,
        );
      case _PairingStep.showReceipt:
        return _qrCard(
          context,
          title: '让发起设备扫描确认回执',
          detail: '本机已加密保存发起设备密钥。发起设备扫描回执后，双方配对完成。',
          actions: [
            FilledButton(onPressed: _reset, child: const Text('完成')),
          ],
        );
      case _PairingStep.done:
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.verified_user_outlined, size: 32),
                const SizedBox(height: 10),
                Text('配对已完成', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                const Text('双方已核对配对码，密钥已加密保存在本机。'),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _reset,
                  child: const Text('返回设备列表'),
                ),
              ],
            ),
          ),
        );
    }
  }

  Widget _qrCard(
    BuildContext context, {
    required String title,
    required String detail,
    required List<Widget> actions,
  }) {
    final payload = _qrPayload;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(detail, style: Theme.of(context).textTheme.bodySmall),
            if (payload != null) ...[
              const SizedBox(height: 14),
              Center(
                child: QrImageView(
                  data: payload,
                  version: QrVersions.auto,
                  size: 244,
                  backgroundColor: Colors.white,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                ),
              ),
            ],
            const SizedBox(height: 12),
            ...actions.map((action) => Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: action,
                )),
          ],
        ),
      ),
    );
  }

  Widget _confirmationCard(
    BuildContext context, {
    required String title,
    required String detail,
    required String actionLabel,
    required VoidCallback onConfirm,
    bool busy = false,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(detail, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 20),
            Center(
              child: Text(
                _confirmationCode ?? '------',
                style: const TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: busy ? null : onConfirm,
              child: busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(actionLabel),
            ),
            TextButton(onPressed: _reset, child: const Text('取消配对')),
          ],
        ),
      ),
    );
  }

  Future<void> _receive(String peer) async {
    final local = _deviceId;
    final store = widget.store;
    if (local == null || store == null) return;
    final lan = ContinuityLan(localId: local, peerId: peer, peers: _peerStore);
    var manual = false;
    final preview = await runNearbyTransfer<ContinuityImport>(
      context,
      lan: lan,
      receiving: true,
      start: lan.receive,
      onManual: () => manual = true,
    );
    if (!mounted ||
        (preview == null && !manual) ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
      return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ContinuityCheckpointImportPage(
          store: store, received: preview, expectedPeer: peer),
    ));
  }

  Widget _trustedPeerList(BuildContext context) {
    return Card(
      child: Column(
        children: [
          const ListTile(
            leading: Icon(Icons.devices_other),
            title: Text('可信设备'),
            subtitle: Text('跨设备请求只接受已配对设备的签名'),
          ),
          if (_trustedPeers.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('还没有配对设备。'),
              ),
            )
          else
            for (final peer in _trustedPeers
                .where((id) => id.length == 36 && id.startsWith('dev_')))
              ListTile(
                dense: true,
                leading: const Icon(Icons.phone_android),
                title: Text('Lumo 设备 ${peer.substring(peer.length - 6)}'),
                subtitle: widget.store == null || peer.length != 36
                    ? const Text('密钥已加密保存在本机')
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => _receive(peer),
                          icon: const Icon(Icons.wifi, size: 16),
                          label: const Text('接收检查点'),
                        ),
                      ),
                trailing: IconButton(
                  tooltip: '移除此设备',
                  onPressed: () => _revoke(peer),
                  icon: const Icon(Icons.link_off),
                ),
              ),
        ],
      ),
    );
  }
}

class _PairingIntro extends StatelessWidget {
  const _PairingIntro();

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('用两台设备上的短码完成配对',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              '配对使用相机扫描临时二维码，并要求两边逐位核对 6 位数字。密钥只用于本地配对流程，之后加密保存在 Android Keystore 保护的存储中。',
              style: style,
            ),
          ],
        ),
      ),
    );
  }
}

class _ContinuityQrScannerPage extends StatefulWidget {
  const _ContinuityQrScannerPage();

  @override
  State<_ContinuityQrScannerPage> createState() =>
      _ContinuityQrScannerPageState();
}

class _ContinuityQrScannerPageState extends State<_ContinuityQrScannerPage> {
  bool _returned = false;

  void _handleCapture(BarcodeCapture capture) {
    if (_returned) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value == null || value.isEmpty) continue;
      _returned = true;
      Navigator.of(context).pop(value);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('扫描 Lumo 配对码')),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(onDetect: _handleCapture),
          IgnorePointer(
            child: Center(
              child: Container(
                width: 252,
                height: 252,
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white, width: 3),
                  borderRadius: BorderRadius.circular(24),
                ),
              ),
            ),
          ),
          const Positioned(
            left: 24,
            right: 24,
            bottom: 34,
            child: Text(
              '将另一台设备上的 Lumo 二维码放入框内。扫描仅在本机完成。',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 14,
                shadows: [Shadow(blurRadius: 8, color: Colors.black)],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
