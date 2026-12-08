import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:http/http.dart' as http;

import 'auth_service.dart';
import 'api_config.dart';

class NotificationService {
  static final inboxChanges = ValueNotifier(0);
  static Future<List<Map<String, dynamic>>> getNotifications() async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Authentication token not found');
    }

    final response = await http.get(
      ApiConfig.apiUri('notifications'),
      headers: {'Accept': 'application/json', 'Authorization': 'Bearer $token'},
    );

    if (response.statusCode != 200) {
      throw Exception('Unable to load notifications');
    }

    final data = jsonDecode(response.body);
    return (data is List ? data : const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  static Future<void> markAsRead(int id) async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Authentication token not found');
    }

    final response = await http.put(
      ApiConfig.apiUri('notifications/$id/read'),
      headers: {'Accept': 'application/json', 'Authorization': 'Bearer $token'},
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Unable to mark notification as read');
    }
    inboxChanges.value++;
  }

  static Future<void> deleteNotification(int id) async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Authentication token not found');
    }
    final response = await http.delete(
      ApiConfig.apiUri('notifications/$id'),
      headers: {'Accept': 'application/json', 'Authorization': 'Bearer $token'},
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Unable to delete notification');
    }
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
      final eventKey = notification['event_key']?.toString() ?? '';
      return notificationTripId == tripId &&
          notification['is_read'] != true &&
          !eventKey.startsWith('trip-action:');
    });

    await Future.wait(
      matchingNotifications.map((notification) {
        final id = int.tryParse(notification['id'].toString());
        return id == null ? Future<void>.value() : markAsRead(id);
      }),
    );
  }
}
