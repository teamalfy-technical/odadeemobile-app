import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Recovers credentials that Android can no longer decrypt after a restore.
/// Other storage failures still propagate to the caller.
class AppSecureStorage {
  const AppSecureStorage();

  static const _storage = FlutterSecureStorage();
  static Future<void>? _recovery;

  Future<T> _read<T>(Future<T> Function() operation, T empty) async {
    if (_recovery != null) await _recovery;
    try {
      return await operation();
    } on PlatformException catch (error) {
      final details = '${error.code} ${error.message} ${error.details}';
      final cannotDecrypt = details.contains('BAD_DECRYPT') ||
          details.contains('BadPaddingException') ||
          details.contains('Failed to unwrap key') ||
          details.contains('AEADBadTagException');
      if (kIsWeb ||
          defaultTargetPlatform != TargetPlatform.android ||
          !cannotDecrypt) {
        rethrow;
      }
      // All saved session and biometric values share the same encryption key.
      // None can be trusted once that key no longer decrypts the stored data.
      final recovery = _recovery ??= _storage.deleteAll();
      try {
        await recovery;
      } finally {
        if (identical(_recovery, recovery)) _recovery = null;
      }
      return empty;
    }
  }

  Future<String?> read({required String key}) =>
      _read(() => _storage.read(key: key), null);

  Future<Map<String, String>> readAll() =>
      _read(_storage.readAll, <String, String>{});

  Future<void> write({required String key, required String? value}) async {
    if (_recovery != null) await _recovery;
    await _storage.write(key: key, value: value);
  }

  Future<void> delete({required String key}) => _storage.delete(key: key);
  Future<void> deleteAll() => _storage.deleteAll();
}
