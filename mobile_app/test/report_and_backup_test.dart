import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/integrations/report_and_backup.dart';

void main() {
  final codec = EncryptedBackupCodec(
    kdf: Pbkdf2.hmacSha256(iterations: 1000, bits: 256),
  );

  test('encrypted backup payload round-trips and authenticates', () async {
    final source = utf8.encode('SQLite test image bytes');
    final encrypted = await codec.encrypt(
      source,
      password: 'correct horse battery',
    );

    expect(encrypted, isNot(containsAll(source)));
    expect(
      await codec.decrypt(encrypted, password: 'correct horse battery'),
      source,
    );
    await expectLater(
      codec.decrypt(encrypted, password: 'different password'),
      throwsFormatException,
    );
  });

  test('challenge code contains no plaintext and validates shared password',
      () async {
    final challenges = ChallengeCodeCodec(backupCodec: codec);
    final code = await challenges.create(
      streakDays: 12,
      recoveryGreenDays: 8,
      password: 'share-this-secret',
      generatedAt: DateTime.utc(2026, 12, 30),
    );
    expect(code, startsWith('WHC1.'));
    expect(code, isNot(contains('recoveryGreenDays')));

    final decoded = await challenges.open(
      code,
      password: 'share-this-secret',
    );
    expect(decoded['streakDays'], 12);
    expect(decoded['recoveryGreenDays'], 8);
    await expectLater(
      challenges.open(code, password: 'wrong-share-password'),
      throwsFormatException,
    );
  });

  test('challenge code rejects inconsistent streak totals', () {
    final challenges = ChallengeCodeCodec(backupCodec: codec);
    expect(
      () => challenges.create(
        streakDays: 2,
        recoveryGreenDays: 3,
        password: 'share-this-secret',
      ),
      throwsArgumentError,
    );
  });
}
