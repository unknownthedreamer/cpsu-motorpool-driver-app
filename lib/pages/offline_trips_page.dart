import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/offline_trips.dart';

enum OfflineCacheState {
  checking('Checking connection'),
  fresh('Driver app connected'),
  offline('Offline Mode', 'Cached trips may be outdated while offline.'),
  refreshFailed(
    'Cache refresh failed',
    'Showing the last saved trips. Retrying automatically.',
  );

  const OfflineCacheState(this.label, [this.warning]);
  final String label;
  final String? warning;
}

class OfflineTripsPage extends StatefulWidget {
  const OfflineTripsPage({
    super.key,
    this.allowEnrollment = false,
    this.setupOnly = false,
    this.initiallyOffline = false,
  });

  final bool allowEnrollment;
  final bool setupOnly;
  final bool initiallyOffline;

  @override
  State<OfflineTripsPage> createState() => _OfflineTripsPageState();
}

class _OfflineTripsPageState extends State<OfflineTripsPage>
    with WidgetsBindingObserver {
  final _service = OfflineTrips.instance;
  final _passphrase = TextEditingController();
  Timer? _timer;
  String? _account;
  OfflineRow? _data;
  OfflineRow? _tracking;
  int? _trackedTrip;
  String? _message;
  bool _enrolled = true;
  bool _checkingEnrollment = false;
  bool _busy = false;
  bool _syncing = false;
  bool _foreground = true;
  OfflineCacheState _cacheState = OfflineCacheState.checking;
  bool get _offline => _cacheState == OfflineCacheState.offline;

  @override
  void initState() {
    super.initState();
    if (widget.initiallyOffline) _cacheState = OfflineCacheState.offline;
    WidgetsBinding.instance.addObserver(this);
    if (widget.allowEnrollment) {
      _checkingEnrollment = true;
      unawaited(_checkEnrollment());
    }
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _sync());
  }

  Future<void> _checkEnrollment() async {
    try {
      final enrolled = await _service.isEnrolled();
      if (mounted) setState(() => _enrolled = enrolled);
    } catch (_) {
      if (mounted) setState(() => _message = 'Could not read secure storage.');
    } finally {
      if (mounted) setState(() => _checkingEnrollment = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) unawaited(_sync());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _passphrase.dispose();
    _service.lock();
    super.dispose();
  }

  bool get _creating => widget.allowEnrollment && !_enrolled;

  Future<void> _run(Future<void> Function() operation) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await operation();
    } on OfflineTripException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _message = 'Could not complete this action. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() => _run(() async {
    final passphrase = _passphrase.text;
    final account = _creating
        ? await _service.enroll(passphrase)
        : await _service.unlock(passphrase);
    if (!mounted) {
      _service.lock();
      return;
    }
    if (widget.setupOnly) {
      Navigator.of(context).pop();
      return;
    }
    final data = await _service.view(account);
    if (!mounted) return;
    _passphrase.clear();
    setState(() {
      _account = account;
      _data = data;
      _enrolled = true;
    });
    unawaited(_sync(refresh: true));
  });

  Future<void> _record(int trip, int sequence) => _run(() async {
    final account = _account!;
    await _service.record(account, trip, sequence);
    final data = await _service.view(account);
    if (!mounted) return;
    setState(() => _data = data);
    unawaited(_sync());
  });

  Future<void> _sync({bool refresh = false}) async {
    final account = _account;
    if (account == null || _syncing || !_foreground) return;
    _syncing = true;
    try {
      final result = await _service.synchronize(refresh: refresh);
      if (result != null && mounted) {
        setState(() {
          _cacheState = OfflineCacheState.fresh;
          _message = null;
        });
        if (_trackedTrip case final int trip) await _showTracking(trip);
      }
    } on OfflineTripException catch (error) {
      if (!mounted) return;
      if (error.status == 401 || error.status == 403) {
        Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false);
        return;
      }
      setState(() {
        _cacheState = OfflineCacheState.refreshFailed;
        _message = error.status == 429
            ? 'Sync paused by the server. It will retry automatically.'
            : error.message;
      });
    } on TimeoutException {
      if (mounted) setState(() => _cacheState = OfflineCacheState.offline);
    } on http.ClientException {
      if (mounted) setState(() => _cacheState = OfflineCacheState.offline);
    } catch (_) {
      if (mounted) {
        setState(() => _cacheState = OfflineCacheState.refreshFailed);
      }
    } finally {
      _syncing = false;
      if (mounted) {
        try {
          final data = await _service.view(account);
          if (mounted) setState(() => _data = data);
        } on OfflineTripException catch (error) {
          if (mounted) {
            setState(() {
              _data = null;
              _tracking = null;
              _trackedTrip = null;
              _message = error.message;
            });
          }
        }
      }
    }
  }

  Future<void> _showTracking(int trip) async {
    if (!mounted) return;
    setState(() {
      _trackedTrip = trip;
      _tracking = null;
    });
    try {
      final data = await _service.tracking(trip);
      if (mounted && _trackedTrip == trip) setState(() => _tracking = data);
    } catch (_) {
      // The tracker status remains unavailable until an authenticated response.
    }
  }

  String _time(Object? value) {
    final parsed = DateTime.tryParse('$value');
    if (parsed == null) return 'Unknown';
    final local = parsed.toUtc().add(const Duration(hours: 8));
    return "${local.toIso8601String().substring(0, 16).replaceFirst('T', ' ')} PHT";
  }

  Widget _trackerDetails() {
    final data = _tracking;
    final trackers = offlineRows(data?['trackers']);
    final completed = offlineRows(
      _data?['confirmed_trips'],
    ).where((trip) => trip['trip_id'] == _trackedTrip).firstOrNull;
    final tripCompletedAt = DateTime.tryParse('${completed?['occurred_at']}');
    final allUploaded =
        _cacheState == OfflineCacheState.fresh &&
        trackers.isNotEmpty &&
        trackers.every((tracker) {
          final sync = tracker['sync'];
          final gateway = tracker['gateway_report'];
          final transferCompletedAt = sync is Map
              ? DateTime.tryParse('${sync['completed_at']}')
              : null;
          return sync is Map &&
              tripCompletedAt != null &&
              transferCompletedAt != null &&
              !transferCompletedAt.isBefore(tripCompletedAt) &&
              sync['status'] == 'completed' &&
              sync['pending'] == 0 &&
              sync['reported_pending_stale'] != true &&
              (sync['reported_pending'] == null ||
                  sync['reported_pending'] == 0) &&
              (gateway == null ||
                  (gateway is Map &&
                      gateway['stale'] == false &&
                      gateway['pending_count'] == 0));
        });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (data == null || _offline)
          const Text('Tracker status unavailable')
        else ...[
          Text('Latest GPS: ${_time(data['latest_gps_at'])}'),
          Text(
            data['gps_recent'] == true
                ? 'GPS is recent'
                : 'GPS is outdated or unavailable',
          ),
          for (final tracker in trackers)
            ListTile(
              title: Text(
                "${tracker['device_id']} · ${tracker['availability_status']}",
              ),
              subtitle: Text(
                "Heartbeat: ${_time(tracker['last_heartbeat_received_at'])}\n"
                "Transfer: ${(tracker['sync'] as Map?)?['status'] ?? 'Unknown'} · "
                "Pending GPS: ${(tracker['sync'] as Map?)?['pending'] ?? 'Unknown'} · "
                "Method: ${(tracker['sync'] as Map?)?['method'] ?? 'Unknown'}",
              ),
            ),
        ],
        Text(
          allUploaded
              ? 'Latest reported transfer is complete. Check the tracker before powering it off.'
              : 'Leave the tracker powered on until GPS upload is confirmed.',
        ),
      ],
    );
  }

  String? _departureReminder(OfflineRow trip, Iterable<OfflineRow> queue) {
    if (!_offline || OfflineTrips.next(trip, queue) != 1) return null;
    final scheduled = OfflineTrips.scheduledTime(trip['scheduled_departure']);
    if (scheduled == null) return null;
    final remaining = scheduled.difference(DateTime.now().toUtc());
    if (remaining.inMinutes >= 0 &&
        remaining.inMinutes <= 15 &&
        !remaining.isNegative) {
      return 'Offline reminder: departure is coming up.';
    }
    if (remaining.inMinutes <= -5 && remaining.inHours >= -3) {
      return 'Offline reminder: scheduled departure passed. Record Start Trip if you are leaving.';
    }
    return null;
  }

  String _tripDetails(OfflineRow trip, List<OfflineRow> queue) {
    final vehicle = trip['vehicle'] as Map?;
    final (outbound, returning) = OfflineTrips.effectiveLegs(trip, queue);
    final departure = OfflineTrips.scheduledTime(trip['scheduled_departure']);
    return [
      "Trip #${trip['id']} · Server: ${trip['status']}",
      if (vehicle != null) "${vehicle['name']} · ${vehicle['plate_no']}",
      "Purpose: ${trip['purpose'] ?? 'Unknown'}",
      "Scheduled departure: ${_time(departure)}",
      if (trip['destination_latitude'] != null &&
          trip['destination_longitude'] != null)
        "Destination pin: ${trip['destination_latitude']}, ${trip['destination_longitude']}",
      'Outbound: $outbound',
      'Return: $returning',
    ].join('\n');
  }

  List<Widget> _actionControls(OfflineRow trip, int sequence) {
    final reason = sequence == 1
        ? OfflineTrips.departureUnavailable(trip, DateTime.now())
        : null;
    final authorized = trip['offline_grant'] is String;
    return [
      if (!authorized)
        const Text('Offline authorization is unavailable for this trip.')
      else if (reason != null)
        Text(reason),
      OutlinedButton(
        onPressed: _busy || !authorized || reason != null
            ? null
            : () => _record(trip['id'] as int, sequence),
        child: Text(OfflineTrips.actions[sequence]!),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final queue = offlineRows(data?['queue']);
    final confirmed = offlineRows(data?['confirmed_trips']);
    final trips = offlineRows(data?['trips']);
    return Scaffold(
      appBar: AppBar(title: const Text('Offline Trips')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (_message != null)
            Text(
              _message!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (data == null) ...[
            Text(
              _creating
                  ? 'Set a separate offline passphrase of at least 10 characters to unlock cached trips and record actions without internet.'
                  : 'Enter your offline passphrase. First-time setup requires signing in online.',
            ),
            TextField(
              controller: _passphrase,
              decoration: const InputDecoration(
                labelText: 'Offline passphrase',
              ),
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) {
                if (!_busy && !_checkingEnrollment) unawaited(_open());
              },
            ),
            FilledButton(
              onPressed: _busy || _checkingEnrollment ? null : _open,
              child: Text(_creating ? 'Enable offline access' : 'Unlock trips'),
            ),
          ] else ...[
            Text(_cacheState.label),
            Text(
              "Last successful cache update: ${_time(data['last_sync_at'])}",
            ),
            if (_cacheState.warning case final String warning) Text(warning),
            Text("Offline access expires ${_time(data['expires_at'])}"),
            Text("Driver: ${data['driver_name']}"),
            if (trips.isEmpty)
              const ListTile(title: Text('No cached assigned trips')),
            for (final trip in trips) ...[
              ListTile(
                title: Text("${trip['origin']} to ${trip['destination']}"),
                subtitle: Text(_tripDetails(trip, queue)),
              ),
              if (_departureReminder(trip, queue) case final String reminder)
                Text(reminder),
              if (OfflineTrips.next(trip, queue) case final int sequence)
                ..._actionControls(trip, sequence),
              TextButton(
                onPressed: () => _showTracking(trip['id'] as int),
                child: const Text('Tracker status'),
              ),
            ],
            const Divider(),
            Text('${queue.length} trip actions awaiting sync'),
            for (final action in queue)
              ListTile(
                title: Text(
                  "Trip #${action['trip_id']} · ${OfflineTrips.actions[action['sequence']]}",
                ),
                subtitle: Text(
                  action['status'] == 'review'
                      ? "Needs review: ${action['review_reason']} Contact your administrator."
                      : "Saved on this phone · ${_time(action['occurred_at'])}",
                ),
              ),
            if (queue.any((row) => row['sequence'] == 4))
              const Text(
                'Trip completion is pending. Keep the tracker powered on until GPS upload is confirmed.',
              ),
            for (final trip in confirmed.reversed.take(3))
              ListTile(
                title: Text("Trip #${trip['trip_id']} completion confirmed"),
                trailing: TextButton(
                  onPressed: () => _showTracking(trip['trip_id'] as int),
                  child: const Text('Tracker status'),
                ),
              ),
            for (final action in offlineRows(
              data['confirmed_actions'],
            ).reversed.take(8))
              ListTile(
                title: Text(
                  "Trip #${action['trip_id']} - ${OfflineTrips.actions[action['sequence']]} synchronized",
                ),
                subtitle: Text(
                  "Occurred: ${_time(action['occurred_at'])}\n"
                  "${action['receipt_at'] == null ? 'Synced on this device' : 'Server received'}: "
                  "${_time(action['receipt_at'] ?? action['synchronized_at'])}",
                ),
              ),
            if (_trackedTrip != null) ...[
              const Divider(),
              Text('Tracker status for trip #$_trackedTrip'),
              _trackerDetails(),
            ],
            if (offlineRows(data['notifications']).isNotEmpty) ...[
              const Divider(),
              const Text('Cached server notifications'),
              for (final notice in offlineRows(data['notifications']))
                ListTile(
                  title: Text("${notice['message']}"),
                  subtitle: Text(_time(notice['created_at'])),
                ),
            ],
          ],
        ],
      ),
    );
  }
}
