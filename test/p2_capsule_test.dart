import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_agent/p2_capsule.dart';

class _TestCipher implements P2CapsuleCipher {
  @override
  Future<String> encrypt(String plaintext, String passphrase) async =>
      base64Url.encode(utf8.encode('$passphrase\u0000$plaintext'));

  @override
  Future<String> decrypt(String ciphertext, String passphrase) async {
    final decoded = utf8.decode(base64Url.decode(ciphertext));
    final prefix = '$passphrase\u0000';
    if (!decoded.startsWith(prefix)) throw StateError('bad passphrase');
    return decoded.substring(prefix.length);
  }
}

void main() {
  final cipher = _TestCipher();
  const password = 'synthetic-passphrase-42';

  test('029 encrypted versioned capsule round-trips without credentials',
      () async {
    final capsule = await P2CapsuleCodec.seal(
      state: {
        'plans': [
          {'title': 'QA plan', 'nextStep': 'review'}
        ],
        'settings': {'themeMode': 'dark'},
      },
      passphrase: password,
      cipher: cipher,
      createdAt: 7,
    );
    expect(capsule, startsWith(P2CapsuleCodec.format));
    expect(capsule, isNot(contains('QA plan')));
    expect(
        await P2CapsuleCodec.open(
          capsule: capsule,
          passphrase: password,
          cipher: cipher,
        ),
        {
          'plans': [
            {'title': 'QA plan', 'nextStep': 'review'}
          ],
          'settings': {'themeMode': 'dark'},
        });
  });

  test('029 rejects tampering, wrong passphrase and malformed capsule',
      () async {
    final capsule = await P2CapsuleCodec.seal(
      state: const {'plans': []},
      passphrase: password,
      cipher: cipher,
      createdAt: 7,
    );
    await expectLater(
      P2CapsuleCodec.open(
        capsule: '${capsule}x',
        passphrase: password,
        cipher: cipher,
      ),
      throwsFormatException,
    );
    await expectLater(
      P2CapsuleCodec.open(
        capsule: capsule,
        passphrase: 'another-synthetic-passphrase',
        cipher: cipher,
      ),
      throwsFormatException,
    );
  });

  test('029 refuses credential fields and weak passphrases', () async {
    await expectLater(
      P2CapsuleCodec.seal(
        state: const {
          'channels': [
            {'apiKey': 'do-not-export'}
          ]
        },
        passphrase: password,
        cipher: cipher,
      ),
      throwsArgumentError,
    );
    await expectLater(
      P2CapsuleCodec.seal(
        state: const {'plans': []},
        passphrase: 'weak',
        cipher: cipher,
      ),
      throwsArgumentError,
    );
  });

  test('029 catches nested camel-case credentials but allows token metrics',
      () async {
    for (final key in [
      'accessToken',
      'refresh_token',
      'oauthAccessToken',
      'clientSecret',
      'privateKey',
      'authorizationHeader',
    ]) {
      await expectLater(
        P2CapsuleCodec.seal(
          state: {
            'nested': {key: 'synthetic-secret'},
          },
          passphrase: password,
          cipher: cipher,
        ),
        throwsArgumentError,
        reason: 'credential key $key must not enter an export capsule',
      );
    }
    final capsule = await P2CapsuleCodec.seal(
      state: const {
        'metrics': {'tokenCount': 12}
      },
      passphrase: password,
      cipher: cipher,
      createdAt: 9,
    );
    expect(
      await P2CapsuleCodec.open(
        capsule: capsule,
        passphrase: password,
        cipher: cipher,
      ),
      const {
        'metrics': {'tokenCount': 12}
      },
    );
  });

  test('029 rejects excessively deep capsule state before JSON encoding',
      () async {
    Object? nested = 'leaf';
    for (var i = 0; i < 140; i++) {
      nested = {'child': nested};
    }
    await expectLater(
      P2CapsuleCodec.seal(
        state: {'nested': nested},
        passphrase: password,
        cipher: cipher,
      ),
      throwsArgumentError,
    );
  });
}
