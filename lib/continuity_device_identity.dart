import 'package:flutter/services.dart';

const _deviceIdPattern = r'^dev_[A-Za-z0-9_-]{32}$';

/// Stable, opaque app identity for continuity handshakes. It is not a secret
/// and does not authenticate the device by itself; pairwise keys do that.
/// Android stores it under noBackupFilesDir so device restore cannot clone it.
class ContinuityDeviceIdentityStore {
  final MethodChannel channel;
  Future<String>? _identityFuture;

  ContinuityDeviceIdentityStore({MethodChannel? channel})
      : channel =
            channel ?? const MethodChannel('pocket_agent/continuity_identity');

  /// Creates the identity on first use and persists it before returning it.
  /// A malformed native value fails closed.
  Future<String> currentDeviceId() =>
      _identityFuture ??= _loadOrCreateIdentity();

  Future<String> _loadOrCreateIdentity() async {
    final value = await channel.invokeMethod<String>('currentDeviceId');
    if (value == null || !RegExp(_deviceIdPattern).hasMatch(value)) {
      throw const FormatException('Native continuity device ID is invalid.');
    }
    return value;
  }
}
