import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:odadee/services/app_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const storage = AppSecureStorage();
  final calls = <String>[];
  var failure = true;
  var errorDetails = 'javax.crypto.BadPaddingException: BAD_DECRYPT';

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls.clear();
    failure = true;
    errorDetails = 'javax.crypto.BadPaddingException: BAD_DECRYPT';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'deleteAll') {
        failure = false;
        return null;
      }
      if (failure) {
        throw PlatformException(
          code: 'Exception encountered',
          message: call.method,
          details: errorDetails,
        );
      }
      return call.method == 'readAll' ? <String, String>{} : null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('clears unreadable Android credentials and allows a fresh login',
      () async {
    expect(await storage.read(key: 'device_id'), isNull);
    await storage.write(key: 'device_id', value: 'new-device');
    expect(calls, ['read', 'deleteAll', 'write']);
  });

  test('recovers biometric readAll as an empty store', () async {
    expect(await storage.readAll(), isEmpty);
    expect(calls, ['readAll', 'deleteAll']);
  });

  test('preserves credentials for unrelated failures', () async {
    errorDetails = 'Storage unavailable';
    await expectLater(
        storage.read(key: 'device_id'), throwsA(isA<PlatformException>()));
    expect(calls, ['read']);
  });

  test('does not reset storage on other platforms', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await expectLater(
        storage.read(key: 'device_id'), throwsA(isA<PlatformException>()));
    expect(calls, ['read']);
  });
}
