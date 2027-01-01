import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:serverpod_argon2/serverpod_argon2.dart';

import '../l10n/service_strings.dart';
import '../models/connection.dart';
import 'gateway_headers.dart';

/// Raised for every backup failure. The message is intentionally generic and
/// never carries platform errors or secret material, so it can be surfaced
/// directly in the UI.
class ConfigBackupException implements Exception {
  final String message;

  const ConfigBackupException(this.message);

  @override
  String toString() => message;
}

/// A client identity carried inside an encrypted configuration backup.
///
/// The PEM contents live here (not in the connection metadata) so a backup can
/// restore mTLS on another device. This object is only ever serialized inside
/// [ConfigBackup], which [ConfigBackupCodec] encrypts.
class ClientCertificateBackup {
  final String label;
  final String certificatePem;
  final String privateKeyPem;

  /// Password for an encrypted PEM key, when the key itself is encrypted.
  final String? password;

  const ClientCertificateBackup({
    required this.label,
    required this.certificatePem,
    required this.privateKeyPem,
    this.password,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'label': label,
    'certificate_pem': certificatePem,
    'private_key_pem': privateKeyPem,
    if (password != null) 'private_key_password': password,
  };

  factory ClientCertificateBackup.fromJson(Map<String, dynamic> json) {
    final password = json['private_key_password'] as String?;
    return ClientCertificateBackup(
      label: json['label'] as String,
      certificatePem: json['certificate_pem'] as String,
      privateKeyPem: json['private_key_pem'] as String,
      password: password,
    );
  }
}

/// A complete, portable snapshot of what the user configured on this device:
/// every saved connection (including its secrets) plus the non-secret app
/// preferences.
///
/// This object is only ever written to disk through [ConfigBackupCodec], which
/// encrypts it. It must never be serialized to an unprotected file.
class ConfigBackup {
  static const String format = 'hermes-android-config';

  /// v2 adds optional mTLS client identities ([clientCertificates]).
  static const int currentVersion = 2;

  final DateTime createdAt;
  final String appVersion;
  final List<SavedConnection> connections;
  final Map<String, Object> preferences;

  /// Client certificate/key PEM contents keyed by connection id.
  final Map<String, ClientCertificateBackup> clientCertificates;

  ConfigBackup({
    required this.createdAt,
    required this.appVersion,
    required this.connections,
    required this.preferences,
    this.clientCertificates = const <String, ClientCertificateBackup>{},
  });

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'format': format,
      'version': currentVersion,
      'created_at': createdAt.toUtc().toIso8601String(),
      'app_version': appVersion,
      'connections': connections.map(_connectionToJson).toList(),
      if (clientCertificates.isNotEmpty)
        'client_certificates': clientCertificates.map(
          (id, certificate) => MapEntry(id, certificate.toJson()),
        ),
      'preferences': preferences.map(
        (key, value) => MapEntry(key, _preferenceToJson(value)),
      ),
    };
  }

  factory ConfigBackup.fromJson(Map<String, dynamic> json) {
    if (json['format'] != format) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_not_hermes_configuration_backup,
      );
    }
    final version = json['version'];
    // A newer version number alone must not refuse the restore: unknown
    // entries are skipped during parsing, so an older build restores
    // everything it understands from a newer file. A missing or non-positive
    // marker is damage, not a newer build, so it reads as an unreadable file.
    if (version is! int || version < 1) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }

    try {
      final rawConnections = json['connections'] as List<dynamic>;
      final rawPreferences =
          (json['preferences'] as Map<String, dynamic>?) ??
          const <String, dynamic>{};
      final rawCertificates =
          (json['client_certificates'] as Map<String, dynamic>?) ??
          const <String, dynamic>{};
      final certificates = rawCertificates.map(
        (id, value) => MapEntry(
          id,
          ClientCertificateBackup.fromJson(value as Map<String, dynamic>),
        ),
      );
      final connections = rawConnections
          .map((entry) => _connectionFromJson(entry as Map<String, dynamic>))
          .toList();
      // Explicitly reject an unreadable restoration instead of claiming a
      // complete restore that silently dropped mTLS.
      for (final entry in rawConnections) {
        final map = entry as Map<String, dynamic>;
        if (map['requires_client_certificate'] == true &&
            !certificates.containsKey(map['id'])) {
          throw ConfigBackupException(
            serviceStrings.rel_svc_backup_missing_client_certificate,
          );
        }
      }

      return ConfigBackup(
        createdAt:
            DateTime.tryParse(json['created_at'] as String? ?? '')?.toUtc() ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        appVersion: (json['app_version'] as String?) ?? 'unknown',
        connections: connections,
        clientCertificates: certificates,
        preferences: _preferencesFromJson(rawPreferences),
      );
    } on ConfigBackupException {
      rethrow;
    } catch (_) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }
  }

  static Map<String, dynamic> _connectionToJson(SavedConnection connection) {
    return <String, dynamic>{
      'id': connection.id,
      'label': connection.label,
      'host': connection.host,
      'port': connection.port,
      'api_key': connection.apiKey,
      'use_https': connection.useHttps,
      'gateway_prefix': connection.gatewayPrefix,
      'dashboard_prefix': connection.dashboardPrefix,
      'dashboard_proxied': connection.dashboardProxied,
      'desktop_gateway_url': connection.desktopGatewayUrl,
      'dashboard_port': connection.dashboardPortOverride,
      'dashboard_username': connection.dashboardUsername,
      'dashboard_password': connection.dashboardPassword,
      'gateway_profile': connection.gatewayProfile,
      if (connection.singleLogin) 'single_login': true,
      if (connection.signInMethod != null)
        'sign_in_method': connection.signInMethod,
      if (connection.deploymentToken != null &&
          connection.deploymentToken!.isNotEmpty)
        'deployment_token': connection.deploymentToken,
      if (connection.customHeaders.isNotEmpty)
        'custom_headers': connection.customHeaders,
      // Paths are device-specific and meaningless on the target device; the
      // PEM contents travel in `client_certificates`. The marker lets a
      // hand-edited file fail closed instead of silently dropping mTLS.
      if (connection.clientCertificate != null)
        'requires_client_certificate': true,
    };
  }

  static SavedConnection _connectionFromJson(Map<String, dynamic> map) {
    String? nonEmpty(Object? value) {
      final text = (value as String?)?.trim();
      return (text == null || text.isEmpty) ? null : text;
    }

    return SavedConnection(
      id: map['id'] as String,
      label: map['label'] as String,
      host: map['host'] as String,
      port: (map['port'] as int?) ?? 8642,
      apiKey: (map['api_key'] as String?) ?? '',
      useHttps: (map['use_https'] as bool?) ?? false,
      gatewayPrefix: nonEmpty(map['gateway_prefix']),
      dashboardPrefix: nonEmpty(map['dashboard_prefix']),
      dashboardProxied: (map['dashboard_proxied'] as bool?) ?? false,
      desktopGatewayUrl: nonEmpty(map['desktop_gateway_url']),
      dashboardPortOverride: map['dashboard_port'] as int?,
      dashboardUsername: nonEmpty(map['dashboard_username']),
      dashboardPassword: nonEmpty(map['dashboard_password']),
      gatewayProfile: nonEmpty(map['gateway_profile']),
      singleLogin: (map['single_login'] as bool?) ?? false,
      signInMethod: nonEmpty(map['sign_in_method']),
      deploymentToken: nonEmpty(map['deployment_token']),
      customHeaders: switch (map['custom_headers']) {
        final Map<dynamic, dynamic> raw => normalizeRemoteHeaders(
          Map<String, dynamic>.from(raw),
        ),
        _ => const <String, String>{},
      },
    );
  }

  /// Preferences are tagged with their runtime type. Without the tag a Dart
  /// `int` would come back as a `double` (or vice versa) after the JSON round
  /// trip and `SharedPreferences` would then reject the write.
  static Map<String, dynamic> _preferenceToJson(Object value) {
    if (value is bool) {
      return <String, dynamic>{'type': 'bool', 'value': value};
    }
    if (value is int) {
      return <String, dynamic>{'type': 'int', 'value': value};
    }
    if (value is double) {
      return <String, dynamic>{'type': 'double', 'value': value};
    }
    if (value is String) {
      return <String, dynamic>{'type': 'string', 'value': value};
    }
    if (value is List<String>) {
      return <String, dynamic>{'type': 'string_list', 'value': value};
    }
    throw ConfigBackupException(
      serviceStrings.rel_svc_backup_unsupported_preference_type,
    );
  }

  /// Parses preferences one by one: an entry with an unknown type tag or a
  /// mismatched value is dropped rather than fatal, so a backup written by a
  /// newer build still restores everything this one understands.
  static Map<String, Object> _preferencesFromJson(Map<String, dynamic> raw) {
    final parsed = <String, Object>{};
    raw.forEach((key, value) {
      if (value is! Map) return;
      final entry = _preferenceFromJson(Map<String, dynamic>.from(value));
      if (entry != null) parsed[key] = entry;
    });
    return parsed;
  }

  static Object? _preferenceFromJson(Map<String, dynamic> entry) {
    final type = entry['type'];
    final value = entry['value'];
    switch (type) {
      case 'bool':
        if (value is bool) return value;
        break;
      case 'int':
        if (value is int) return value;
        break;
      case 'double':
        if (value is num) return value.toDouble();
        break;
      case 'string':
        if (value is String) return value;
        break;
      case 'string_list':
        if (value is List && value.every((item) => item is String)) {
          return value.cast<String>();
        }
        break;
    }
    return null;
  }
}

/// Weakness verdicts for a user-chosen backup passphrase.
enum PassphraseWeakness { weakStructure, common, repeated, tooLong }

/// Minimal strength gate for backup passphrases.
///
/// The whole backup (API keys, dashboard passwords, mTLS key passwords) is
/// protected by this single passphrase, and an attacker holding the file can
/// crack it offline at leisure — so a short random token is not enough when
/// the guess is a well-known password. The accepted shapes are four words
/// (each three or more characters) or 16 or more characters — a structural
/// proxy for "four random words or 16 random characters" — plus a cheap
/// denylist, not a full entropy estimator. Passphrases longer than
/// [maximumCharacters] are refused outright.
class PassphrasePolicy {
  static const int minimumCharacters = 16;
  static const int minimumWords = 4;
  static const int minimumWordLength = 3;

  /// Upper bound on passphrase length. Argon2 accepts passphrases up to 2^32-1
  /// bytes, so without a cap a pasted megabyte of text would be fed to the KDF
  /// on every derive; 1024 characters is far past any realistic human-chosen
  /// passphrase while keeping the input cost bounded.
  static const int maximumCharacters = 1024;

  /// Well-known passwords of at least eight characters, lowercase.
  static const Set<String> _common = <String>{
    'password',
    'password1',
    'password12',
    'password123',
    'password1234',
    'password12345',
    'passw0rd',
    'p@ssw0rd',
    'p@ssword',
    'passwort',
    '12345678',
    '123456789',
    '1234567890',
    '00000000',
    '11111111',
    '1111111111',
    'abc12345',
    'abcd1234',
    'abcdefgh',
    'asdfghjk',
    'asdfghjkl',
    'zxcvbnm123',
    'qwerty123',
    'qwertyui',
    'qwertyuiop',
    '1q2w3e4r',
    '1q2w3e4r5t',
    '1qaz2wsx',
    'zaq12wsx',
    'zaq1xsw2',
    'iloveyou',
    'iloveyou1',
    'iloveyou123',
    'letmein1',
    'letmein123',
    'welcome1',
    'welcome123',
    'admin123',
    'administrator',
    'monkey123',
    'trustno1',
    'sunshine',
    'princess',
    'football',
    'baseball',
    'superman',
    'batman123',
    'dragon123',
    'master123',
    'scorpion',
    'jordan23',
    'whatever',
    'starwars',
    'computer',
    'internet',
    'changeme',
    'hello123',
    'test1234',
    'contrasena',
  };

  /// Returns the first weakness found, or null when the passphrase is fine.
  static PassphraseWeakness? weaknessOf(String passphrase) {
    if (passphrase.isEmpty) {
      return PassphraseWeakness.weakStructure;
    }
    if (passphrase != passphrase.trim()) {
      // Edge whitespace would both pad a denylisted or short passphrase
      // past the checks below and silently become part of the derived key.
      return PassphraseWeakness.weakStructure;
    }
    if (passphrase.length > maximumCharacters) {
      return PassphraseWeakness.tooLong;
    }
    if (_common.contains(passphrase.toLowerCase())) {
      return PassphraseWeakness.common;
    }
    final first = passphrase.codeUnits.first;
    if (passphrase.codeUnits.every((unit) => unit == first)) {
      return PassphraseWeakness.repeated;
    }
    if (passphrase.length >= minimumCharacters) {
      return null;
    }
    final words = passphrase.trim().split(RegExp(r'\s+'));
    if (words.length >= minimumWords &&
        words.every((word) => word.length >= minimumWordLength)) {
      return null;
    }
    return PassphraseWeakness.weakStructure;
  }
}

/// Encrypts and decrypts a [ConfigBackup] with a user-supplied passphrase.
///
/// The exported file holds API keys and dashboard passwords, so it is always
/// encrypted. New files (envelope v2) derive their key with Argon2id at the
/// RFC 9106 high-memory profile and bind the envelope header into the AES-256-GCM tag as
/// additional authenticated data, so tampering with the KDF parameters is
/// detected rather than silently weakening the file. Envelope v1 files
/// (PBKDF2-HMAC-SHA256, no AAD) keep importing so backups already on disk
/// remain restorable.
class ConfigBackupCodec {
  static const String envelopeFormat = 'hermes-android-config-encrypted';
  static const int envelopeVersion = 2;

  /// v1 read path: PBKDF2 files below this iteration count are refused —
  /// a hand-crafted weak file must not import silently.
  static const int minPbkdf2IterationsFloor = 100000;
  static const int _maxIterations = 2000000;

  /// v2 write parameters: Argon2id at the RFC 9106 section 5 first
  /// recommended (high-memory) profile — t=1, p=4 — trimmed from the RFC's
  /// 2 GiB to 1 GiB so phones can afford the derivation.
  static const int defaultArgon2MemoryKiB = 1024 * 1024;
  static const int defaultArgon2Iterations = 1;
  static const int defaultArgon2Parallelism = 4;

  /// v2 read floors: an untrusted file may not ask for less cost than this.
  /// Memory is floored at 256 MiB — files exported before the RFC 9106 raise
  /// (19 MiB) no longer import by design. A single pass is only accepted at
  /// the high-memory profile; anything cheaper must iterate at least twice,
  /// like older exports did.
  static const int minimumArgon2MemoryKiB = 262144;
  static const int minimumArgon2Iterations = 1;

  /// v2 read ceilings: an untrusted file must not pin a thread by asking for
  /// an unbounded amount of key-stretching work.
  static const int _maxArgon2MemoryKiB = 1024 * 1024;
  static const int _maxArgon2Iterations = 32;
  static const int _maxArgon2Parallelism = 8;

  static const int _saltLength = 16;
  static const int _nonceLength = 12;

  static final Random _random = Random.secure();

  static Future<String> encrypt(
    ConfigBackup backup, {
    required String passphrase,
    // Test-only cost overrides so suites stay fast; production always
    // derives at the RFC high-memory profile.
    int? argon2MemoryKiB,
    int? argon2Iterations,
    int? argon2Parallelism,
  }) async {
    if (passphrase.trim().isEmpty) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_choose_passphrase_api_keys,
      );
    }

    final salt = _randomBytes(_saltLength);
    final nonce = _randomBytes(_nonceLength);
    final plaintext = utf8.encode(jsonEncode(backup.toJson()));
    final kdf = <String, dynamic>{
      'algorithm': 'argon2id',
      'memory_kib': argon2MemoryKiB ?? defaultArgon2MemoryKiB,
      'iterations': argon2Iterations ?? defaultArgon2Iterations,
      'parallelism': argon2Parallelism ?? defaultArgon2Parallelism,
      'salt': base64Encode(salt),
    };
    final cipherAlgorithm = 'aes-256-gcm';
    final nonceB64 = base64Encode(nonce);
    final aad = _aadV2(kdf, cipherAlgorithm, nonceB64);

    final (SecretBox? box, String? workerError) = await _sealInWorker(
      passphrase,
      kdf,
      nonce,
      plaintext,
      aad,
    );
    if (box == null) {
      // The raw worker error goes to the debug console only; the toast a
      // shoulder-surfer can read says just that the export failed.
      developer.log(
        'serverpod_argon2 seal failed: $workerError',
        name: 'config_backup',
      );
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_could_not_protect_safely,
      );
    }

    return jsonEncode(<String, dynamic>{
      'format': envelopeFormat,
      'version': envelopeVersion,
      'kdf': kdf,
      'cipher': <String, dynamic>{
        'algorithm': cipherAlgorithm,
        'nonce': nonceB64,
        'ciphertext': base64Encode(box.cipherText),
        'mac': base64Encode(box.mac.bytes),
      },
    });
  }

  static Future<ConfigBackup> decrypt(
    String armored, {
    required String passphrase,
    int minimumPbkdf2Iterations = minPbkdf2IterationsFloor,
  }) async {
    final Map<String, dynamic> envelope;
    try {
      envelope = jsonDecode(armored) as Map<String, dynamic>;
    } catch (_) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_not_hermes_configuration_backup,
      );
    }

    if (envelope['format'] != envelopeFormat) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_not_hermes_configuration_backup,
      );
    }
    final version = envelope['version'];
    if (version is! int || version < 1 || version > envelopeVersion) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_newer_version_cannot_import,
      );
    }

    final Map<String, dynamic> kdf;
    final List<int> nonce;
    final List<int> ciphertext;
    final List<int> mac;
    try {
      kdf = envelope['kdf'] as Map<String, dynamic>;
      final cipher = envelope['cipher'] as Map<String, dynamic>;
      if (cipher['algorithm'] != 'aes-256-gcm') {
        throw ConfigBackupException(
          serviceStrings.rel_svc_backup_unsupported_encryption,
        );
      }
      nonce = base64Decode(cipher['nonce'] as String);
      ciphertext = base64Decode(cipher['ciphertext'] as String);
      mac = base64Decode(cipher['mac'] as String);
    } on ConfigBackupException {
      rethrow;
    } catch (_) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }

    final List<int>? plaintext;
    if (version == 1) {
      plaintext = await _openV1(
        passphrase,
        kdf,
        nonce,
        ciphertext,
        mac,
        minimumPbkdf2Iterations,
      );
    } else {
      plaintext = await _openV2(
        passphrase,
        envelope,
        kdf,
        cipherAlgorithm: 'aes-256-gcm',
        nonce: nonce,
        ciphertext: ciphertext,
        mac: mac,
      );
    }
    if (plaintext == null) {
      // Wrong passphrase and tampered ciphertext or header are
      // indistinguishable here by design — all fail the GCM authentication
      // tag.
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_wrong_passphrase_or_altered,
      );
    }

    try {
      return ConfigBackup.fromJson(
        jsonDecode(utf8.decode(plaintext)) as Map<String, dynamic>,
      );
    } on ConfigBackupException {
      rethrow;
    } catch (_) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }
  }

  /// v1: PBKDF2-HMAC-SHA256, no additional authenticated data.
  static Future<List<int>?> _openV1(
    String passphrase,
    Map<String, dynamic> kdf,
    List<int> nonce,
    List<int> ciphertext,
    List<int> mac,
    int minimumIterations,
  ) async {
    final int iterations;
    try {
      if (kdf['algorithm'] != 'pbkdf2-hmac-sha256') {
        throw ConfigBackupException(
          serviceStrings.rel_svc_backup_unsupported_encryption,
        );
      }
      iterations = kdf['iterations'] as int;
      // Decode purely to validate: the worker re-reads the salt from the
      // kdf map, and a salt that is not valid base64 is a damaged file
      // rather than a crash deeper in the derive.
      base64Decode(kdf['salt'] as String);
    } on ConfigBackupException {
      rethrow;
    } catch (_) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }

    // An untrusted file must never pin a thread with unbounded work, and it
    // must never smuggle in a KDF cost so low the file is effectively
    // unprotected.
    if (iterations < minimumIterations || iterations > _maxIterations) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }

    return _openInWorker(passphrase, kdf, nonce, ciphertext, mac, const []);
  }

  /// v2: Argon2id with the envelope header bound in as AAD.
  static Future<List<int>?> _openV2(
    String passphrase,
    Map<String, dynamic> envelope,
    Map<String, dynamic> kdf, {
    required String cipherAlgorithm,
    required List<int> nonce,
    required List<int> ciphertext,
    required List<int> mac,
  }) async {
    final int memoryKiB;
    final int iterations;
    final int parallelism;
    try {
      if (kdf['algorithm'] != 'argon2id') {
        throw ConfigBackupException(
          serviceStrings.rel_svc_backup_unsupported_encryption,
        );
      }
      memoryKiB = kdf['memory_kib'] as int;
      iterations = kdf['iterations'] as int;
      parallelism = kdf['parallelism'] as int;
    } on ConfigBackupException {
      rethrow;
    } catch (_) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }

    if (memoryKiB < minimumArgon2MemoryKiB ||
        iterations < minimumArgon2Iterations ||
        (iterations == 1 && memoryKiB < defaultArgon2MemoryKiB) ||
        memoryKiB > _maxArgon2MemoryKiB ||
        iterations > _maxArgon2Iterations ||
        parallelism < 1 ||
        parallelism > _maxArgon2Parallelism) {
      throw ConfigBackupException(
        serviceStrings.rel_svc_backup_damaged_unreadable,
      );
    }

    final cipher = envelope['cipher'] as Map<String, dynamic>;
    final aad = _aadV2(kdf, cipherAlgorithm, cipher['nonce'] as String);
    return _openInWorker(passphrase, kdf, nonce, ciphertext, mac, aad);
  }

  /// Canonical bytes bound into the GCM tag: any edit to the format marker,
  /// version, KDF parameters or nonce changes the AAD and fails the tag.
  static List<int> _aadV2(
    Map<String, dynamic> kdf,
    String cipherAlgorithm,
    String nonceB64,
  ) => utf8.encode(
    jsonEncode(<String, Object?>{
      'format': envelopeFormat,
      'version': envelopeVersion,
      'kdf': kdf,
      'cipher_algorithm': cipherAlgorithm,
      'cipher_nonce': nonceB64,
    }),
  );

  /// Derives the key and encrypts in a worker isolate: Argon2id at the RFC
  /// high-memory profile takes seconds and must never run on the UI
  /// thread. Null when encryption failed.
  static Future<(SecretBox?, String?)> _sealInWorker(
    String passphrase,
    Map<String, dynamic> kdf,
    List<int> nonce,
    List<int> plaintext,
    List<int> aad,
  ) => Isolate.run(() async {
    try {
      final key = await _deriveKey(passphrase, kdf);
      final box = await AesGcm.with256bits().encrypt(
        plaintext,
        secretKey: key,
        nonce: nonce,
        aad: aad,
      );
      return (box, null);
    } catch (e) {
      // Export input is the user's own passphrase and data — nothing
      // untrusted here, so the real cause is returned for the toast
      // instead of being swallowed behind a generic message.
      return (null, '$e');
    }
  });

  /// Derives the key and decrypts in a worker isolate. Null when the key
  /// cannot be derived (malformed KDF parameters — the native Argon2 throws
  /// on a short salt or impossible cost) or when the GCM tag does not verify
  /// (wrong passphrase, altered file or altered header). Either way the
  /// worker returns null and the caller raises a single ConfigBackupException
  /// instead of leaking a raw native error across the isolate boundary.
  static Future<List<int>?> _openInWorker(
    String passphrase,
    Map<String, dynamic> kdf,
    List<int> nonce,
    List<int> ciphertext,
    List<int> mac,
    List<int> aad,
  ) => Isolate.run(() async {
    try {
      final key = await _deriveKey(passphrase, kdf);
      return await AesGcm.with256bits().decrypt(
        SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: aad,
      );
    } catch (_) {
      return null;
    }
  });

  static Future<SecretKey> _deriveKey(
    String passphrase,
    Map<String, dynamic> kdf,
  ) async {
    if (kdf['algorithm'] == 'argon2id') {
      final argon2 = await Argon2.load();
      final bytes = argon2.deriveKey(
        password: utf8.encode(passphrase),
        salt: base64Decode(kdf['salt'] as String),
        parameters: Argon2Parameters(
          type: Argon2Type.argon2id,
          iterations: kdf['iterations'] as int,
          memoryKiB: kdf['memory_kib'] as int,
          parallelism: kdf['parallelism'] as int,
          hashLength: 32,
        ),
      );
      return SecretKey(bytes);
    }

    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: kdf['iterations'] as int,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: base64Decode(kdf['salt'] as String),
    );
  }

  static Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }
}
