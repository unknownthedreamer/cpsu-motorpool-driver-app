import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:http/http.dart' as http;

import 'auth_service.dart';
import 'api_config.dart';
import 'notification_sound_service.dart';

class NotificationService {
  static final inboxChanges = ValueNotifier(0);
  static const _reuseFor = Duration(seconds: 5);
  static const _timeout = Duration(seconds: 10);
  static String? _snapshotToken;
  static List<Map<String, dynamic>>? _snapshot;
  static DateTime? _fetchedAt;
  static DateTime? _retryAt;
  static Future<List<Map<String, dynamic>>>? _loading;
  static int _revision = 0;

  static Future<List<Map<String, dynamic>>> getNotifications({
    bool refresh = false,
  }) async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw StateError('Authentication token not found');
    }
    if (_snapshotToken != token) {
      _snapshotToken = token;
      _snapshot = null;
      _fetchedAt = null;
      _retryAt = null;
      _loading = null;
      _revision++;
    }
    final now = DateTime.now();
    if (_retryAt?.isAfter(now) == true) {
      throw StateError('Notification polling paused. Try again shortly.');
    }
    final loading = _loading;
    if (loading != null) return _copy(await loading);
    final snapshot = _snapshot;
    final fetchedAt = _fetchedAt;
    if (!refresh &&
        snapshot != null &&
        fetchedAt != null &&
        now.difference(fetchedAt) < _reuseFor) {
      return _copy(snapshot);
    }
    final request = _fetch(token, _revision);
    _loading = request;
    try {
      return _copy(await request);
    } finally {
      if (identical(_loading, request)) _loading = null;
    }
  }

  static List<Map<String, dynamic>> _copy(List<Map<String, dynamic>> rows) =>
      rows.map((row) => Map<String, dynamic>.of(row)).toList();

  static Future<List<Map<String, dynamic>>> _fetch(
    String token,
    int revision,
  ) async {
    final response = await http
        .get(
          ApiConfig.apiUri('notifications'),
          headers: {
            'Accept': 'application/json',
            'Authorization': 'Bearer $token',
          },
        )
        .timeout(_timeout);
    if (await AuthService.getToken() != token) {
      throw StateError('The signed-in session changed.');
    }
    if (response.statusCode == 429) {
      final retry = int.tryParse(response.headers['retry-after'] ?? '') ?? 30;
      _retryAt = DateTime.now().add(Duration(seconds: retry > 0 ? retry : 1));
    }
    if (response.statusCode != 200) {
      throw StateError(
        'Unable to load notifications (HTTP ${response.statusCode})',
      );
    }
    final data = jsonDecode(response.body);
    if (data is! List) {
      throw const FormatException('Invalid notification inbox');
    }
    final rows = data.whereType<Map>().map(Map<String, dynamic>.from).toList();
    if (revision != _revision) {
      throw StateError('Notification inbox changed while it was loading.');
    }
    _snapshot = rows;
    _fetchedAt = DateTime.now();
    final account = await AuthService.getNotificationAccountScope();
    if (account != null && account.isNotEmpty) {
      unawaited(
        NotificationSoundService.instance
            .observeNotifications(
              accountScope: account,
              notifications: rows,
              sessionIsCurrent: () async =>
                  await AuthService.getToken() == token &&
                  revision == _revision,
            )
            .catchError((Object _) {}),
      );
    }
    return rows;
  }

  static void _invalidate() {
    _revision++;
    _fetchedAt = null;
    _loading = null;
  }

  static Future<void> markAsRead(int id) async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Authentication token not found');
    }

    final response = await http
        .put(
          ApiConfig.apiUri('notifications/$id/read'),
          headers: {
            'Accept': 'application/json',
            'Authorization': 'Bearer $token',
          },
        )
        .timeout(_timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Unable to mark notification as read');
    }
    _invalidate();
    inboxChanges.value++;
  }

  static Future<void> deleteNotification(int id) async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Authentication token not found');
    }
    final response = await http
        .delete(
          ApiConfig.apiUri('notifications/$id'),
          headers: {
            'Accept': 'application/json',
            'Authorization': 'Bearer $token',
          },
        )
        .timeout(_timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Unable to delete notification');
    }
    _invalidate();
    inboxChanges.value++;
  }

  static Future<int> getUnreadCount() async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Authentication token not found');
    }

    final response = await http.get(
      ApiConfig.apiUri('notifications/unread-count'),
      headers: {'Accept': 'application/json', 'Authorization': 'Bearer $token'},
    );

    if (response.statusCode != 200) {
      throw Exception('Unable to load unread notification count');
    }

    final data = jsonDecode(response.body);
    return data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
  }

  static Future<void> markTripNotificationsAsRead(String tripId) async {
    final notifications = await getNotifications();
    final matchingNotifications = notifications.where((notification) {
      final notificationTripId = notification['trip_id']?.toString();
      return notificationTripId == tripId &&
          notification['is_read'] != true &&
          !(notification['event_key']?.toString().startsWith('trip-action:') ??
              false);
    });

    await Future.wait(
      matchingNotifications.map((notification) {
        final id = int.tryParse(notification['id'].toString());
        return id == null ? Future<void>.value() : markAsRead(id);
      }),
    );
  }
}
