import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/models/client_certificate.dart';
import 'package:hermes_android/core/models/connection.dart';
import 'package:hermes_android/core/services/config_backup.dart';

ConfigBackup buildBackup() => ConfigBackup(
  createdAt: DateTime.utc(2026, 12, 13, 9, 30),
  appVersion: '1.4.0+42',
  connections: [
    SavedConnection(
      id: 'c1',
      label: 'Miniserver',
      host: 'miniserver.ts.net',
      port: 8642,
      apiKey: 'secret-key',
      useHttps: true,
      dashboardUsername: 'jon',
      dashboardPassword: 'hunter2',
    ),
  ],
  preferences: const {'theme_mode': 'dark', 'compact': true, 'text_scale': 1.2},
);

/// A real v1 envelope (PBKDF2-HMAC-SHA256, 1000 iterations) produced by the
/// pre-Argon2 codec with passphrase 'fixture-passphrase'. It locks the read
/// path for backups users already have on disk.
const String _v1Fixture =
    '{"format":"hermes-android-config-encrypted","version":1,'
    '"kdf":{"algorithm":"pbkdf2-hmac-sha256","iterations":1000,'
    '"salt":"jB5XxmG00Wf8DaptOosXcg=="},'
    '"cipher":{"algorithm":"aes-256-gcm","nonce":"/t84Q7WNyeOw/Hjh",'
    '"ciphertext":"GbvNMkeLxZtxV1ekgZszKl9JJQoTb9y449tlYZIB5pC3t25q7rqg/4BsJoUIzOhbNVEL5xyHijz+Coltvn/8l1XVCT/9Yzs3Q7yHl1Ish1rtVu3nuoDBbILj+oQR/QvTeYjuRq+5ozaljIKd+N4kFZjy8G09Z2SlM19lzdkfhlHC+ThKYX2PE4VKzXR6hj6f5iNapncWaMFrolS0JkxWT8DCqgpV/2JANbOx0JrzSSZbjPuuQZGy+Pq/7mCB60rNNS/j9jRfiweaBZPzrfSm0QAWN6v+au4bdRbY+OcxQUWq3H72Chg1rgqRcmZBim7MES3dsXwpfCgEo0XExexurM3VsH3NQjVEaZoyjNLCvnEcJdtwS8jgosDRy2+nzLV6V2rZMhRPSBgkeNRPSXJnkrOsrV93sZD5OkgtmhTZ9iGBNOS+HBTWwLJiW+ESaG65v6qC7QS4RmyaviGPaU69H7MREgsseoksZGl/RBTt3x/GYzz2+DMVKwGCwcCQBZglbAvHCJEu/ilfb1bLWcaFYSDMlRgmjE3mPFF0b3aJ4duwDSucB3/f7FIGJUPXvsorkBcc8sWSDEZVFtEH85SuUXQl",'
    '"mac":"o/Cw2QC77MMKjD3jiInwGw=="}}';

Map<String, dynamic> _envelopeOf(String armored) =>
    jsonDecode(armored) as Map<String, dynamic>;

/// Derives at the old OWASP-baseline cost so the suite stays fast; the
/// envelope format, AAD binding and read path are identical to the default
/// RFC high-memory profile.
Future<String> encryptCheap(
  ConfigBackup backup, {
  required String passphrase,
}) => ConfigBackupCodec.encrypt(
  backup,
  passphrase: passphrase,
  argon2MemoryKiB: 262144,
  argon2Iterations: 2,
  argon2Parallelism: 1,
);

String _retampered(
  String armored,
  Map<String, dynamic> Function(Map<String, dynamic>) edit,
) {
  final envelope = edit(jsonDecode(armored) as Map<String, dynamic>);
  return jsonEncode(envelope);
}

void main() {
  group('ConfigBackup JSON', () {
    test('round-trips connections and typed preferences', () {
      final backup = buildBackup();
      final restored = ConfigBackup.fromJson(backup.toJson());

      expect(restored.appVersion, '1.4.0+42');
      expect(restored.createdAt, backup.createdAt);
      expect(restored.connections.single.host, 'miniserver.ts.net');
      expect(restored.connections.single.apiKey, 'secret-key');
      expect(restored.connections.single.dashboardPassword, 'hunter2');
      expect(restored.preferences['theme_mode'], 'dark');
      expect(restored.preferences['compact'], true);
      expect(restored.preferences['text_scale'], 1.2);
    });

    test('rejects a foreign format marker', () {
      expect(
        () => ConfigBackup.fromJson({'format': 'other'}),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('restores mTLS PEM contents and fails closed when one is missing', () {
      final backup = ConfigBackup(
        createdAt: DateTime.utc(2026, 12, 13),
        appVersion: '1.4.0+42',
        connections: [
          SavedConnection(
            id: 'c1',
            label: 'mTLS',
            host: 'mtls.example',
            port: 8642,
            apiKey: 'k',
            clientCertificate: const ClientCertificateConfig(
              label: 'mTLS',
              certificatePemPath: '/data/cert.pem',
              privateKeyPemPath: '/data/key.pem',
              privateKeyPassword: 'key-pass',
            ),
          ),
        ],
        preferences: const {},
        clientCertificates: const {
          'c1': ClientCertificateBackup(
            label: 'mTLS',
            certificatePem: 'CERT-PEM',
            privateKeyPem: 'KEY-PEM',
            password: 'key-pass',
          ),
        },
      );

      final restored = ConfigBackup.fromJson(backup.toJson());
      expect(restored.clientCertificates['c1']?.certificatePem, 'CERT-PEM');
      expect(restored.clientCertificates['c1']?.privateKeyPem, 'KEY-PEM');
      expect(restored.clientCertificates['c1']?.password, 'key-pass');

      final json = backup.toJson();
      (json['client_certificates'] as Map).remove('c1');
      expect(
        () => ConfigBackup.fromJson(json),
        throwsA(
          isA<ConfigBackupException>().having(
            (e) => e.message,
            'message',
            contains('client certificate'),
          ),
        ),
      );
    });
  });

  group('ConfigBackupCodec v2 (Argon2id)', () {
    test(
      'round-trips through the armored envelope at the default profile',
      () async {
        final armored = await ConfigBackupCodec.encrypt(
          buildBackup(),
          passphrase: 'correct horse battery staple',
        );
        final restored = await ConfigBackupCodec.decrypt(
          armored,
          passphrase: 'correct horse battery staple',
        );

        expect(restored.connections.single.host, 'miniserver.ts.net');
        expect(restored.preferences['theme_mode'], 'dark');
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('writes the RFC 9106 high-memory profile by default', () async {
      final armored = await ConfigBackupCodec.encrypt(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      final envelope = _envelopeOf(armored);

      expect(envelope['format'], 'hermes-android-config-encrypted');
      expect(envelope['version'], 2);
      final kdf = envelope['kdf'] as Map<String, dynamic>;
      expect(kdf['algorithm'], 'argon2id');
      // RFC 9106 section 5 first recommended profile, trimmed from the
      // RFC's 2 GiB to 1 GiB so phones can afford the derivation.
      expect(kdf['memory_kib'], 1024 * 1024);
      expect(kdf['iterations'], 1);
      expect(kdf['parallelism'], 4);
      expect(
        kdf['memory_kib'],
        ConfigBackupCodec.defaultArgon2MemoryKiB,
        reason: 'new exports must meet the RFC high-memory floor',
      );
      expect(kdf['salt'], isNotEmpty);
      final cipher = envelope['cipher'] as Map<String, dynamic>;
      expect(cipher['algorithm'], 'aes-256-gcm');
      expect(cipher['nonce'], isNotEmpty);
      expect(cipher['ciphertext'], isNotEmpty);
      expect(cipher['mac'], isNotEmpty);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('rejects the wrong passphrase', () async {
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      expect(
        () => ConfigBackupCodec.decrypt(armored, passphrase: 'wrong horse'),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('rejects tampered ciphertext', () async {
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      final envelope = _envelopeOf(armored);
      final cipher = envelope['cipher'] as Map<String, dynamic>;
      final bytes = base64Decode(cipher['ciphertext'] as String);
      bytes[0] ^= 0x01;
      cipher['ciphertext'] = base64Encode(bytes);

      expect(
        () => ConfigBackupCodec.decrypt(
          jsonEncode(envelope),
          passphrase: 'correct horse battery staple',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('rejects tampered KDF parameters (header is authenticated)', () async {
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      // Cost-lowering the KDF after the fact must not silently verify. The
      // read floor rejects this file first; the header being bound into the
      // GCM tag as AAD is the second, independent line of defence.
      final weakened = _retampered(armored, (envelope) {
        (envelope['kdf'] as Map<String, dynamic>)['memory_kib'] = 1024;
        return envelope;
      });

      expect(
        () => ConfigBackupCodec.decrypt(
          weakened,
          passphrase: 'correct horse battery staple',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    // The memory and iteration floors guard one condition together, so each
    // gets its own file: weakening only one guard must go red on its own
    // test, not hide behind the sibling. And each pins the floor's distinct
    // 'damaged' message — a deleted floor check must not survive by falling
    // through to the generic MAC error (different derived key).
    Future<void> expectFloorRejection(Map<String, Object?> weaken) async {
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      final cheap = _retampered(armored, (envelope) {
        (envelope['kdf'] as Map<String, dynamic>).addAll(weaken);
        return envelope;
      });
      await expectLater(
        ConfigBackupCodec.decrypt(
          cheap,
          passphrase: 'correct horse battery staple',
        ),
        throwsA(
          isA<ConfigBackupException>().having(
            (e) => e.message,
            'message',
            contains('damaged'),
          ),
        ),
      );
    }

    test('rejects a v2 file below the 256 MiB read floor', () async {
      await expectFloorRejection({'memory_kib': 64});
      await expectFloorRejection({'memory_kib': 262143});
    });

    test(
      'rejects a v2 file with one pass below the high-memory profile',
      () async {
        await expectFloorRejection({'iterations': 1});
      },
    );

    test('rejects a v2 file with a too-short salt as a backup error', () async {
      // serverpod_argon2 requires salt >= 8 bytes and throws RangeError
      // natively; the codec contract is that every failure surfaces as
      // ConfigBackupException, so the derive must sit inside the guard.
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      final shortSalt = _retampered(armored, (envelope) {
        (envelope['kdf'] as Map<String, dynamic>)['salt'] = base64Encode(
          const <int>[1, 2, 3, 4],
        );
        return envelope;
      });
      await expectLater(
        ConfigBackupCodec.decrypt(
          shortSalt,
          passphrase: 'correct horse battery staple',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('rejects an unknown KDF algorithm', () async {
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      final swapped = _retampered(armored, (envelope) {
        (envelope['kdf'] as Map<String, dynamic>)['algorithm'] = 'md5';
        return envelope;
      });

      expect(
        () => ConfigBackupCodec.decrypt(
          swapped,
          passphrase: 'correct horse battery staple',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('refuses a newer envelope version', () async {
      final armored = await encryptCheap(
        buildBackup(),
        passphrase: 'correct horse battery staple',
      );
      final future = _retampered(armored, (envelope) {
        envelope['version'] = ConfigBackupCodec.envelopeVersion + 1;
        return envelope;
      });

      expect(
        () => ConfigBackupCodec.decrypt(
          future,
          passphrase: 'correct horse battery staple',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('rejects a non-JSON file', () {
      expect(
        () => ConfigBackupCodec.decrypt(
          'not json at all',
          passphrase: 'correct horse battery staple',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });
  });

  group('ConfigBackupCodec v1 compatibility', () {
    test('decrypts a real PBKDF2 v1 envelope', () async {
      final restored = await ConfigBackupCodec.decrypt(
        _v1Fixture,
        passphrase: 'fixture-passphrase',
        minimumPbkdf2Iterations: 1,
      );
      expect(restored.connections.single.host, 'example.invalid');
      expect(restored.connections.single.apiKey, 'sekrit');
    });

    test('rejects the wrong passphrase on a v1 envelope', () {
      expect(
        () => ConfigBackupCodec.decrypt(
          _v1Fixture,
          passphrase: 'nope',
          minimumPbkdf2Iterations: 1,
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });

    test('refuses a v1 file below the PBKDF2 iteration floor', () async {
      // The fixture was written with 1000 iterations; production must not
      // accept a hand-crafted weak file at the default floor.
      expect(
        () => ConfigBackupCodec.decrypt(
          _v1Fixture,
          passphrase: 'fixture-passphrase',
        ),
        throwsA(isA<ConfigBackupException>()),
      );
    });
  });

  group('PassphrasePolicy', () {
    test('accepts four words', () {
      expect(
        PassphrasePolicy.weaknessOf('correct horse battery staple'),
        isNull,
      );
      expect(PassphrasePolicy.weaknessOf('four good words here'), isNull);
    });

    test('accepts 16 or more characters even as a single token', () {
      expect(PassphrasePolicy.weaknessOf('Xk9\$mP2qL8nR4vT7'), isNull);
    });

    test('the passphrase examples shown in the UI pass the policy', () {
      expect(
        PassphrasePolicy.weaknessOf('violet glacier monkey thunder'),
        isNull,
      );
      expect(PassphrasePolicy.weaknessOf('Qz7!mR2#xK9@pL4&'), isNull);
    });

    test('flags fewer than four words under 16 characters', () {
      expect(
        PassphrasePolicy.weaknessOf('Tr0ub4dor&3'),
        PassphraseWeakness.weakStructure,
      );
      expect(
        PassphrasePolicy.weaknessOf('short'),
        PassphraseWeakness.weakStructure,
      );
      expect(
        PassphrasePolicy.weaknessOf('Xk9\$mP2qL8nR4vT'),
        PassphraseWeakness.weakStructure,
      );
      expect(
        PassphrasePolicy.weaknessOf('three good word'),
        PassphraseWeakness.weakStructure,
      );
    });

    test('flags four filler tokens that are not words', () {
      expect(
        PassphrasePolicy.weaknessOf('a b c d'),
        PassphraseWeakness.weakStructure,
      );
    });

    test('flags leading or trailing whitespace', () {
      // Whitespace padding must not smuggle a denylisted or short
      // passphrase past the policy, and an edge-whitespace key silently
      // becomes part of the derivation — the user who pastes it without
      // the invisible character can never decrypt their own backup.
      expect(
        PassphrasePolicy.weaknessOf('password123   '),
        PassphraseWeakness.weakStructure,
      );
      expect(
        PassphrasePolicy.weaknessOf('  Xk9\$mP2qL8nR4vT7'),
        PassphraseWeakness.weakStructure,
      );
      expect(
        PassphrasePolicy.weaknessOf('        '),
        PassphraseWeakness.weakStructure,
      );
    });

    test('flags well-known passwords regardless of length', () {
      expect(
        PassphrasePolicy.weaknessOf('password123'),
        PassphraseWeakness.common,
      );
      expect(
        PassphrasePolicy.weaknessOf('Password123'),
        PassphraseWeakness.common,
      );
      expect(
        PassphrasePolicy.weaknessOf('12345678'),
        PassphraseWeakness.common,
      );
      expect(
        PassphrasePolicy.weaknessOf('letmein123'),
        PassphraseWeakness.common,
      );
    });

    test('flags single-character repeats', () {
      expect(
        PassphrasePolicy.weaknessOf('aaaaaaaa'),
        PassphraseWeakness.repeated,
      );
      expect(
        PassphrasePolicy.weaknessOf('aaaaaaaaaaaaaaaa'),
        PassphraseWeakness.repeated,
      );
    });

    test('accepts a passphrase at the maximum length', () {
      expect(PassphrasePolicy.weaknessOf('aX7q' * 256), isNull);
    });

    test('flags a passphrase over the maximum length', () {
      expect(
        PassphrasePolicy.weaknessOf('aX7q' * 256 + 'a'),
        PassphraseWeakness.tooLong,
      );
    });
  });
}
