import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_config.dart';
import 'notification_audio_stub.dart'
    if (dart.library.html) 'notification_audio_web.dart';

@immutable
class NotificationSoundPreferences {
  const NotificationSoundPreferences({
    this.enabled = true,
    this.volume = 0.6,
    this.highPriorityOnly = false,
  });

  final bool enabled;
  final double volume;
  final bool highPriorityOnly;

  NotificationSoundPreferences copyWith({
    bool? enabled,
    double? volume,
    bool? highPriorityOnly,
  }) => NotificationSoundPreferences(
    enabled: enabled ?? this.enabled,
    volume: (volume ?? this.volume).clamp(0, 1).toDouble(),
    highPriorityOnly: highPriorityOnly ?? this.highPriorityOnly,
  );
}

class NotificationSoundService {
  static const _android = MethodChannel(
    'cpsumotorpooldriverapp/notification_sounds',
  );
  static final instance = NotificationSoundService();
  static const _prefix = 'notification_sounds_v1';
  static const _historyLimit = 512;

  Future<void> _observations = Future.value();
  NotificationSoundPreferences _preferences =
      const NotificationSoundPreferences();

  NotificationSoundPreferences get preferences => _preferences;

  Future<NotificationSoundPreferences> initializeAccount(String account) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _key(account);
    return _preferences = NotificationSoundPreferences(
      enabled: prefs.getBool('$key.enabled') ?? true,
      volume: (prefs.getDouble('$key.volume') ?? 0.6).clamp(0, 1).toDouble(),
      highPriorityOnly: prefs.getBool('$key.high_priority_only') ?? false,
    );
  }

  Future<void> savePreferences(
    String account,
    NotificationSoundPreferences value,
  ) async {
    _preferences = value;
    final prefs = await SharedPreferences.getInstance();
    final key = _key(account);
    await prefs.setBool('$key.enabled', value.enabled);
    await prefs.setDouble('$key.volume', value.volume);
    await prefs.setBool('$key.high_priority_only', value.highPriorityOnly);
  }

  Future<void> observeNotifications({
    required String accountScope,
    required List<Map<String, dynamic>> notifications,
    Future<bool> Function()? sessionIsCurrent,
  }) {
    final operation = _observations.then((_) async {
      if (sessionIsCurrent != null && !await sessionIsCurrent()) return;
      await _observe(accountScope, notifications, sessionIsCurrent);
    });
    _observations = operation.catchError((Object error) {
      debugPrint('Notification sound observation failed: $error');
    });
    return operation;
  }

  Future<void> _observe(
    String account,
    List<Map<String, dynamic>> notifications,
    Future<bool> Function()? sessionIsCurrent,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final settings = await initializeAccount(account);
    final historyKey = '${_key(account)}.${ApiConfig.storageNamespace}.alerted';
    final saved = prefs.getStringList(historyKey);
    final sorted =
        notifications
            .where((row) => int.tryParse('${row['id']}') != null)
            .toList()
          ..sort(
            (a, b) =>
                int.parse('${b['id']}').compareTo(int.parse('${a['id']}')),
          );
    final rows = sorted.take(_historyLimit);
    final previous = (saved ?? const <String>[]).toSet();
    final fresh = rows
        .where(
          (row) => !previous.contains(_identity(row)) && row['is_read'] != true,
        )
        .toList();
    if (sessionIsCurrent != null && !await sessionIsCurrent()) return;
    final foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (saved != null && fresh.isNotEmpty) {
      final volume =
          settings.enabled &&
              fresh.any(
                (row) =>
                    !settings.highPriorityOnly || row['priority'] == 'high',
              )
          ? settings.volume
          : 0.0;
      if (kIsWeb && volume > 0) {
        try {
          await playNotificationAudio(volume);
        } catch (_) {
          // Browser autoplay may require the user to test the sound first.
          return;
        }
      } else if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              (foreground && defaultTargetPlatform == TargetPlatform.iOS))) {
        try {
          if (!foreground) {
            final posted = await _android.invokeMethod<bool>('post', {
              'volume': volume,
            });
            if (posted != true) return; // Alert when polling resumes instead.
          } else if (volume > 0) {
            await _android.invokeMethod<void>('play', {'volume': volume});
          }
        } on PlatformException catch (error) {
          debugPrint('Notification sound playback failed: ${error.code}');
        } on MissingPluginException {
          // Non-Android builds and widget tests can still update the inbox.
        }
      }
    }
    final identities = {...rows.map(_identity), ...previous};
    final next = identities.take(_historyLimit).toList();
    if (!listEquals(saved, next)) await prefs.setStringList(historyKey, next);
  }

  String _identity(Map<String, dynamic> row) {
    final event = row['event_key']?.toString().trim() ?? '';
    return event.isEmpty ? 'id:${row['id']}' : 'event:$event';
  }

  Future<void> enableAndroidAlerts() => _android.invokeMethod<void>('enable');

  Future<bool> playTestSound(double volume) async {
    try {
      final normalized = volume.clamp(0, 1).toDouble();
      if (kIsWeb) {
        await playNotificationAudio(normalized);
      } else {
        await _android.invokeMethod<void>('play', {'volume': normalized});
      }
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  String _key(String account) {
    final encoded = base64Url.encode(utf8.encode(account.trim().toLowerCase()));
    return '$_prefix.${encoded.replaceAll('=', '')}';
  }
}
