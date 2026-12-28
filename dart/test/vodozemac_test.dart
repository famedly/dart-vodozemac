import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:checks/context.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:test/test.dart';

import 'package:vodozemac/vodozemac.dart';

import 'package:vodozemac/src/generated/bindings.dart'
    show VodozemacOlmSessionConfig;

extension PublicCurveChecks on Subject<Curve25519PublicKey> {
  void isValid() {
    context.expect(() => ['meets this expectation'], (actual) {
      if ((actual.toBase64()).length == 43) return null;
      return Rejection(which: ['does not meet this expectation']);
    });
  }
}

class Utils {
  static Uint8List base64decodeUnpadded(String s) {
    final needEquals = (4 - (s.length % 4)) % 4;
    return base64.decode(s + ('=' * needEquals));
  }

  static String encodeBase64Unpadded(List<int> s) {
    return base64Encode(s).replaceAll(RegExp(r'=+$', multiLine: true), '');
  }
}

void main() async {
  await init(
    wasmPath:
        './pkg/', // this is relative to the output file (compiled to js in `web/`)
    libraryPath:
        '../rust/target/debug/', // this is relative to the whole dart project
  );

  test('vodozemac is loaded', () {
    check(isInitialized()).isTrue;
  });

  group('Account', () {
    setUp(() {
      // Additional setup goes here.
    });

    test('can be created', () async {
      check(Account()).isNotNull();
    });

    test('has sane max OTKs', () async {
      final account = Account();

      check(account.maxNumberOfOneTimeKeys).isGreaterOrEqual(50);
    });

    test('can generate OTKs', () async {
      final account = Account();

      expect(() => account.generateOneTimeKeys(20), returnsNormally);

      check(account.oneTimeKeys)
        ..length.equals(20)
        ..entries.every(.it()
          ..has('keyid', (val) => val.key).length.equals(11)
          ..has('key', (val) => val.value).isValid());
    });

    test('can generate fallback key', () async {
      final account = Account();

      expect(() => account.generateFallbackKey(), returnsNormally);

      check(account.fallbackKey)
        ..length.equals(1)
        ..entries.every(.it()
          ..has('keyid', (val) => val.key).length.equals(11)
          ..has('key', (val) => val.value).isValid());
    });

    test('can publish fallback key', () async {
      final account = Account();

      expect(() => account.generateFallbackKey(), returnsNormally);

      check(account.fallbackKey).length.equals(1);

      check(account.markKeysAsPublished).returnsNormally();

      // forgetting returns false, because it was unused.
      check(account.forgetFallbackKey()).isFalse;

      check(account.fallbackKey).length.equals(0);

      expect(() => account.generateFallbackKey(), returnsNormally);
      check(account.forgetFallbackKey()).isTrue;
    });

    test('Correct version for version1()', () {
      expect(VodozemacOlmSessionConfig.version1().version(), 1);
    });

    test('sending olm messages works properly', () async {
      Future<void> sendOlmMessage(
          VodozemacOlmSessionConfig? config, int expectedVersion) async {
        final account = Account();
        final account2 = Account();

        expect(() => account.generateOneTimeKeys(1), returnsNormally);

        final onetimeKey = account.oneTimeKeys.values.first;

        check(account.markKeysAsPublished).returnsNormally();

        final outboundSession = account2.createOutboundSession(
            identityKey: account.curve25519Key,
            oneTimeKey: onetimeKey,
            config: config);
        check(outboundSession.hasReceivedMessage).isFalse;
        expect(outboundSession.sessionConfig.version(), expectedVersion);

        final encrypted = outboundSession.encrypt('Test');
        final inbound = account.createInboundSession(
            config: config,
            theirIdentityKey: account2.curve25519Key,
            preKeyMessageBase64: encrypted.ciphertext);

        check(inbound.plaintext).equals('Test');
        check(inbound.session.hasReceivedMessage).isTrue;

        final encrypted2 = inbound.session.encrypt('Test2');

        check(outboundSession.hasReceivedMessage).isFalse;
        check(outboundSession.decrypt(
                messageType: encrypted2.messageType,
                ciphertext: encrypted2.ciphertext))
            .equals('Test2');
        check(outboundSession.hasReceivedMessage).isTrue;
      }

      await sendOlmMessage(null, 1);
      await sendOlmMessage(VodozemacOlmSessionConfig.version2(), 2);
    });

    test('sending olm messages works properly with fallback key', () async {
      final account = Account();
      final account2 = Account();

      expect(() => account.generateFallbackKey(), returnsNormally);

      final onetimeKey = account.fallbackKey.values.first;

      check(account.markKeysAsPublished).returnsNormally();

      final outboundSession = account2.createOutboundSession(
          identityKey: account.curve25519Key, oneTimeKey: onetimeKey);
      check(outboundSession.hasReceivedMessage).isFalse;

      final encrypted = outboundSession.encrypt('Test');
      final inbound = account.createInboundSession(
          theirIdentityKey: account2.curve25519Key,
          preKeyMessageBase64: encrypted.ciphertext);

      check(inbound.plaintext).equals('Test');
      check(inbound.session.hasReceivedMessage).isTrue;

      final encrypted2 = inbound.session.encrypt('Test2');

      check(outboundSession.hasReceivedMessage).isFalse;
      check(outboundSession.decrypt(
              messageType: encrypted2.messageType,
              ciphertext: encrypted2.ciphertext))
          .equals('Test2');
      check(outboundSession.hasReceivedMessage).isTrue;
    });

    test('can sign messages', () async {
      final account = Account();

      final signature = account.sign('Abc');

      final signKey = account.ed25519Key;
      expect(() => signKey.verify(message: 'Abc', signature: signature),
          returnsNormally);
      expect(() => signKey.verify(message: 'Abcd', signature: signature),
          throwsA(anything));
    });

    test('messageType indicates whether message is pre-key or normal',
        () async {
      final alice = Account();
      final bob = Account();

      alice.generateOneTimeKeys(1);
      final oneTimeKey = alice.oneTimeKeys.values.first;

      final bobSession = bob.createOutboundSession(
          identityKey: alice.curve25519Key, oneTimeKey: oneTimeKey);

      // First message should be a pre-key message (type 0)
      final firstMsg = bobSession.encrypt('First message');
      check(firstMsg.messageType).equals(0);

      // Create Alice's session from Bob's pre-key message
      final aliceSession = alice
          .createInboundSession(
              theirIdentityKey: bob.curve25519Key,
              preKeyMessageBase64: firstMsg.ciphertext)
          .session;

      // Alice sends a message back to Bob
      final aliceMsg = aliceSession.encrypt('Alice response');

      // This should be a normal message (type 1)
      check(aliceMsg.messageType).equals(1);

      // Bob can decrypt it
      check(bobSession.decrypt(
              messageType: aliceMsg.messageType,
              ciphertext: aliceMsg.ciphertext))
          .equals('Alice response');

      // Now Bob has received a message, so future messages from Bob should be normal
      final bobSecondMsg = bobSession.encrypt('Bob second message');
      check(bobSecondMsg.messageType).equals(1);
    });
  });

  group('Megolm session can', () {
    test('be created', () async {
      check(GroupSession()).isNotNull();
    });

    test('inbound can be created from a session key and also from an object',
        () async {
      final groupSession = GroupSession();
      final inbound = InboundGroupSession(groupSession.sessionKey);
      final inboundFromObj = groupSession.toInbound();
      check(inbound).isNotNull();
      check(inboundFromObj).isNotNull();
      check(inbound.sessionId).equals(inboundFromObj.sessionId);
    });

    test('encrypt and decrypt', () async {
      final groupSession = GroupSession();
      final inbound = InboundGroupSession(groupSession.sessionKey);

      final encrypted = groupSession.encrypt('Test');

      check(encrypted).not(.it()..contains('Test'));
      check(inbound.decrypt(encrypted))
          .has('plaintext', (res) => res.plaintext)
          .equals('Test');

      // ensure that a later exported session does not decrypt the message
      final inboundAfter = InboundGroupSession(groupSession.sessionKey);
      expect(() => inboundAfter.decrypt(encrypted), throwsA(anything));
    });

    test('be imported and exported', () async {
      final groupSession = GroupSession();
      final inbound = InboundGroupSession(groupSession.sessionKey);
      final reimportedInbound =
          InboundGroupSession.import(inbound.exportAtFirstKnownIndex());
      final laterInbound = InboundGroupSession.import(inbound.exportAt(1)!);

      final encrypted = groupSession.encrypt('Test');
      final encrypted2 = groupSession.encrypt('Test');

      check(encrypted).not(.it()..equals(encrypted2));

      check(encrypted).not(.it()..contains('Test'));
      check(reimportedInbound.decrypt(encrypted))
          .has('plaintext', (res) => res.plaintext)
          .equals('Test');

      // ensure that a later exported session does not decrypt the message
      expect(() => laterInbound.decrypt(encrypted), throwsA(anything));

      // check if second index decryptes
      check(reimportedInbound.decrypt(encrypted2))
          .has('plaintext', (res) => res.plaintext)
          .equals('Test');

      check(laterInbound.decrypt(encrypted2))
          .has('plaintext', (res) => res.plaintext)
          .equals('Test');
    });

    test('handle multiple exports at different indices', () async {
      final groupSession = GroupSession();
      final inbound = InboundGroupSession(groupSession.sessionKey);

      // Send multiple messages
      final encrypted1 = groupSession.encrypt('Message 1');
      final encrypted2 = groupSession.encrypt('Message 2');
      final encrypted3 = groupSession.encrypt('Message 3');

      // Export at each index
      final export0 = inbound.exportAtFirstKnownIndex();
      final export1 = inbound.exportAt(1)!;
      final export2 = inbound.exportAt(2)!;

      // Import at different indices
      final importedAt0 = InboundGroupSession.import(export0);
      final importedAt1 = InboundGroupSession.import(export1);
      final importedAt2 = InboundGroupSession.import(export2);

      // Verify imports at index 0 can decrypt all messages
      check(importedAt0.decrypt(encrypted1).plaintext).equals('Message 1');
      check(importedAt0.decrypt(encrypted2).plaintext).equals('Message 2');
      check(importedAt0.decrypt(encrypted3).plaintext).equals('Message 3');

      // Verify imports at index 1 can decrypt messages 2 and 3 but not 1
      expect(() => importedAt1.decrypt(encrypted1), throwsA(anything));
      check(importedAt1.decrypt(encrypted2).plaintext).equals('Message 2');
      check(importedAt1.decrypt(encrypted3).plaintext).equals('Message 3');

      // Verify imports at index 2 can decrypt only message 3
      expect(() => importedAt2.decrypt(encrypted1), throwsA(anything));
      expect(() => importedAt2.decrypt(encrypted2), throwsA(anything));
      check(importedAt2.decrypt(encrypted3).plaintext).equals('Message 3');
    });
  });

  group('Sas', () {
    test('can establish shared secret', () async {
      final alice = Sas();
      final bob = Sas();

      check(alice.publicKey).isNotEmpty;
      check(bob.publicKey).isNotEmpty;

      final aliceEstablished = alice.establishSasSecret(bob.publicKey);
      final bobEstablished = bob.establishSasSecret(alice.publicKey);

      // Both should generate the same bytes for the same info string
      final aliceBytes = aliceEstablished.generateBytes("SAS", 6);
      final bobBytes = bobEstablished.generateBytes("SAS", 6);

      check(aliceBytes).deepEquals(bobBytes);
    });

    test('can calculate and verify MACs', () async {
      final alice = Sas();
      final bob = Sas();

      final aliceEstablished = alice.establishSasSecret(bob.publicKey);
      final bobEstablished = bob.establishSasSecret(alice.publicKey);

      final message = "test message";
      final info = "MAC info";

      final aliceMac = aliceEstablished.calculateMac(message, info);
      final bobMac = bobEstablished.calculateMac(message, info);

      // Both should calculate the same MAC
      check(aliceMac).equals(bobMac);

      // Verification should succeed
      expect(() => aliceEstablished.verifyMac(message, info, bobMac),
          returnsNormally);
      expect(() => bobEstablished.verifyMac(message, info, aliceMac),
          returnsNormally);

      // Verification should fail with wrong message
      expect(() => aliceEstablished.verifyMac("wrong message", info, bobMac),
          throwsA(anything));
      // Verification should fail with wrong info
      expect(() => aliceEstablished.verifyMac(message, "wrong info", bobMac),
          throwsA(anything));
    });

    test('can calculate deprecated MAC format', () async {
      final alice = Sas();
      final bob = Sas();

      final aliceEstablished = alice.establishSasSecret(bob.publicKey);
      final bobEstablished = bob.establishSasSecret(alice.publicKey);

      final message = "test message";
      final info = "MAC info";

      final aliceMac = aliceEstablished.calculateMacDeprecated(message, info);
      final bobMac = bobEstablished.calculateMacDeprecated(message, info);

      // Both should calculate the same MAC in deprecated format
      check(aliceMac).equals(bobMac);
    });

    test('emoji generation', () async {
      final alice = Sas();
      final bob = Sas();

      final aliceEstablished = alice.establishSasSecret(bob.publicKey);
      final bobEstablished = bob.establishSasSecret(alice.publicKey);

      // Generate bytes for emoji representation (should be 6 bytes)
      final bytes = aliceEstablished.generateBytes("EMOJI", 6);
      check(bytes.length).equals(6);

      // In a real application, these bytes would be converted to emoji indices
      // Here we'll just verify both sides get the same bytes
      final bobBytes = bobEstablished.generateBytes("EMOJI", 6);
      check(bytes).deepEquals(bobBytes);
    });

    test('handle errors properly', () async {
      final alice = Sas();

      // Should throw when establishing with invalid base64
      expect(() => alice.establishSasSecret("invalid base64!!!"),
          throwsA(anything));

      // Create valid established SAS
      final bob = Sas();

      // Should throw now that alice has been disposed
      expect(alice.disposed, isTrue);
      expect(() => alice.establishSasSecret(bob.publicKey), throwsA(anything));

      // Create a new Sas object for alice again
      final aliceNew = Sas();
      final aliceEstablished = aliceNew.establishSasSecret(bob.publicKey);

      // Should throw when verifying with invalid MAC
      expect(
          () => aliceEstablished.verifyMac("message", "info", "invalid mac!!!"),
          throwsA(anything));
    });

    test('generates consistent decimal representation', () async {
      final alice = Sas();
      final bob = Sas();

      final aliceEstablished = alice.establishSasSecret(bob.publicKey);
      final bobEstablished = bob.establishSasSecret(alice.publicKey);

      // Generate bytes for decimal representation
      // In Matrix, this uses 5 bytes to create 3 pairs of digits (0-99)
      // refer: https://spec.matrix.org/latest/client-server-api/#sas-method-decimal
      final aliceBytes = aliceEstablished.generateBytes("DECIMAL", 5);
      final bobBytes = bobEstablished.generateBytes("DECIMAL", 5);

      check(aliceBytes).deepEquals(bobBytes);

      // Simulate converting to decimal pairs as would be done in a real app
      List<int> bytesToDecimals(Uint8List bytes) {
        final result = <int>[];

        // Use first 5 bytes to generate 3 pairs of decimal digits (0-99)
        for (int i = 0; i < 3; i++) {
          final decimal = (bytes[i] << 8) | bytes[i + 2];
          result.add(decimal % 100);
        }

        return result;
      }

      final aliceDecimals = bytesToDecimals(aliceBytes);
      final bobDecimals = bytesToDecimals(bobBytes);

      // Both sides should generate the same decimal digits
      check(aliceDecimals).deepEquals(bobDecimals);
    });
  });

  group('PkEncryption and PkDecryption', () {
    test('encryption roundtrip works', () async {
      final decryptor = PkDecryption();
      final publicKey = decryptor.publicKey;
      final encryptor =
          PkEncryption.fromPublicKey(Curve25519PublicKey.fromBase64(publicKey));

      final message = "It's a secret to everybody";
      final encrypted = encryptor.encrypt(message);

      check(encrypted.ciphertext).isNotEmpty;
      check(encrypted.mac).isNotEmpty;
      check(encrypted.ephemeralKey).isValid();

      final decrypted = decryptor.decrypt(encrypted);
      check(decrypted).equals(message);
    });

    test('can create from secret key', () async {
      final decryptor = PkDecryption();
      final privateKeyBytes = decryptor.privateKey;
      final publicKey = decryptor.publicKey;

      // Create new decryptor from secret key
      final restoredDecryptor = PkDecryption.fromSecretKey(
          Curve25519PublicKey.fromBytes(privateKeyBytes));

      // Public keys should match
      check(restoredDecryptor.publicKey).equals(publicKey);

      // Test encryption/decryption with restored key
      final encryptor =
          PkEncryption.fromPublicKey(Curve25519PublicKey.fromBase64(publicKey));
      final message = "Test message";
      final encrypted = encryptor.encrypt(message);
      final decrypted = restoredDecryptor.decrypt(encrypted);
      check(decrypted).equals(message);
    });

    test('can pickle and unpickle', () async {
      final decryptor = PkDecryption();
      final publicKey = decryptor.publicKey;
      final pickleKey = Uint8List.fromList(List.generate(32, (i) => i));

      // Create encrypted pickle
      final pickle = decryptor.toLibolmPickle(pickleKey);

      // Restore from pickle
      final restoredDecryptor =
          PkDecryption.fromLibolmPickle(pickle: pickle, pickleKey: pickleKey);

      // Public keys should match
      check(restoredDecryptor.publicKey).equals(publicKey);

      // Test encryption/decryption with restored key
      final encryptor =
          PkEncryption.fromPublicKey(Curve25519PublicKey.fromBase64(publicKey));
      final message = "Test message";
      final encrypted = encryptor.encrypt(message);
      final decrypted = restoredDecryptor.decrypt(encrypted);
      check(decrypted).equals(message);
    });

    test('different keys produce different ciphertexts', () async {
      final decryptor1 = PkDecryption();
      final decryptor2 = PkDecryption();
      final encryptor1 = PkEncryption.fromPublicKey(
          Curve25519PublicKey.fromBase64(decryptor1.publicKey));
      final encryptor2 = PkEncryption.fromPublicKey(
          Curve25519PublicKey.fromBase64(decryptor2.publicKey));

      final message = "Test message";
      final encrypted1 = encryptor1.encrypt(message);
      final encrypted2 = encryptor2.encrypt(message);

      // Ciphertexts should be different
      check(encrypted1.ciphertext)
          .not(.it()..equals(encrypted2.ciphertext));

      // But both should decrypt correctly with their respective keys
      final decrypted1 = decryptor1.decrypt(encrypted1);
      final decrypted2 = decryptor2.decrypt(encrypted2);
      check(decrypted1).equals(message);
      check(decrypted2).equals(message);

      // Cross-decryption should fail
      expect(() => decryptor2.decrypt(encrypted1), throwsA(anything));
      expect(() => decryptor1.decrypt(encrypted2), throwsA(anything));
    });

    test('can handle empty and large messages', () async {
      final decryptor = PkDecryption();
      final encryptor = PkEncryption.fromPublicKey(
          Curve25519PublicKey.fromBase64(decryptor.publicKey));

      // Test empty message
      final emptyEncrypted = encryptor.encrypt("");
      final emptyDecrypted = decryptor.decrypt(emptyEncrypted);
      check(emptyDecrypted).equals("");

      // Test large message
      final largeMessage = "A" * 10000;
      final largeEncrypted = encryptor.encrypt(largeMessage);
      final largeDecrypted = decryptor.decrypt(largeEncrypted);
      check(largeDecrypted).equals(largeMessage);
    });

    test('PkMessage supports direct construction and Base64 conversion',
        () async {
      // Create a PkMessage directly
      final ciphertext = Uint8List.fromList([1, 2, 3]);
      final mac = Uint8List.fromList([4, 5, 6]);
      final decryptor = PkDecryption();
      final ephemeralKey = Curve25519PublicKey.fromBase64(decryptor.publicKey);

      final message = PkMessage(ciphertext, mac, ephemeralKey);

      // Convert to Base64
      final base64Data = message.toBase64();

      // Convert back from Base64
      final recreated = PkMessage.fromBase64(
        ciphertext: base64Data.$1,
        mac: base64Data.$2,
        ephemeralKey: base64Data.$3,
      );

      // Verify values match
      check(recreated.ciphertext).deepEquals(ciphertext);
      check(recreated.mac).deepEquals(mac);
      check(recreated.ephemeralKey.toBase64()).equals(ephemeralKey.toBase64());
    });
  });

  group('PkSigning', () {
    test('can sign and verify messages', () async {
      final signing = PkSigning();
      final message = "Hello, world!";
      final signature = signing.sign(message);
      check(signature.toBase64()).isNotEmpty;
      expect(
          () =>
              signing.publicKey.verify(message: message, signature: signature),
          returnsNormally);
    });

    test('fails to verify modified messages', () async {
      final signing = PkSigning();
      final message = "Hello, world!";
      final signature = signing.sign(message);

      // Should fail for different message
      expect(
          () => signing.publicKey.verify(
              message: "Hello, World!", // Capital W
              signature: signature),
          throwsA(anything));

      // Should fail for truncated message
      expect(
          () => signing.publicKey.verify(
              message: "Hello, world", // removed !
              signature: signature),
          throwsA(anything));
    });

    test('different keys produce different signatures', () async {
      final signing1 = PkSigning();
      final signing2 = PkSigning();
      final message = "Hello, world!";

      final signature1 = signing1.sign(message);
      final signature2 = signing2.sign(message);

      // Signatures should be different
      check(signature1.toBase64())
          .not(.it()..equals(signature2.toBase64()));

      // Each signature should verify with its own key
      expect(
          () => signing1.publicKey
              .verify(message: message, signature: signature1),
          returnsNormally);
      expect(
          () => signing2.publicKey
              .verify(message: message, signature: signature2),
          returnsNormally);

      // Cross-verification should fail
      expect(
          () => signing1.publicKey
              .verify(message: message, signature: signature2),
          throwsA(anything));
      expect(
          () => signing2.publicKey
              .verify(message: message, signature: signature1),
          throwsA(anything));
    });

    test('can create from seed', () async {
      final seed = Uint8List.fromList(List.generate(32, (i) => i));
      final signing1 =
          PkSigning.fromSecretKey(Utils.encodeBase64Unpadded(seed));
      final signing2 =
          PkSigning.fromSecretKey(Utils.encodeBase64Unpadded(seed));

      // Same seed should produce same key pair
      check(signing1.publicKey.toBase64())
          .equals(signing2.publicKey.toBase64());

      // Signatures from both instances should be verifiable by either public key
      final message = "Test message";
      final signature1 = signing1.sign(message);
      final signature2 = signing2.sign(message);

      expect(
          () => signing1.publicKey
              .verify(message: message, signature: signature2),
          returnsNormally);
      expect(
          () => signing2.publicKey
              .verify(message: message, signature: signature1),
          returnsNormally);
    });

    test('handles empty and special messages', () async {
      final signing = PkSigning();

      // Empty message
      final emptySignature = signing.sign("");
      expect(
          () =>
              signing.publicKey.verify(message: "", signature: emptySignature),
          returnsNormally);

      // Message with special characters
      final specialMessage = "!@#\$%^&*()_+\n\t\r";
      final specialSignature = signing.sign(specialMessage);
      expect(
          () => signing.publicKey
              .verify(message: specialMessage, signature: specialSignature),
          returnsNormally);

      // Long message
      final longMessage = "a" * 1000;
      final longSignature = signing.sign(longMessage);
      expect(
          () => signing.publicKey
              .verify(message: longMessage, signature: longSignature),
          returnsNormally);
    });
  });

  group('Curve25519 and Ed25519 keys', () {
    test('can convert Curve25519 keys between formats', () async {
      final account = Account();
      final originalKey = account.curve25519Key;

      // Convert to base64 and back
      final base64 = originalKey.toBase64();
      final fromBase64 = Curve25519PublicKey.fromBase64(base64);
      check(fromBase64.toBase64()).equals(base64);

      // Convert to bytes and back
      final bytes = originalKey.toBytes();
      check(bytes.length).equals(32);
      final fromBytes = Curve25519PublicKey.fromBytes(bytes);
      check(fromBytes.toBase64()).equals(base64);
    });

    test('can convert Ed25519 keys between formats', () async {
      final account = Account();
      final originalKey = account.ed25519Key;

      // Convert to base64 and back
      final base64 = originalKey.toBase64();
      final fromBase64 = Ed25519PublicKey.fromBase64(base64);
      check(fromBase64.toBase64()).equals(base64);

      // Convert to bytes and back
      final bytes = originalKey.toBytes();
      check(bytes.length).equals(32);
      final fromBytes = Ed25519PublicKey.fromBytes(bytes);
      check(fromBytes.toBase64()).equals(base64);
    });

    test('rejects wrong-length Ed25519 keys without panicking', () {
      // GHSA-pqp6-f7wc-6498: panicked on 31 or 33 bytes before vodozemac 0.11.2
      for (final length in [31, 33]) {
        final key = base64Encode(List.filled(length, 1)).replaceAll('=', '');
        check(() => Ed25519PublicKey.fromBase64(key)).throws<AnyhowException>();
      }
    });

    test('can convert Ed25519 signatures between formats', () async {
      final account = Account();
      final signature = account.sign('Test message');

      // Convert to base64 and back
      final base64 = signature.toBase64();
      final fromBase64 = Ed25519Signature.fromBase64(base64);
      check(fromBase64.toBase64()).equals(base64);

      // Convert to bytes and back
      final bytes = signature.toBytes();
      check(bytes.length).equals(64);
      final fromBytes = Ed25519Signature.fromBytes(bytes);
      check(fromBytes.toBase64()).equals(base64);

      // Verify both converted signatures
      expect(
          () => account.ed25519Key
              .verify(message: 'Test message', signature: fromBase64),
          returnsNormally);

      expect(
          () => account.ed25519Key
              .verify(message: 'Test message', signature: fromBytes),
          returnsNormally);
    });

    test('Remove OTK', () async {
      final account = Account();
      account.generateOneTimeKeys(1);
      final otk = account.oneTimeKeys.values.single;
      final publicKey = otk.toBase64();
      account.removeOneTimeKey(publicKey);
      expect(account.oneTimeKeys.isEmpty, true);
    });
  });

  // Pickles written by vodozemac 0.11.2, so a vodozemac upgrade that breaks
  // the pickles apps have stored fails here.
  group('Pickles from vodozemac 0.11.2', () {
    final pickleKey = Uint8List.fromList(List.generate(32, (i) => i));

    test('Account can be unpickled', () {
      final account = Account.fromPickleEncrypted(
        pickle:
            '0uyYLlC/hkosfUpbCp68AuiVKINJrw1+g1SHtX1+E9ZxA9rcSrLv4a2zaDREHxkjQeovuWAGHiq8+XL2yBS6QnD+KT0yrc4ncKwkodljNsKsTlkNA0bYsnDn3sC30VO/eIHsBV+4gbGXYl2HFD54/lxs1EGJfbFkk2Y/tz9ouhGiQ3YQr+h6G8vubMhXswMu1WWxjIVVG8Wtafsf5EWjs8csJbFXvvSXzqHZYRA6cLXteFYrOycBlUgQxBeT5TaVCNz11AJL8iTBWNqSM/gK87OAs6Bj4ujWDQMeGNI6gx2AxmlgzuErLlsp3gyX3iW6H/KZsWvaBltoVRNHcgS59P/hwF7488zcBKBMCwmtfLJIaEPjqgQy3qy3YD8SDA5kw0JIRucTczkOKB3It3UC90XZpJXx6nemrK0kXwvMnfrvAfAmUNWEh3kzbh5vqi1pX1a+87kFlB6D4FzrVkuKss7p9QHwDLyX9PseG5Vzqc/GEjkURr7BSl0hJ0iPu0oeXZappuPIi792tfoUSIerGnZWlg3lKYlwkLfdpxHTgD89mvqdWLwhaaCuLgJraZvSuzsu3KDPnb8',
        pickleKey: pickleKey,
      );
      check(
        account.ed25519Key.toBase64(),
      ).equals('ivDEw73UlizcIBQBHo/oDpgvQTA5N4MZpXkszbwRpTQ');
      check(
        account.curve25519Key.toBase64(),
      ).equals('hUY53KiYDcpnybhL+Lh1aC43QHg/qxERxiuWxz5H8gA');
    });

    test('Session can be unpickled and decrypts', () {
      final session = Session.fromPickleEncrypted(
        pickle:
            'tFKi9KwPwztZfDjG7/1uB42bkG6DQjHoEefCHELncFnIciNaDug8905mnI7uy9lXC53ZDBY/CevBpFkr0SWy5TwqzlszoFvxHGVO68PaC21f50Gos6NC2WFpr5h+bVYAxGUa6+wVkhKWh+mwEH/6vFu3seMrfjGM6N9WkfrkXUg3h+yO/5Clz3MJPMs68/iSIkx+KuaHuU+a15+ThgJYVjPr5tEzA2Bpg2opnCPtDWZtMLyfmWDWcVbmrc7yxxgyFBbYJ75PIlssNMd60IIALJe+uz5TfPkk6aGszw++FGNPGCogFVUolhhgfxM+LYM6Ph8srH8r0swKmD9Hyx6bAY2Fj3K229+G73iaYhCsBpZ83P4kefTmbouKUqGzxf8V/E9cHXpiszmCALH7Yiha995Fp4GEelXLBcV3LmDoNBCN9VlFTGeqwn/HmlIrz7zRKo9DpcFqP4pYu4ef/XjgdNMVTEy2ub7kG3VLFTzl5x4gNgNCz7BpfRSx0ygNM1QFwO+pfcL/QGMZp71tDafUjuVm2jdaJL89tBQkVy9e4al3/6tS6Ib59oEhH/+bpCLjmodEWMxaPpRWZ878C4ODRfu+2eWxikO8Za361cfEGr0N6hV2gg4L+x3KEk5SSkvGMoptkEgOYKThGXthqK+mya+aT9J+03sy7DX6msIhrOtQP7TIV7MD0gbDI8GAD0dmm9Pi/lclzXj8Nzfyl6x2GgwK0JrGu6TP29iSN5eG6H8bkM7lgX7wlN5taw9BY5u5nPPk1r5jASpZmBkVpcSK3/HJrvI3gkA5V1UoJVo9JZMGEnx3LZGvZxg0rc5wA51XsS45BnWEj7WY4yLmpYpHFb7S6/srCiraDwOLAl6vlMTmzzm90xYximc/A3iurYqqWJRyOgHO7+EYnc7gJUy2wpIcH2jxkRhWanx9bF/xFpERiYLcOch80j1g/ejo3gpUISe4tLLerv0G9NWW5lXXLIXQVmP+KTEoq/NOibjwII2jbgWKO5XtSsjFyEUzVWuZbGA00Ct8zquTQCXM/lIxD4seILJCIqNgRsgkJSJe2z1j2JlsqFMN+LULvJE0i8J4RhcS88dTJb5BP9QfYg4fBVHPSwVyMyheoS+PVbx7LNgzk2vdV8OWZklgIo8oHHvW8ybi6fG6y2ji/xwYFfS/Kff1hytqdxEuvfCByQq8RGeomO7f0MOS+sbwiPog/uk9w5YWpn/QpWgNMs2xr1Kc2pxEWmvfa1R9oP0w/IJCyjscKo2Iyr9Uky6r6PVgMAHt67UAsEdakd54npe+jMLeq9qDK+5pIkSoqxfCDYshbB8KLlldNuM/wNvwQfHUjymB2fl/IN6dA3CIZaMPFq5QkVOiilk9/2aauRzEGG74T7EUeg7TRcFM8kjKr3iQr2pA5quCPI80FEW1l/CWYsV/MaiU+xKaVdDHUATPOS8blNjZcc4Ur0RtpQucYhZmd3hur1XceHun7DCO9keO2bCPUcjH7v429yFOWxvIVE9eYvJbz+/b22cUYB02tyCo6zOqD5q7vWUOQqSMNjahyVTPJQ826jABAWhI',
        pickleKey: pickleKey,
      );
      check(
        session.sessionId,
      ).equals('+beo/HgDGsdSusQKkCHSBG2KJ9Jec8CaaCjtXwHhLrQ');
      check(
        session.decrypt(
          messageType: 0,
          ciphertext:
              'Awogb77NEsfwn3hTeWLT+BoSYc+KX0ZQVWHzk22km6EKbCsSICPYLdVGkpKx2W9Tuf+vNFa3W54m04jJaDKhHVsJjOVhGiAcYoCWD9eVk3k3frYO6k5Wkd+iyJa+fUFisZvUchPnaiI/AwogkOXyTTdWLLb3WbdEROjpFY2Y4qXo6jZlEMKrKYHdsVsQASIQOsOMoGLCtilRfeJrKkCBfnx4XW8TqbZI',
        ),
      ).equals('second');
    });

    test('GroupSession can be unpickled', () {
      final session = GroupSession.fromPickleEncrypted(
        pickle:
            'spg1sNTw7yGFv148SDEw0PVxwESe62BEwkhWZ3CkN0Fz8pVWB8UdJl6VUPRUKnRR7qOqEpXZyOTGDGdVrvasPBAyQwPx0SSeOz4cl5hfpkwy0+/zFc9q+a7iJ+8cXU9er9tHFifewUKMcha+h7Mu96W+Vs18pvM5CffSkAV3KeCj+sbrGOIVaY8orh+ySOpG1tf0UowX7E86bwbIFkvV+EOTjWAv06ikLBOvyE1ng8+gZ7dQeKup5ns0va3SMgdN0FXs285rPlyF9yAIAD7llfS0xWYrzC9vxceaEtGs+IrvVrV6kAd3Q7FPAz4nmhKvIaj9bSNdP2V8yMfs6bALic/uKbLqtOkx1Dbfy3KhkVTPyh57FDDQ91RPHfrMyd3GaYz9kMEHg6QTRtvPqTRkpe/t62O6j1bTrOdvpI8oWnG408SWdUIkqnKOxIx5Z1bbTWQP8UDIT8QTCbUYIu/viQ1RTaWKb3jkCQUAja7TzP2GlFfzLl9H6ozBNrwue7xXIQHx3UsORKPuvSYI9cGutNhWMjFGAl13wG/XNXu3n6Km6NBR7dS12sJM7h6ujfIIi4oNMeBXM8tyFC77gD5+aJiVunAHhO3RLqyUrJokbG6Bt1EDwqQn3iNyCd/Zr7CePY2YMy5C2KT575DyEj+emLl8o19QHDCUti0+DrLig1K9wLMO92jAW8GV8AzcdAY3RAh59NZS6BBFE0Eb8YwTX8Arxl1dg7clW4J25DjvhGvtKP74dc0EcHPpQtvn3NFfXQOy69rY1H6m+VGyjIXmenwD+FZ7mmldMMYke2Y0tVfPS9P09aROb+BoVufo3NAPvR6MyjldxXhtc9iDSADBtx6GA0UZ4AjX5lm9T3gUWleGxG+kRu02ZrxCjg+yREVDp4m7jlyG0o9OId9agTKtbAsr6G9cltCB',
        pickleKey: pickleKey,
      );
      check(
        session.sessionId,
      ).equals('BCvcCz6vYPM3PLll0uDsmcUoLGCB61JWJR8B+xWC5r0');
      check(session.messageIndex).equals(1);
    });

    test('InboundGroupSession can be unpickled and decrypts', () {
      final session = InboundGroupSession.fromPickleEncrypted(
        pickle:
            'j794y3OvhHo2yAbDs0bENda5o1Ci6kh/4M+hnw0v5eKRMTRjfsRxoOkIWFzc+cK4F61WUNxWomoFuzPA31bQho6ApM0bzhYAJmvx/wQ7kWWtRQypaUKIbYaYRkymusSsjiZ+2nmjlv+bUMTjAtu1d3rGVEJasgR+akSk8qZIWB6FjV5bfhR0AsNtmlWg/uBca7FoZsaluS9JBqNjwBjz3LSiqotNnFFkrnQwsZApFOuLiCSl2tOXEtH+hxwwo9UQ3cxUWIGcOQc5Dwquu2j5pwttjD87BOISGBsS/NGzPbcTWlQxl+m9WLGCSb0uuApfw19x//h9WPFYsR8KoNRlU/Pmf7KpA8BYG48+jy6C6ZoICYLM+OiupKWOVD8CP3BzF1C1akVknVMb5vfziZ+3BoarkMAA9FWJRYly+XU0OqJxWUjWsJ7GsSVOZvoSruNgnXhyFGOKRgTi6gfisdBggLDO9p8bsdxzYta3mXMW5Dead++ILHnhjn3qcsn+4XjEc6SruI7e6fsPgOzfZ1sEeubKHyxeca30XSDV8fWoWQcVBG048DPdGypmP0390GYzlbJccujQvrS8ZlTW4avKeqnkNt2X5b8rN7xOX3Zi3Z4FYmHb9MO94ksSW4ruWfpVoy5sXofNSqyaZpoDI3a9LS2HeTkkLT6Dqlg57xPM8Ac2N1qn+WfY/Im0jDg08FoVp5qIXXWeFpzRARX3OdWYV+Wtjx+Oupz+a+YQz782gJHb/XlU7+z34xqHHJT3UBqfMZTIJxnNLPKHVPOyluidPErK06KeKW4wAzx0O5NP+DRv5Hc3upnzwy7MsD2QBGOukQSeu/h1DVuYtc2wIht7hCHMH1IfQ98cPIdxtda6S4+00idQlUQza9oP9t3/wKTeTj5jii68AKPI2bFePb5kerfiYsoSvoRLg6KfVSF30mXopPlsyjs8XA',
        pickleKey: pickleKey,
      );
      check(
        session.sessionId,
      ).equals('BCvcCz6vYPM3PLll0uDsmcUoLGCB61JWJR8B+xWC5r0');
      check(
        session.decrypt(
          'AwgAEhDBYQiO/ePFFPs+sGSJYcNwdl/I2bF1hes0M/XnpTeXgc0RiJUF1m02aBZK+MWJQmgi/CGWprgNK86795+Z4SogXaIz0Cb4S+ATEG9WKQDCcJFiQ2J9tbcD',
        ),
      ).has('plaintext', (res) => res.plaintext).equals('megolm');
    });
  });

  group('CryptoUtils', () {
    test('Sha', () {
      expect(
        base64Encode(CryptoUtils.sha256(input: 'test'.codeUnits)),
        'n4bQgYhMfWWaL+qgxVrQFaO/TxsrC4Is0V1sFbDwCgg=',
      );
      expect(
        base64Encode(CryptoUtils.sha512(input: 'test'.codeUnits)),
        '7iaw3Ur350mqGo7jwQrpkj9hiYB3Lkc/iBml1JQODbJ6wYX4oOHV+E+IvIh/1nsUNzLDBMxfqa2Ob1f1ACio/w==',
      );
    });
    // 300 bytes pad to 5 SHA-256 and 3 SHA-512 blocks, so the multi-block
    // paths of the SIMD backends run too (the AVX2 SHA-512 one does blocks in pairs).
    test('Sha multi-block', () {
      final input = List.generate(300, (i) => i % 256);
      expect(
        base64Encode(CryptoUtils.sha256(input: input)),
        'dyiuLyw24qqvvnnKFMh64viefIjEOQ7Lv4Lc6IcGlY0=',
      );
      expect(
        base64Encode(CryptoUtils.sha512(input: input)),
        '8dyi62d7MDJlsLm6/w4GEgKBjzXBRwppu6qbtmAl6UjZDlZeaWQlBsYhOu88+ekpNXpZ2iY96zTRI229zaJ5sw==',
      );
    });
    test('hmac', () {
      expect(
        base64Encode(CryptoUtils.hmac(
            key: 'password'.codeUnits, input: 'test'.codeUnits)),
        '2EAr02WjS000cpw/pCCBiykT3oVTOunosiQ0vvese7o=',
      );
    });
    test('AES-CTR', () {
      Uint8List secureRandomBytes(int len) {
        final rng = Random.secure();
        final list = Uint8List(len);
        list.setAll(0, Iterable.generate(list.length, (i) => rng.nextInt(256)));
        return list;
      }

      final iv = Uint8List.fromList(secureRandomBytes(16));
      iv[8] &= 0x7f;
      final key = Uint8List.fromList(secureRandomBytes(32));

      final encrypted = CryptoUtils.aesCtr(
        input: 'test'.codeUnits,
        key: key,
        iv: iv,
      );

      final decrypted = CryptoUtils.aesCtr(
        input: encrypted,
        key: key,
        iv: iv,
      );

      expect(decrypted, Uint8List.fromList('test'.codeUnits));
    });

    test('AES-CTR known answers', () {
      final key = base64Decode('YD3rEBXKcb4rc67whX13gR81LAc7YQjXLZgQowkU3/Q=');
      // NIST SP 800-38A F.5.5 CTR-AES256.Encrypt
      expect(
        base64Encode(CryptoUtils.aesCtr(
          input: base64Decode(
              'a8G+4i5An5bpPX4Rc5MXKq4tilceA6ycnrdvrEWvjlEwyBxGo1zkEeX7wRkaClLv9p8kRd9PmxetK0F75mw3EA=='),
          key: key,
          iv: base64Decode('8PHy8/T19vf4+fr7/P3+/w=='),
        )),
        'YB7DE3dXiaW3p/UEu/PSKPRD48pNYrWayoTpkMrK9cUrCTDaoj3pTOhwF7othJiN38nFjbZ6raYTwt0IRXlBpg==',
      );
      // The 64-bit counter wraps without carrying into the IV half (Matrix attachments).
      expect(
        base64Encode(CryptoUtils.aesCtr(
          input: Uint8List(32),
          key: key,
          iv: base64Decode('AAAAAAAAAAD//////////w=='),
        )),
        'KJ4j4T7Iw0KR8nxMzz6qKeVo9oGUz3bWF01MwEMQqFQ=',
      );
    });

    test('AES-CTR over many blocks matches single blocks', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      // Long enough for every batch size of the aes crate (up to 64 blocks).
      final input = Uint8List.fromList(List.generate(130 * 16 + 5, (i) => i));
      final expected = <int>[];
      for (var i = 0; i * 16 < input.length; i++) {
        expected.addAll(
          CryptoUtils.aesCtr(
            input: input.sublist(i * 16, min((i + 1) * 16, input.length)),
            key: key,
            iv: Uint8List(16)..[15] = i,
          ),
        );
      }

      expect(
        CryptoUtils.aesCtr(input: input, key: key, iv: Uint8List(16)),
        expected,
      );
    });

    test('pbkdf2', () {
      final derivedKey = base64Encode(CryptoUtils.pbkdf2(
        passphrase: 'Password'.codeUnits,
        salt: 'salt'.codeUnits,
        iterations: 50000,
      ));
      expect(
        derivedKey,
        'lZtsDrDdlnt/XH95wCjDn/yXU1EPaAx/Zy+VeEXPuas=',
      );
    });
  });
}
