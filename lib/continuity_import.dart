import 'continuity_checkpoint_bundle.dart';
import 'continuity_protocol.dart';
import 'p2_capsule.dart';
import 'store.dart';

enum HandoffResult { saved, cancelled, invalid, alreadyUsed, writeFailed }

/// Preview never spends a transfer. Approval reopens exactly the reviewed
/// ciphertext under the latest trust lease, then reserves it before saving.
class ContinuityImport {
  final String _capsule;
  final ContinuityCheckpointBundle bundle;
  final ContinuityPeerKeyLeaseStore _peers;
  final P2CapsuleCipher _cipher;

  const ContinuityImport._(
      this._capsule, this.bundle, this._peers, this._cipher);

  static Future<ContinuityImport?> preview({
    required String capsule,
    required String localId,
    required String peerId,
    required ContinuityPeerKeyLeaseStore peers,
    required P2CapsuleCipher cipher,
  }) async {
    if (!capsule.startsWith(P2CapsuleCodec.format) ||
        capsule.length > P2CapsuleCodec.maxPlaintextBytes * 2) return null;
    return peers.withPeerKey(peerId, (key) async {
      final bundle = await ContinuityCheckpointBundleCodec.open(
        capsule: capsule,
        localDeviceId: localId,
        expectedPeerDeviceId: peerId,
        pairwiseKey: key,
        cipher: cipher,
      );
      return ContinuityImport._(capsule, bundle, peers, cipher);
    });
  }

  Future<HandoffResult> restore({
    required bool confirmed,
    required String localId,
    required AppStore store,
    required ContinuityReplayGuard replayGuard,
  }) async {
    if (!confirmed) return HandoffResult.cancelled;
    if (localId != bundle.targetDeviceId) return HandoffResult.invalid;
    final result = await _peers.withPeerKey(bundle.sourceDeviceId, (key) async {
      final checked = await ContinuityCheckpointBundleCodec.open(
        capsule: _capsule,
        localDeviceId: localId,
        expectedPeerDeviceId: bundle.sourceDeviceId,
        pairwiseKey: key,
        cipher: _cipher,
      );
      final offer = checked.offer;
      if (offer.transferId != bundle.offer.transferId)
        return HandoffResult.invalid;
      if (!await replayGuard.consumeIfNew(
          offer.transferId, offer.expiresAtMs)) {
        return HandoffResult.alreadyUsed;
      }
      try {
        await store.addHandoffCopy(checked.title, checked.messages);
        return HandoffResult.saved;
      } catch (_) {
        return HandoffResult.writeFailed;
      }
    });
    return result ?? HandoffResult.invalid;
  }
}
