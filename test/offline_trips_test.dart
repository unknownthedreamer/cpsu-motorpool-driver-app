import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cpsumotorpooldriverapp/services/api_config.dart';
import 'package:cpsumotorpooldriverapp/services/offline_trips.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const email = 'driver@example.test';
  const passphrase = 'local test passphrase';
  final issued = DateTime.utc(2026, 12, 4, 0);
  late DateTime now;
  late OfflineTrips service;

  Map<String, dynamic> snapshot() => {
    'driver_id': 17,
    'driver_name': 'Test driver',
    'issued_at': issued.toIso8601String(),
    'expires_at': issued.add(const Duration(days: 1)).toIso8601String(),
    'trips': [
      {
        'id': 31,
        'vehicle_id': 10,
        'status': 'approved',
        'scheduled_departure': '2026-12-04 08:00:00',
        'offline_grant': 'test fixture',
      },
    ],
  };

  http.Response jsonResponse(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  setUp(() {
    now = issued;
    service = OfflineTrips(clock: () => now);
    final scope = ApiConfig.storageNamespace;
    FlutterSecureStorage.setMockInitialValues({
      '$scope:auth_token': 'local fixture',
      '$scope:role': 'driver',
      '$scope:email': email,
    });
  });

  Future<void> enroll() => http.runWithClient(() async {
    await service.enroll(passphrase);
  }, () => MockClient((_) async => jsonResponse(snapshot())));

  test('first-time unlock requires online enrollment', () async {
    await expectLater(
      service.unlock(passphrase),
      throwsA(isA<OfflineTripException>()),
    );
  });

  test(
    'account-scoped unlock is required and cached authorization expires',
    () async {
      await enroll();
      service.lock();
      await expectLater(
        service.view(email),
        throwsA(isA<OfflineTripException>()),
      );
      await expectLater(
        service.unlock('incorrect passphrase'),
        throwsA(isA<OfflineTripException>()),
      );
      now = issued.add(const Duration(seconds: 10));
      expect(await service.unlock(passphrase), email);
      expect((await service.view(email))['driver_id'], 17);
      now = issued.add(const Duration(days: 1));
      await expectLater(
        service.view(email),
        throwsA(isA<OfflineTripException>()),
      );
    },
  );

  test(
    'all actions persist across restart and sync in order after matching receipts',
    () async {
      await enroll();
      await expectLater(
        service.record(email, 31, 2),
        throwsA(isA<OfflineTripException>()),
      );
      for (final sequence in [1, 2, 3, 4]) {
        await service.record(email, 31, sequence);
        now = now.add(const Duration(minutes: 1));
      }
      service = OfflineTrips(clock: () => now);
      await service.unlock(passphrase);
      final pending = offlineRows((await service.view(email))['queue']);
      expect(pending.map((action) => action['action_id']).toSet().length, 4);
      final sent = <int>[];
      await http.runWithClient(
        service.synchronize,
        () => MockClient((request) async {
          if (request.method == 'POST') {
            final action = jsonDecode(request.body) as OfflineRow;
            sent.add(action['sequence'] as int);
            expect(
              action['occurred_at'],
              pending[sent.length - 1]['occurred_at'],
            );
            return jsonResponse({
              'acknowledged_action_id': action['action_id'],
            }, 201);
          }
          return jsonResponse(
            request.url.path.endsWith('notifications') ? [] : snapshot(),
          );
        }),
      );
      expect(sent, [1, 2, 3, 4]);
      expect(await service.hasPending(), false);
      expect(
        offlineRows(
          (await service.view(email))['confirmed_trips'],
        ).single['trip_id'],
        31,
      );
    },
  );

  test('429 pauses retries and a conflict stays queued for review', () async {
    await enroll();
    await service.record(email, 31, 1);
    var posts = 0;
    await http.runWithClient(
      () async {
        await expectLater(
          service.synchronize(),
          throwsA(isA<OfflineTripException>()),
        );
        now = now.add(const Duration(seconds: 30));
        expect(await service.synchronize(), isNull);
        expect(posts, 1);
        now = now.add(const Duration(seconds: 31));
        await service.synchronize();
      },
      () => MockClient((request) async {
        if (request.method == 'POST') {
          posts++;
          return posts == 1
              ? http.Response('', 429, headers: {'retry-after': '60'})
              : jsonResponse({'message': 'Assignment changed.'}, 409);
        }
        return jsonResponse(
          request.url.path.endsWith('notifications') ? [] : snapshot(),
        );
      }),
    );
    final action = offlineRows((await service.view(email))['queue']).single;
    expect(action['status'], 'review');
    expect(action['review_reason'], 'Assignment changed.');
  });
  test(
    'a revoked session requires online login and preserves the unacknowledged action',
    () async {
      await enroll();
      await service.record(email, 31, 1);
      final row = offlineRows((await service.view(email))['queue']).single;
      await http.runWithClient(() async {
        await expectLater(
          service.synchronize(),
          throwsA(isA<OfflineTripException>()),
        );
      }, () => MockClient((_) async => http.Response('', 401)));
      await expectLater(
        service.view(email),
        throwsA(isA<OfflineTripException>()),
      );
      final storage = FlutterSecureStorage();
      final scope = ApiConfig.storageNamespace;
      await storage.write(key: '$scope:auth_token', value: 'other fixture');
      await storage.write(key: '$scope:role', value: 'driver');
      await storage.write(key: '$scope:email', value: 'other@example.test');
      await expectLater(
        service.unlock(passphrase),
        throwsA(isA<OfflineTripException>()),
      );
      await storage.write(key: '$scope:email', value: email);
      await service.unlock(passphrase);
      expect(
        offlineRows((await service.view(email))['queue']).single['action_id'],
        row['action_id'],
      );
    },
  );

  test('a lost acknowledgement retries the identical action UUID', () async {
    await enroll();
    await service.record(email, 31, 1);
    final ids = <String>[];
    await http.runWithClient(
      () async {
        await expectLater(
          service.synchronize(),
          throwsA(isA<http.ClientException>()),
        );
        expect(await service.hasPending(), true);
        now = now.add(const Duration(seconds: 6));
        await service.synchronize();
      },
      () => MockClient((request) async {
        if (request.method == 'POST') {
          final action = jsonDecode(request.body) as OfflineRow;
          ids.add(action['action_id'] as String);
          if (ids.length == 1) throw http.ClientException('Connection lost');
          return jsonResponse({
            'acknowledged_action_id': ids.last,
            'duplicate': true,
          });
        }
        return jsonResponse(
          request.url.path.endsWith('notifications') ? [] : snapshot(),
        );
      }),
    );
    expect(ids, hasLength(2));
    expect(ids.first, ids.last);
    expect(await service.hasPending(), false);
  });
  test(
    'offline readiness expires without discarding an action or requiring setup again',
    () async {
      expect(await service.isEnrolled(), false);
      expect(await service.readyUntil(), isNull);
      await enroll();
      expect(await service.isEnrolled(), true);
      expect(await service.readyUntil(), issued.add(const Duration(days: 1)));
      await service.record(email, 31, 1);
      now = issued.add(const Duration(days: 1));
      expect(await service.readyUntil(), isNull);
      expect(await service.isEnrolled(), true);
      expect(await service.hasPending(), true);
    },
  );

  test(
    'effective leg statuses reflect all four durable actions and stop at a conflict',
    () async {
      await enroll();
      (String, String) effective(OfflineRow data) => OfflineTrips.effectiveLegs(
        offlineRows(data['trips']).single,
        offlineRows(data['queue']),
      );
      const stages = [
        ('in progress (local)', 'scheduled'),
        ('completed (local)', 'scheduled'),
        ('completed (local)', 'in progress (local)'),
        ('completed (local)', 'completed (local)'),
      ];
      for (var stage = 1; stage <= 4; stage++) {
        await service.record(email, 31, stage);
        expect(effective(await service.view(email)), stages[stage - 1]);
      }
      service = OfflineTrips(clock: () => now);
      await service.unlock(passphrase);
      final data = await service.view(email);
      expect(effective(data), stages.last);
      final queue = offlineRows(data['queue']);
      queue.first['status'] = 'review';
      expect(
        OfflineTrips.effectiveLegs(offlineRows(data['trips']).single, queue),
        ('scheduled', 'scheduled'),
      );
    },
  );
  test(
    'a failed cache refresh preserves the last update and durable pending action',
    () async {
      await enroll();
      await service.record(email, 31, 1);
      final before = await service.view(email);
      now = now.add(const Duration(minutes: 1));
      await http.runWithClient(() async {
        await expectLater(
          service.synchronize(refresh: true),
          throwsA(isA<OfflineTripException>()),
        );
      }, () => MockClient((_) async => http.Response('', 503)));
      final after = await service.view(email);
      expect(after['last_sync_at'], before['last_sync_at']);
      expect(after['queue'], before['queue']);
    },
  );
}
