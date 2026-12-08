import 'dart:async';

import 'package:cpsumotorpooldriverapp/services/notification_sound_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'driver alerts in one refresh play sequentially and only once',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      final started = Completer<void>();
      final finishFirst = Completer<void>();
      var calls = 0;
      const channel = MethodChannel(
        'cpsumotorpooldriverapp/notification_sounds',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'play');
        calls++;
        if (calls == 1) {
          started.complete();
          await finishFirst.future;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final service = NotificationSoundService();
      const account = 'driver@example.test';
      await service.observeNotifications(
        accountScope: account,
        notifications: [],
      );
      final notifications = [
        {
          'id': 1,
          'event_key': 'trip-action:1:outbound-started:1',
          'is_read': false,
        },
        {
          'id': 2,
          'event_key': 'trip-action:1:outbound-arrived:1',
          'is_read': false,
        },
        {
          'id': 3,
          'event_key': 'trip-action:1:return-started:1',
          'is_read': true,
        },
      ];
      final delivery = service.observeNotifications(
        accountScope: account,
        notifications: notifications,
      );
      await started.future;
      expect(calls, 1);
      finishFirst.complete();
      await delivery;
      expect(calls, 2);
      await service.observeNotifications(
        accountScope: account,
        notifications: notifications,
      );
      expect(calls, 2);
    },
  );
}
