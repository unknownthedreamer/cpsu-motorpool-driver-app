import 'dart:async';
import 'dart:convert';

import 'package:cpsumotorpooldriverapp/services/api_config.dart';
import 'package:cpsumotorpooldriverapp/services/notification_service.dart';
import 'package:cpsumotorpooldriverapp/services/notification_sound_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cpsumotorpooldriverapp/notification_sounds');
  final calls = <MethodCall>[];
  final profile = ApiConfig.storageNamespace;
  var testSession = 0;

  Map<String, dynamic> item(
    int id, {
    String? event,
    String priority = 'normal',
  }) => {'id': id, 'event_key': event, 'priority': priority, 'is_read': false};

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      '$profile:auth_token': 'fixture-${testSession++}',
      '$profile:role': 'driver',
      '$profile:email': 'driver@example.test',
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return call.method == 'post' ? true : null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'account history prevents repeat sound on polls, reconnect, and restart',
    () async {
      var service = NotificationSoundService();
      Future<void> observe(List<Map<String, dynamic>> rows) =>
          service.observeNotifications(
            accountScope: 'driver@example.test',
            notifications: rows,
          );
      await observe([item(1)]);
      expect(calls, isEmpty);
      final newRows = [item(2, event: 'heartbeat:restored'), item(1)];
      await Future.wait([observe(newRows), observe(newRows)]);
      expect(calls.map((call) => call.method), ['play']);
      service = NotificationSoundService();
      await observe([item(3, event: 'heartbeat:restored'), ...newRows]);
      expect(calls, hasLength(1));
      await observe([item(4, event: 'gps-sync:completed'), ...newRows]);
      expect(calls, hasLength(2));
    },
  );

  test(
    'mute, volume, high priority and background handoff are respected',
    () async {
      final service = NotificationSoundService();
      const account = 'driver@example.test';
      Future<void> observe(List<Map<String, dynamic>> rows) => service
          .observeNotifications(accountScope: account, notifications: rows);
      await observe([]);
      await service.savePreferences(
        account,
        const NotificationSoundPreferences(
          highPriorityOnly: true,
          volume: 0.35,
        ),
      );
      await observe([item(1)]);
      expect(calls, isEmpty);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await observe([item(2, priority: 'high')]);
      expect(calls.single.method, 'post');
      expect(calls.single.arguments['volume'], 0.35);
      await service.savePreferences(
        account,
        const NotificationSoundPreferences(enabled: false, volume: 0.35),
      );
      await observe([item(3, priority: 'high')]);
      expect(calls.last.arguments['volume'], 0.0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await observe([item(3), item(2), item(1)]);
      expect(calls, hasLength(2));
    },
  );

  test(
    'blocked background permission leaves the new alert for resume',
    () async {
      final service = NotificationSoundService();
      Future<void> observe(List<Map<String, dynamic>> rows) =>
          service.observeNotifications(
            accountScope: 'driver@example.test',
            notifications: rows,
          );
      await observe([]);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        return call.method == 'post' ? false : null;
      });
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await observe([item(1)]);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await observe([item(1)]);
      await observe([item(1)]);
      expect(calls.map((call) => call.method), ['post', 'play']);
    },
  );

  test(
    'concurrent inbox requests share one response and read invalidates it',
    () async {
      final response = Completer<http.Response>();
      final requested = Completer<void>();
      var gets = 0;
      await http.runWithClient(
        () async {
          final dashboard = NotificationService.getNotifications();
          await requested.future;
          final inbox = NotificationService.getNotifications();
          response.complete(http.Response(jsonEncode([item(1)]), 200));
          final snapshots = await Future.wait([dashboard, inbox]);
          expect(gets, 1);
          snapshots.first.single['is_read'] = true;
          expect(snapshots.last.single['is_read'], false);
          await NotificationService.markAsRead(1);
          expect(
            (await NotificationService.getNotifications()).single['is_read'],
            true,
          );
          expect(gets, 2);
        },
        () => MockClient((request) async {
          if (request.method == 'PUT') return http.Response('{}', 200);
          if (++gets == 1) {
            requested.complete();
            return response.future;
          }
          return http.Response(
            jsonEncode([
              {...item(1), 'is_read': true},
            ]),
            200,
          );
        }),
      );
    },
  );

  test('a rate-limited refresh pauses competing inbox callers', () async {
    var gets = 0;
    await http.runWithClient(
      () async {
        await expectLater(
          NotificationService.getNotifications(),
          throwsStateError,
        );
        await expectLater(
          NotificationService.getNotifications(refresh: true),
          throwsStateError,
        );
        expect(gets, 1);
      },
      () => MockClient((_) async {
        gets++;
        return http.Response('', 429, headers: {'retry-after': '60'});
      }),
    );
  });
  test('iOS foreground uses the same sound channel once', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final service = NotificationSoundService();
    Future<void> observe(List<Map<String, dynamic>> rows) =>
        service.observeNotifications(
          accountScope: 'driver@example.test',
          notifications: rows,
        );
    await observe([]);
    await observe([item(7)]);
    await observe([item(7)]);
    expect(calls.map((call) => call.method), ['play']);
  });
}
