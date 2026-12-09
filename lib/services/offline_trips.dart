import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'api_config.dart';
import 'auth_service.dart';
import 'notification_service.dart';
import 'time_format.dart';

typedef OfflineRow = Map<String, dynamic>;

List<OfflineRow> offlineRows(Object? value) =>
    value is List ? value.whereType<Map>().map(OfflineRow.from).toList() : [];

class OfflineTripException implements Exception {
  const OfflineTripException(this.message, [this.status]);
  final String message;
  final int? status;

  @override
  String toString() => message;
}

String _derive(List<String> input) {
  final hmac = Hmac(sha256, utf8.encode(input[0]));
  var previous = hmac.convert([...base64Decode(input[1]), 0, 0, 0, 1]).bytes;
  final result = List<int>.from(previous);
  for (var i = 1; i < 120000; i++) {
    previous = hmac.convert(previous).bytes;
    for (var j = 0; j < result.length; j++) {
      result[j] ^= previous[j];
    }
  }
  return base64Encode(result);
}

class OfflineTrips {
  OfflineTrips({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
    DateTime Function()? clock,
  }) : _storage = storage,
       _clock = clock ?? DateTime.now;

  static final instance = OfflineTrips();
  final FlutterSecureStorage _storage;
  final DateTime Function() _clock;
  Future<void> _tail = Future.value();
  DateTime? _retryAt;
  DateTime? _refreshAt;
  int _retrySeconds = 5;
  String? _unlockedToken;
  String? _unlockedAccount;
  Future<OfflineRow?>? _syncOperation;

  void lock() {
    _unlockedToken = null;
    _unlockedAccount = null;
  }

  static const actions = {
    1: 'Start Trip',
    2: 'Arrived',
    3: 'Start Return',
    4: 'Complete Trip',
  };

  Future<T> _serial<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<String?> _account() async {
    final email = await AuthService.getEmail();
    return await AuthService.getRole() == 'driver' &&
            email != null &&
            email.trim().isNotEmpty &&
            await AuthService.getToken() != null
        ? email.trim().toLowerCase()
        : null;
  }

  String _key(String email) =>
      '${ApiConfig.storageNamespace}:offline-v1:${sha256.convert(utf8.encode(email))}';

  Future<OfflineRow?> _read(String email) async {
    final raw = await _storage.read(key: _key(email));
    return raw == null ? null : jsonDecode(raw) as OfflineRow;
  }

  Future<void> _save(String email, OfflineRow data) async {
    if (await _account() != email) {
      throw const OfflineTripException('The signed-in account changed.');
    }
    await _storage.write(key: _key(email), value: jsonEncode(data));
  }

  static List<int> _random(int length) {
    final random = Random.secure();
    return List.generate(length, (_) => random.nextInt(256));
  }

  static String _uuid() {
    final bytes = _random(16);
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<dynamic> _request(
    String path,
    String token, [
    OfflineRow? body,
  ]) async {
    final headers = {
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
      if (body != null) 'Content-Type': 'application/json',
    };
    final uri = ApiConfig.apiUri(path);
    final response =
        await (body == null
                ? http.get(uri, headers: headers)
                : http.post(uri, headers: headers, body: jsonEncode(body)))
            .timeout(const Duration(seconds: 10));
    if (await AuthService.getToken() != token) {
      throw const OfflineTripException('The signed-in session changed.', 401);
    }
    if (response.statusCode == 429) {
      final retry = int.tryParse(response.headers['retry-after'] ?? '');
      if (retry != null && retry > 0) {
        _retryAt = _clock().add(Duration(seconds: retry));
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      String? detail;
      if ([409, 422].contains(response.statusCode)) {
        try {
          final json = jsonDecode(response.body);
          if (json is Map && json['message'] is String) {
            detail = json['message'];
          }
        } on FormatException {
          // Keep status even if a proxy returned a non-JSON error.
        }
      }
      throw OfflineTripException(
        detail ?? 'Server request failed (${response.statusCode}).',
        response.statusCode,
      );
    }
    return jsonDecode(response.body);
  }

  Future<void> cacheCompletedTrips(List<OfflineRow> trips, String token) =>
      _serial(() async {
        final email = await _account();
        if (email == null || await AuthService.getToken() != token) return;
        final data = await _read(email);
        if (data == null || await AuthService.getToken() != token) return;
        final history = offlineRows(data['confirmed_trips']);
        for (final trip in trips.reversed) {
          if (trip['status'] != 'completed' || trip['id'] is! int) continue;
          _rememberCompletion(history, trip['id'] as int, trip);
        }
        data['confirmed_trips'] = history;
        await _save(email, data);
      });

  static void _rememberCompletion(
    List<OfflineRow> history,
    int id,
    OfflineRow trip, {
    Object? occurred,
  }) {
    final movements = offlineRows(trip['movements']);
    final outbound = movements
        .where((row) => row['movement_no'] == 1)
        .firstOrNull;
    final returning = movements
        .where((row) => row['movement_no'] == 2)
        .firstOrNull;
    final vehicle = trip['vehicle'];
    final prior = history.where((row) => row['trip_id'] == id).firstOrNull;
    history.removeWhere((row) => row['trip_id'] == id);
    history.add({
      ...?prior,
      'trip_id': id,
      if (trip['destination'] != null) 'destination': trip['destination'],
      if (trip['purpose'] != null) 'purpose': trip['purpose'],
      if (vehicle is Map) 'vehicle': vehicle['name'] ?? vehicle['plate_no'],
      if (outbound?['actual_departure_at'] != null)
        'started_at': outbound?['actual_departure_at'],
      if ((occurred ?? returning?['actual_arrival_at']) case final Object time)
        'occurred_at': time,
    });
    if (history.length > 20) history.removeAt(0);
  }

  Future<bool> isEnrolled() async {
    final email = await _account();
    return email != null && await _read(email) != null;
  }

  Future<DateTime?> readyUntil() async {
    final email = await _account();
    final data = email == null ? null : await _read(email);
    if (data == null) return null;
    try {
      _requireValid(data);
      return DateTime.parse(data['expires_at'] as String);
    } on OfflineTripException {
      return null;
    }
  }

  static (String, String) effectiveLegs(
    OfflineRow trip,
    Iterable<OfflineRow> queue,
  ) {
    final movements = offlineRows(trip['movements']);
    final outbound = movements
        .where((row) => row['movement_no'] == 1)
        .firstOrNull;
    final returning = movements
        .where((row) => row['movement_no'] == 2)
        .firstOrNull;
    var out = outbound?['status']?.toString() ?? 'scheduled';
    var back = returning?['status']?.toString() ?? 'scheduled';
    for (final action in queue.where((row) => row['trip_id'] == trip['id'])) {
      if (action['status'] == 'review') break;
      switch (action['sequence']) {
        case 1:
          out = 'in progress (local)';
        case 2:
          out = 'completed (local)';
        case 3:
          back = 'in progress (local)';
        case 4:
          back = 'completed (local)';
      }
    }
    return (out, back);
  }

  Future<String> enroll(String passphrase) => _serial(() async {
    if (passphrase.trim().length < 10) {
      throw const OfflineTripException(
        'Use an offline passphrase of at least 10 characters.',
      );
    }
    final email = await _account();
    final token = await AuthService.getToken();
    if (email == null || token == null) {
      throw const OfflineTripException(
        'Sign in online to enable offline access.',
      );
    }
    final fresh =
        await _request('my-trips/offline-snapshot', token) as OfflineRow;
    final old = await _read(email);
    final sameDriver = old?['driver_id'] == fresh['driver_id'];
    if (old != null && !sameDriver && offlineRows(old['queue']).isNotEmpty) {
      throw const OfflineTripException(
        'Existing pending actions belong to a different driver identity.',
      );
    }
    final salt = base64Encode(_random(24));
    final verifier = await compute(_derive, [passphrase, salt]);
    await _save(email, {
      ...fresh,
      'salt': salt,
      'verifier': verifier,
      'failures': 0,
      'queue': sameDriver ? (old?['queue'] ?? []) : [],
      'confirmed_actions': sameDriver ? (old?['confirmed_actions'] ?? []) : [],
      'confirmed_trips': sameDriver ? (old?['confirmed_trips'] ?? []) : [],
      'notifications': sameDriver ? (old?['notifications'] ?? []) : [],
      'last_sync_at': fresh['issued_at'],
    });
    _unlockedAccount = email;
    _unlockedToken = token;
    return email;
  });

  Future<String> unlock(String passphrase) => _serial(() async {
    final email = await _account();
    final token = await AuthService.getToken();
    final data = email == null ? null : await _read(email);
    if (email == null || data == null) {
      throw const OfflineTripException(
        'Offline access must be enabled while signed in online.',
      );
    }
    _requireValid(data);
    final now = _clock().toUtc();
    final retry = DateTime.tryParse('${data['unlock_after']}');
    if (retry != null && now.isBefore(retry)) {
      throw const OfflineTripException(
        'Too many attempts. Wait before trying again.',
      );
    }
    final candidate = await compute(_derive, [
      passphrase,
      data['salt'] as String,
    ]);
    final expected = data['verifier'] as String;
    var different = candidate.length ^ expected.length;
    for (var i = 0; i < min(candidate.length, expected.length); i++) {
      different |= candidate.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    if (different != 0) {
      final failures = (data['failures'] as int? ?? 0) + 1;
      data['failures'] = failures;
      data['unlock_after'] = now
          .add(Duration(seconds: min(300, failures * 5)))
          .toIso8601String();
      await _save(email, data);
      throw const OfflineTripException('Incorrect offline passphrase.');
    }
    data['failures'] = 0;
    data.remove('unlock_after');
    await _save(email, data);
    _unlockedAccount = email;
    _unlockedToken = token;
    return email;
  });

  void _requireValid(OfflineRow data) {
    final now = _clock().toUtc();
    final issued = DateTime.tryParse('${data['issued_at']}');
    final expires = DateTime.tryParse('${data['expires_at']}');
    if (issued == null ||
        expires == null ||
        now.isBefore(issued.subtract(const Duration(seconds: 30))) ||
        !now.isBefore(expires)) {
      throw const OfflineTripException(
        'Offline authorization expired. Sign in online to refresh.',
      );
    }
  }

  Future<OfflineRow> view(String account) async {
    if (_unlockedAccount != account ||
        _unlockedToken == null ||
        await AuthService.getToken() != _unlockedToken ||
        await _account() != account) {
      throw const OfflineTripException('Account is locked.');
    }
    final data = await _read(account);
    if (data == null) {
      throw const OfflineTripException('Offline access is unavailable.');
    }
    _requireValid(data);
    return data;
  }

  Future<(bool, bool)> queueStatus() async {
    final email = await _account();
    final queue = email == null
        ? <OfflineRow>[]
        : offlineRows((await _read(email))?['queue']);
    return (
      queue.isNotEmpty,
      queue.any((action) => action['status'] == 'review'),
    );
  }

  Future<bool> hasPending() async => (await queueStatus()).$1;

  static int? next(OfflineRow trip, Iterable<OfflineRow> queue) {
    final id = trip['id'];
    final actions = queue.where((item) => item['trip_id'] == id).toList();
    if (actions.any((item) => item['status'] == 'review')) return null;
    if (actions.isNotEmpty) {
      final last = actions.last['sequence'] as int;
      return last < 4 ? last + 1 : null;
    }
    if (['approved', 'scheduled'].contains(trip['status'])) return 1;
    if (trip['status'] != 'active') return null;
    final movements = offlineRows(trip['movements']);
    final outbound = movements
        .where((row) => row['movement_no'] == 1)
        .firstOrNull;
    final back = movements.where((row) => row['movement_no'] == 2).firstOrNull;
    if (outbound?['status'] == 'active') return 2;
    if (outbound?['status'] == 'completed' && back?['status'] == 'scheduled') {
      return 3;
    }
    if (back?['status'] == 'active') return 4;
    return null;
  }

  Future<void> record(String email, int tripId, int sequence) =>
      _serial(() async {
        final data = await view(email);
        final trips = offlineRows(data['trips']);
        final trip = trips.where((row) => row['id'] == tripId).firstOrNull;
        final queue = offlineRows(data['queue']);
        if (trip == null ||
            trip['offline_grant'] is! String ||
            next(trip, queue) != sequence) {
          throw const OfflineTripException(
            'This action is not eligible on the cached trip.',
          );
        }
        final now = _clock().toUtc();
        if (sequence == 1) {
          final unavailable = departureUnavailable(trip, now);
          if (unavailable != null) throw OfflineTripException(unavailable);
          for (final other in trips.where((row) => row['id'] != tripId)) {
            final stage = next(other, queue);
            final last = queue
                .where((item) => item['trip_id'] == other['id'])
                .lastOrNull;
            if (last?['sequence'] != 4 &&
                (other['status'] == 'active' ||
                    (stage != null && stage > 1) ||
                    last != null)) {
              throw const OfflineTripException(
                'Finish or resolve the other active trip first.',
              );
            }
          }
        }
        final prior = queue.where((row) => row['trip_id'] == tripId).lastOrNull;
        if (prior != null &&
            now.isBefore(DateTime.parse(prior['occurred_at'] as String))) {
          throw const OfflineTripException(
            'Device time moved backwards. Check the clock.',
          );
        }
        queue.add({
          'action_id': _uuid(),
          'driver_id': data['driver_id'],
          'trip_id': tripId,
          'vehicle_id': trip['vehicle_id'],
          'sequence': sequence,
          'action_type': actions[sequence],
          'occurred_at': now.toIso8601String(),
          'grant': trip['offline_grant'],
          'status': 'pending',
        });
        data['queue'] = queue;
        await _save(email, data);
      });

  static DateTime? scheduledTime(Object? value) =>
      PhilippineTime.parseInstant(value);

  static String? departureUnavailable(OfflineRow trip, DateTime now) =>
      PhilippineTime.startUnavailable(PhilippineTime.tripDeparture(trip), now);

  Future<OfflineRow?> synchronize({bool refresh = false}) =>
      _syncOperation ??= _serial(
        () => _synchronize(refresh),
      ).whenComplete(() => _syncOperation = null);

  Future<OfflineRow?> _synchronize(bool refresh) async {
    final email = await _account();
    if (email == null) return null;
    final data = await _read(email);
    final token = await AuthService.getToken();
    if (data == null || token == null) return null;
    if (_retryAt?.isAfter(_clock()) == true ||
        (!refresh && _refreshAt?.isAfter(_clock()) == true)) {
      return null;
    }
    try {
      final fresh =
          await _request('my-trips/offline-snapshot', token) as OfflineRow;
      if (fresh['driver_id'] != data['driver_id']) {
        throw const OfflineTripException(
          'Driver identity changed. Sign in again.',
          403,
        );
      }
      final queue = offlineRows(data['queue']);
      final confirmed = offlineRows(data['confirmed_trips']);
      final confirmedActions = offlineRows(data['confirmed_actions']);
      final originalQueueLength = queue.length;
      while (queue.isNotEmpty && queue.first['status'] != 'review') {
        final action = queue.first;
        try {
          final receipt =
              await _request(
                    'my-trips/${action['trip_id']}/offline-actions',
                    token,
                    OfflineRow.from(action)
                      ..remove('status')
                      ..remove('review_reason'),
                  )
                  as OfflineRow;
          if (receipt['acknowledged_action_id'] != action['action_id']) {
            throw const OfflineTripException(
              'Server acknowledgement did not match. Retry required.',
            );
          }
          if (action['sequence'] == 4) {
            final cachedTrip = offlineRows(
              data['trips'],
            ).where((row) => row['id'] == action['trip_id']).firstOrNull;
            _rememberCompletion(
              confirmed,
              action['trip_id'] as int,
              cachedTrip ?? {},
              occurred: action['occurred_at'],
            );
          }
          final acceptedTrip = receipt['trip'];
          if (acceptedTrip is Map) {
            final trips = offlineRows(data['trips']);
            for (var index = 0; index < trips.length; index++) {
              if (trips[index]['id'] == action['trip_id']) {
                trips[index] = {
                  ...trips[index],
                  ...OfflineRow.from(acceptedTrip),
                };
                break;
              }
            }
            data['trips'] = trips;
          }
          confirmedActions.add({
            'trip_id': action['trip_id'],
            'sequence': action['sequence'],
            'occurred_at': action['occurred_at'],
            'receipt_at': receipt['received_at'],
            'synchronized_at': _clock().toUtc().toIso8601String(),
          });
          if (confirmedActions.length > 20) confirmedActions.removeAt(0);
          data['confirmed_actions'] = confirmedActions;
          queue.removeAt(0);
          data['queue'] = queue;
          data['confirmed_trips'] = confirmed;
          await _save(email, data);
        } on OfflineTripException catch (e) {
          if (![404, 409, 422].contains(e.status)) rethrow;
          action['status'] = 'review';
          action['review_reason'] = e.message;
          data['queue'] = queue;
          await _save(email, data);
          break;
        }
      }
      final snapshot = queue.length == originalQueueLength
          ? fresh
          : await _request('my-trips/offline-snapshot', token) as OfflineRow;
      // Preserve cached context for queued actions even if a trip was reassigned.
      final trips = offlineRows(snapshot['trips']);
      for (final trip in offlineRows(data['trips'])) {
        if (queue.any((action) => action['trip_id'] == trip['id']) &&
            !trips.any((row) => row['id'] == trip['id'])) {
          trips.add({...trip, 'offline_grant': null});
        }
      }
      data.addAll(snapshot);
      data['trips'] = trips;
      data['queue'] = queue;
      data['confirmed_trips'] = confirmed;
      data['last_sync_at'] = _clock().toUtc().toIso8601String();
      await _save(email, data);
      try {
        final notifications = await NotificationService.getNotifications(
          refresh: queue.length != originalQueueLength,
        );
        data['notifications'] = offlineRows(notifications)
            .take(40)
            .map(
              (row) => {
                'message': row['message'],
                'created_at': row['created_at'],
              },
            )
            .toList();
        await _save(email, data);
      } on OfflineTripException catch (e) {
        if (e.status == 401 || e.status == 403) rethrow;
      } on TimeoutException {
        // Trip receipts have already been persisted.
      } on Exception {
        // Cached notifications remain available after a transient inbox failure.
      } on StateError {
        // The inbox is independent of trip action synchronization.
      }
      _refreshAt = _clock().add(const Duration(seconds: 45));
      _retryAt = null;
      _retrySeconds = 5;
      return data;
    } catch (error) {
      if (error is OfflineTripException && [401, 403].contains(error.status)) {
        if (await AuthService.getToken() == token) await AuthService.logout();
      }
      final nextRetry = _clock().add(Duration(seconds: _retrySeconds));
      if (_retryAt == null || _retryAt!.isBefore(nextRetry)) {
        _retryAt = nextRetry;
      }
      _retrySeconds = min(120, _retrySeconds * 2);
      rethrow;
    }
  }

  Future<OfflineRow> tracking(int tripId) async {
    final token = await AuthService.getToken();
    if (token == null) {
      throw const OfflineTripException('Please sign in again.');
    }
    return await _request('my-trips/$tripId/tracking', token) as OfflineRow;
  }
}
