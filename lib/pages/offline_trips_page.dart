import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../services/offline_trips.dart';
import '../services/dashboard_trip_state.dart';
import '../theme/app_theme.dart';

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
    this.service,
  });

  final bool allowEnrollment;
  final bool setupOnly;
  final bool initiallyOffline;
  final OfflineTrips? service;

  @override
  State<OfflineTripsPage> createState() => _OfflineTripsPageState();
}

class _OfflineTripsPageState extends State<OfflineTripsPage>
    with WidgetsBindingObserver {
  OfflineTrips get _service => widget.service ?? OfflineTrips.instance;
  final _passphrase = TextEditingController();
  Timer? _timer;
  String? _account;
  OfflineRow? _data;
  OfflineRow? _tracking;
  int? _trackedTrip;
  String? _message;
  String? _connectionError;
  bool _enrolled = true;
  bool _checkingEnrollment = false;
  bool _busy = false;
  bool _showPassphrase = false;
  bool _confirming = false;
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
    if (_busy) return;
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
    FocusScope.of(context).unfocus();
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
      _showPassphrase = false;
      _account = account;
      _data = data;
      _enrolled = true;
    });
    unawaited(_sync(refresh: true));
  });

  Future<void> _record(int trip, int sequence) async {
    if (_busy || _confirming) return;
    if (sequence == 2 || sequence == 4) {
      _confirming = true;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(sequence == 2 ? 'Confirm arrival' : 'Complete trip?'),
          content: Text(
            sequence == 2
                ? 'Record your arrival at the destination.'
                : 'Record your return and complete this trip.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      );
      _confirming = false;
      if (confirmed != true || !mounted) return;
    }
    await _run(() async {
      final account = _account!;
      await _service.record(account, trip, sequence);
      final data = await _service.view(account);
      if (!mounted) return;
      setState(() => _data = data);
      unawaited(_sync());
    });
  }

  Future<void> _sync({bool refresh = false}) async {
    final account = _account;
    if (account == null || _syncing || !_foreground) return;
    setState(() => _syncing = true);
    try {
      final result = await _service.synchronize(refresh: refresh);
      if (result != null && mounted) {
        setState(() {
          _cacheState = OfflineCacheState.fresh;
          _connectionError = null;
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
        _connectionError = error.status == 429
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
      if (mounted) setState(() => _syncing = false);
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
    final movements = offlineRows(trip['movements']);
    final start = movements
        .where((row) => row['movement_no'] == 1)
        .firstOrNull?['actual_departure_at'];
    final end = movements
        .where((row) => row['movement_no'] == 2)
        .firstOrNull?['actual_arrival_at'];
    return [
      "Trip #${trip['id']} · Server: ${trip['status']}",
      if (vehicle != null) "${vehicle['name']} · ${vehicle['plate_no']}",
      "Purpose: ${trip['purpose'] ?? 'Unknown'}",
      "Scheduled departure: ${_time(departure)}",
      if (trip['destination_latitude'] != null &&
          trip['destination_longitude'] != null)
        "Destination pin: ${trip['destination_latitude']}, ${trip['destination_longitude']}",
      if (start != null) 'Started: ${_time(start)}',
      if (end != null) 'Completed: ${_time(end)}',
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
      FilledButton(
        onPressed: _busy || !authorized || reason != null
            ? null
            : () => _record(trip['id'] as int, sequence),
        child: Text(
          sequence == 2 ? 'Mark as Arrived' : OfflineTrips.actions[sequence]!,
        ),
      ),
    ];
  }

  Widget _connectivityBanner() {
    final unavailable =
        _offline || _cacheState == OfflineCacheState.refreshFailed;
    final theme = Theme.of(context);
    final detail = _cacheState == OfflineCacheState.refreshFailed
        ? _connectionError
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: unavailable
            ? theme.colorScheme.error.withValues(alpha: 0.06)
            : AppColors.mint.withValues(alpha: 0.24),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Icon(
              unavailable ? Icons.cloud_off_outlined : Icons.cloud_outlined,
              size: 18,
              color: AppColors.mutedDark,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    unavailable ? 'Connection unavailable' : _cacheState.label,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (unavailable)
                    Text(
                      _foreground
                          ? 'Showing saved trips. Retrying automatically.'
                          : 'Showing saved trips. Retries resume when you return.',
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            if (detail != null)
              IconButton(
                tooltip: 'Connection details',
                icon: const Icon(Icons.info_outline, size: 18),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('Connection details'),
                    content: Text(detail),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                ),
              )
            else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  Widget _tripCard(OfflineRow trip, List<OfflineRow> queue, bool primary) {
    final vehicle = trip['vehicle'];
    final departure = OfflineTrips.scheduledTime(trip['scheduled_departure']);
    final (outbound, returning) = OfflineTrips.effectiveLegs(trip, queue);
    final status = queue.any((row) => row['trip_id'] == trip['id'])
        ? '$outbound / $returning'
        : DashboardTripState(trip).label;
    final sequence = OfflineTrips.next(trip, queue);
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                "Trip #${trip['id']}",
                style: Theme.of(context).textTheme.bodySmall,
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.mint.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    status,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            "${trip['destination'] ?? 'Destination unavailable'}",
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (vehicle is Map) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(
                  Icons.directions_car_outlined,
                  size: 16,
                  color: AppColors.mutedDark,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "${vehicle['name'] ?? vehicle['plate_no'] ?? 'Vehicle unavailable'}",
                  ),
                ),
              ],
            ),
          ],
          if (trip['purpose'] != null) Text("${trip['purpose']}"),
          if (departure != null)
            Text('Scheduled departure: ${_time(departure)}'),
          if (_departureReminder(trip, queue) case final String reminder)
            Text(reminder),
          if (primary && sequence != null) ...[
            const SizedBox(height: 12),
            ..._actionControls(trip, sequence),
          ],
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('View trip details'),
            children: [
              Text(_tripDetails(trip, queue)),
              if (!primary && sequence != null)
                ..._actionControls(trip, sequence),
              TextButton(
                onPressed: () => _showTracking(trip['id'] as int),
                child: const Text('Tracker status'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final queue = offlineRows(data?['queue']);
    final actions = offlineRows(data?['confirmed_actions']);
    final history = offlineRows(data?['confirmed_trips']).reversed;
    final trips = offlineRows(data?['trips']);
    final locallyStarted = trips
        .where(
          (trip) =>
              queue.any(
                (row) =>
                    row['trip_id'] == trip['id'] && row['status'] != 'review',
              ) &&
              (OfflineTrips.next(trip, queue) ?? 0) > 1,
        )
        .firstOrNull;
    final selected =
        locallyStarted ??
        DashboardTripState.select(trips, DateTime.now()) ??
        trips.firstOrNull;
    final review = queue.where((row) => row['status'] == 'review').length;
    final syncLabel = _syncing
        ? 'Syncing'
        : review > 0 ||
              (queue.isNotEmpty &&
                  _cacheState == OfflineCacheState.refreshFailed)
        ? 'Failed'
        : queue.isNotEmpty
        ? 'Pending'
        : actions.isNotEmpty
        ? 'Synced'
        : 'No pending actions';
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(
          'Offline Trips',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        backgroundColor: AppColors.glassFill,
      ),
      body: ShellAtmosphere(
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_message != null)
                    Text(
                      _message!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (data == null)
                    GlassCard(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            _creating
                                ? 'Set an offline passphrase of at least 10 characters.'
                                : 'Enter your offline passphrase. First-time setup requires signing in online.',
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _passphrase,
                            obscureText: !_showPassphrase,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: 'Offline passphrase',
                              suffixIcon: IconButton(
                                tooltip: _showPassphrase
                                    ? 'Hide passphrase'
                                    : 'Show passphrase',
                                icon: Icon(
                                  _showPassphrase
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                ),
                                onPressed: () => setState(
                                  () => _showPassphrase = !_showPassphrase,
                                ),
                              ),
                            ),
                            onSubmitted: (_) {
                              if (!_busy && !_checkingEnrollment) {
                                unawaited(_open());
                              }
                            },
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: _busy || _checkingEnrollment
                                ? null
                                : _open,
                            child: Text(
                              _busy
                                  ? 'Please wait...'
                                  : _creating
                                  ? 'Enable offline access'
                                  : 'Unlock trips',
                            ),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    _connectivityBanner(),
                    const SizedBox(height: 16),
                    if (_busy) const LinearProgressIndicator(),
                    if (selected != null) ...[
                      Text(
                        'Current trip',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                    ],
                    if (selected != null)
                      _tripCard(selected, queue, true)
                    else
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('No cached assigned trips'),
                      ),
                    if (trips.length > 1)
                      ExpansionTile(
                        title: const Text('Other saved trips'),
                        children: [
                          for (final trip in trips.where(
                            (row) => row != selected,
                          ))
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _tripCard(trip, queue, false),
                            ),
                        ],
                      ),
                    const SizedBox(height: 12),
                    if (_syncing) const LinearProgressIndicator(),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      leading: const Icon(Icons.sync_outlined, size: 20),
                      title: const Text('Trip synchronization'),
                      subtitle: Text(
                        review > 0 ? 'Needs review' : syncLabel,
                        style: review > 0 || syncLabel == 'Failed'
                            ? TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              )
                            : null,
                      ),
                      children: [
                        Text('${queue.length} pending / $review need review'),
                        Text(
                          "Last cache update: ${_time(data['last_sync_at'])}",
                        ),
                        Text(
                          "Offline access expires ${_time(data['expires_at'])}",
                        ),
                        const Text(
                          'Saved actions retry automatically when the server is available.',
                        ),
                        TextButton(
                          onPressed: _syncing
                              ? null
                              : () => _sync(refresh: true),
                          child: const Text('Check for updates'),
                        ),
                        for (final action in queue)
                          ListTile(
                            title: Text(
                              "Trip #${action['trip_id']} / ${OfflineTrips.actions[action['sequence']]}",
                            ),
                            subtitle: Text(
                              action['status'] == 'review'
                                  ? "Needs review: ${action['review_reason']} Contact your administrator."
                                  : "Saved on this phone / ${_time(action['occurred_at'])}",
                            ),
                          ),
                        for (final action in actions.reversed.take(8))
                          ListTile(
                            title: Text(
                              "Trip #${action['trip_id']} / ${OfflineTrips.actions[action['sequence']]} synced",
                            ),
                            subtitle: Text(
                              "Occurred: ${_time(action['occurred_at'])}\n"
                              "${action['receipt_at'] == null ? 'Synced on this device' : 'Server received'}: "
                              "${_time(action['receipt_at'] ?? action['synchronized_at'])}",
                            ),
                          ),
                      ],
                    ),
                    if (queue.any((row) => row['sequence'] == 4))
                      const Text(
                        'Trip completion is pending. Keep the tracker powered on until GPS upload is confirmed.',
                      ),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      leading: const Icon(Icons.history, size: 20),
                      title: const Text('Saved trip history'),
                      children: [
                        if (history.isEmpty)
                          const ListTile(
                            title: Text(
                              'No completed trips saved on this phone',
                            ),
                          ),
                        for (final trip in history)
                          ExpansionTile(
                            title: Text(
                              "Trip #${trip['trip_id']} / ${trip['destination'] ?? 'Completed'}",
                            ),
                            subtitle: Text(
                              "Synced / ${_time(trip['occurred_at'])}",
                            ),
                            children: [
                              if (trip['vehicle'] != null)
                                Text("Vehicle: ${trip['vehicle']}"),
                              if (trip['purpose'] != null)
                                Text("Purpose: ${trip['purpose']}"),
                              if (trip['started_at'] != null)
                                Text("Started: ${_time(trip['started_at'])}"),
                              Text("Completed: ${_time(trip['occurred_at'])}"),
                              TextButton(
                                onPressed: () =>
                                    _showTracking(trip['trip_id'] as int),
                                child: const Text('Tracker status'),
                              ),
                            ],
                          ),
                      ],
                    ),
                    if ((_trackedTrip ?? selected?['id'])
                        case final int trackerTrip)
                      ExpansionTile(
                        key: ValueKey((trackerTrip, _trackedTrip != null)),
                        tilePadding: EdgeInsets.zero,
                        leading: const Icon(Icons.sensors_outlined, size: 20),
                        title: const Text('Tracker status'),
                        subtitle: Text('Trip #$trackerTrip'),
                        initiallyExpanded: _trackedTrip != null,
                        onExpansionChanged: (expanded) {
                          if (expanded && _trackedTrip != trackerTrip) {
                            unawaited(_showTracking(trackerTrip));
                          }
                        },
                        children: [_trackerDetails()],
                      ),
                    if (offlineRows(data['notifications']).isNotEmpty)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Saved notifications'),
                        children: [
                          for (final notice in offlineRows(
                            data['notifications'],
                          ))
                            ListTile(
                              title: Text("${notice['message']}"),
                              subtitle: Text(_time(notice['created_at'])),
                            ),
                        ],
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
