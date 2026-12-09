import '../services/notification_updates.dart';
import '../widgets/app_notification.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

import '../services/auth_service.dart';
import '../services/notification_service.dart';
import '../services/trip_service.dart';
import '../services/time_format.dart';
import '../services/offline_trips.dart';
import '../services/dashboard_trip_state.dart';
import 'offline_trips_page.dart';

// ===== DRIVER DASHBOARD PAGE - START =====
/// Main dashboard page shown after login
/// Displays trip options, active trips, and quick action buttons
class DriverDashboard extends StatefulWidget {
  const DriverDashboard({super.key});

  @override
  State<DriverDashboard> createState() => _DriverDashboardState();
}

// ===== DRIVER DASHBOARD STATE - START =====
/// State class for DriverDashboard
/// Manages dashboard UI and navigation
class _DriverDashboardState extends State<DriverDashboard>
    with WidgetsBindingObserver {
  // ===== COLOR THEME - START =====
  /// Main green color for app branding
  static const Color green = AppColors.primary;

  /// Dark green color for emphasis and buttons
  static const Color darkGreen = AppColors.primaryDark;

  /// Soft green for backgrounds and accents
  static const Color softGreen = AppColors.mint;

  /// Main text color
  static const Color textColor = AppColors.navy;

  /// Border color for elements
  static const Color borderColor = AppColors.border;

  /// Light background color
  static const Color lightBg = AppColors.background;
  // ===== COLOR THEME - END =====

  // ===== DASHBOARD STATE - START =====
  int unreadNotifications = 0;
  final _notificationUpdates = NotificationUpdates();
  int _myTripsCount = 0;
  int _scheduledTripsCount = 0;
  int _historyCount = 0;
  String _driverName = 'Driver';
  String _driverEmail = '';
  DashboardTripState? get _selectedState =>
      _activeTrip == null ? null : DashboardTripState(_activeTrip!);
  Future<void>? _dashboardRefresh;
  String? _lastOfflineReceipt;
  bool _offlineActionsPending = false;
  bool _offlineNeedsReview = false;
  Map<String, dynamic>? _activeTrip;
  bool _isPageVisible = true;
  bool _isNotificationCountRunning = false;
  Timer? _refreshTimer;
  bool _canRequestTrips = false;
  bool _checkingAssignment = false;
  bool _offeredOffline = false;
  DateTime? _offlineUntil;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationService.inboxChanges.addListener(_loadNotificationCount);
    _loadNotificationCount();
    _loadDashboardTrips();
    _loadDriverAccount();
    unawaited(_refreshTripEligibility());
    unawaited(_syncOfflineTrips());
    _refreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!mounted || !_isPageVisible) return;
      unawaited(_syncOfflineTrips());
      unawaited(_refreshTripEligibility());
      _loadDashboardTrips(background: true);
      _loadNotificationCount(background: true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isPageVisible = true;
      unawaited(_syncOfflineTrips());
      _loadDashboardTrips(background: true);
      _loadNotificationCount(background: true);
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _isPageVisible = false;
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    NotificationService.inboxChanges.removeListener(_loadNotificationCount);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refreshTripEligibility() async {
    if (_checkingAssignment) return;
    _checkingAssignment = true;
    try {
      final assignment = await TripService.getMyAssignment();
      final vehicles = assignment?['authorized_vehicles'];
      final mayRequest = vehicles is List
          ? vehicles.isNotEmpty
          : assignment?['vehicle'] is Map;
      if (mounted) setState(() => _canRequestTrips = mayRequest);
    } catch (_) {
      if (mounted) setState(() => _canRequestTrips = false);
    } finally {
      _checkingAssignment = false;
    }
  }

  Future<void> _syncOfflineTrips() async {
    if (!mounted || !_isPageVisible) return;
    try {
      final service = OfflineTrips.instance;
      final result = await service.synchronize();
      final expires = await service.readyUntil();
      final (pending, needsReview) = await service.queueStatus();
      final receipt = offlineRows(result?['confirmed_actions']).lastOrNull;
      final signature = receipt == null
          ? null
          : "${receipt['trip_id']}:${receipt['sequence']}:${receipt['synchronized_at']}";
      final reconciled = signature != null && signature != _lastOfflineReceipt;
      if (!mounted) return;
      if (_offlineUntil != expires ||
          result != null ||
          _offlineActionsPending != pending ||
          _offlineNeedsReview != needsReview) {
        setState(() {
          _offlineUntil = expires;
          _offlineActionsPending = pending;
          _offlineNeedsReview = needsReview;
          if (result != null) _offeredOffline = false;
          if (reconciled) _lastOfflineReceipt = signature;
        });
      }
      if (reconciled) await _loadDashboardTrips(afterPending: true);
    } on OfflineTripException catch (error) {
      if (mounted && (error.status == 401 || error.status == 403)) {
        Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false);
      } else if ((error.status ?? 0) >= 500) {
        await _offerOfflineTrips();
      }
    } catch (_) {
      await _offerOfflineTrips();
    }
  }

  Future<void> _offerOfflineTrips() async {
    final expires = await OfflineTrips.instance.readyUntil();
    if (!mounted ||
        expires == null ||
        _offeredOffline ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    setState(() {
      _offeredOffline = true;
      _offlineUntil = expires;
      _canRequestTrips = false;
    });
    await _openOfflineTrips(initiallyOffline: true);
  }

  Future<void> _openOfflineTrips({bool initiallyOffline = false}) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => OfflineTripsPage(
          allowEnrollment: !initiallyOffline,
          initiallyOffline: initiallyOffline,
        ),
      ),
    );
    if (!mounted) return;
    await _loadDashboardTrips(afterPending: true);
  }

  Future<void> _loadDashboardTrips({
    bool background = false,
    bool afterPending = false,
  }) async {
    if (!mounted || (background && !_isPageVisible)) return;
    final running = _dashboardRefresh;
    if (running != null) {
      await running;
      if (!afterPending || !mounted) return;
    }
    await (_dashboardRefresh ??= _fetchDashboardTrips().whenComplete(
      () => _dashboardRefresh = null,
    ));
  }

  Future<void> _fetchDashboardTrips() async {
    try {
      final trips = await TripService.getMyTrips();
      if (!mounted) return;
      final selectedTrip = DashboardTripState.select(trips, DateTime.now());
      final scheduled = trips.where(
        (trip) => DashboardTripState(trip).approved,
      );
      final completed = trips.where((trip) => trip['status'] == 'completed');
      setState(() {
        _activeTrip = selectedTrip;
        _myTripsCount = trips.length - completed.length;
        _scheduledTripsCount = scheduled.length;
        _historyCount = completed.length;
      });
    } catch (_) {
      // Keep the last server-confirmed dashboard on temporary failures.
    }
  }

  Future<void> _loadDriverAccount() async {
    var name = await AuthService.getName();
    var email = await AuthService.getEmail();

    if (email == null || email.trim().isEmpty) {
      try {
        final profile = await AuthService.getProfile();
        name = name ?? profile['name']?.toString();
        email = profile['email']?.toString();
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _driverName = name?.trim().isNotEmpty == true ? name!.trim() : 'Driver';
      _driverEmail = email?.trim() ?? '';
    });
  }

  Future<void> _loadNotificationCount({bool background = false}) async {
    if (_isNotificationCountRunning ||
        !mounted ||
        (background && !_isPageVisible)) {
      return;
    }
    _isNotificationCountRunning = true;
    try {
      final notifications = await NotificationService.getNotifications();
      final scope = await AuthService.getNotificationAccountScope();
      if (scope != null && scope.isNotEmpty) {
        final message = _notificationUpdates.observe(scope, notifications);
        if (message != null && mounted) AppNotification.showMessage(message);
      }
      final count = notifications
          .where((item) => item['is_read'] != true)
          .length;
      if (mounted && unreadNotifications != count) {
        setState(() => unreadNotifications = count);
      }
    } catch (_) {
      if (background) return;
    } finally {
      _isNotificationCountRunning = false;
    }
  }

  // ===== DASHBOARD STATE - END ====="

  // ===== BUILD METHOD - START =====
  /// Builds the main dashboard UI with AppBar, drawer, and body
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: lightBg,
      // ===== APPBAR - START =====
      appBar: AppBar(
        elevation: 0,
        backgroundColor: AppColors.glassFill,
        foregroundColor: AppColors.navy,
        surfaceTintColor: Colors.transparent,
        title: Text(
          'CPSU MOTORPOOL',
          style: AppTypography.displayTitle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
          ),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Offline Trips',
            icon: const Icon(Icons.cloud_sync_outlined),
            onPressed: _openOfflineTrips,
          ),
          // ===== NOTIFICATION ICON - START =====
          Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                icon: const Icon(Icons.notifications_outlined, size: 28),
                onPressed: _goToNotifications,
              ),
              if (unreadNotifications > 0)
                _buildUnreadBadge(unreadNotifications, right: 8, top: 8),
            ],
          ),
          // ===== NOTIFICATION ICON - END =====
        ],
      ),
      // ===== APPBAR - END =====

      // ===== DRAWER MENU - START =====
      drawer: Drawer(
        backgroundColor: Colors.transparent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).pop(),
              child: const SizedBox.expand(),
            ),
            Align(
              alignment: Alignment.topLeft,
              child: Material(
                color: Colors.white,
                elevation: 18,
                shadowColor: Colors.black.withValues(alpha: 0.22),
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.only(
                    topRight: Radius.circular(24),
                    bottomRight: Radius.circular(24),
                  ),
                  side: BorderSide(color: Color(0xFFE0E8E3)),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 248,
                        padding: const EdgeInsets.fromLTRB(24, 28, 24, 26),
                        decoration: const BoxDecoration(color: darkGreen),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Container(
                              width: 68,
                              height: 68,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.white,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 3,
                                ),
                              ),
                              child: const Icon(
                                Icons.person,
                                color: green,
                                size: 36,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              _driverName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 5),
                            SizedBox(
                              width: double.infinity,
                              child: Text(
                                _driverEmail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(14),
                          child: InkWell(
                            onTap: _goToSettings,
                            borderRadius: BorderRadius.circular(14),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: softGreen,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: const Icon(
                                      Icons.settings_outlined,
                                      color: green,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Text(
                                      'Settings',
                                      style: AppTypography.bodyStyle(
                                        color: textColor,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const Icon(
                                    Icons.chevron_right,
                                    color: Color(0xFF9AA8A1),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 8,
                        ),
                        child: Divider(height: 1),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        child: Material(
                          color: const Color(0xFFFFF3F2),
                          borderRadius: BorderRadius.circular(14),
                          child: InkWell(
                            onTap: _logout,
                            borderRadius: BorderRadius.circular(14),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFFDAD6),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: const Icon(
                                      Icons.logout,
                                      color: Color(0xFFC62828),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Text(
                                      'Logout',
                                      style: AppTypography.buttonLabel(
                                        color: Color(0xFFC62828),
                                        fontSize: 15,
                                      ),
                                    ),
                                  ),
                                  const Icon(
                                    Icons.chevron_right,
                                    color: Color(0xFFE57373),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      // ===== DRAWER MENU - END =====

      // ===== MAIN BODY - START =====
      body: ShellAtmosphere(
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Welcome Section
                const SizedBox(height: 20),
                // ===== WELCOME MESSAGE SECTION - START =====
                /// Welcome greeting for the driver
                Text(
                  'Welcome, $_driverFirstName!',
                  style: AppTypography.displayTitle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    color: textColor,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'What would you like to do today?',
                  style: AppTypography.bodyStyle(
                    fontSize: 16,
                    color: Color(0xFF7C7C7C),
                  ),
                ),
                if (_offlineUntil case final DateTime expiry)
                  Text(
                    'Offline Ready until ${expiry.toUtc().add(const Duration(hours: 8)).toIso8601String().substring(0, 16).replaceFirst('T', ' ')} PHT',
                  ),
                const SizedBox(height: 40),

                // ===== WELCOME MESSAGE SECTION - END =====
                if (_canRequestTrips) ...[
                  Container(
                    width: double.infinity,
                    height: 180,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [green, darkGreen],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: green.withValues(alpha: 0.4),
                          blurRadius: 15,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: _goToAddTrip,
                        borderRadius: BorderRadius.circular(20),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 80,
                              height: 80,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.white,
                              ),
                              child: const Icon(
                                Icons.add,
                                size: 48,
                                color: green,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'Create Trip Ticket',
                              style: AppTypography.buttonLabel(
                                fontSize: 20,
                                color: Colors.white,
                                letterSpacing: 0.3,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Start a new trip request',
                              style: AppTypography.bodyStyle(
                                fontSize: 13,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 30),
                ],

                // ===== ACTIVE TRIPS SECTION - START =====
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 240),
                  child: GlassCard(
                    padding: const EdgeInsets.all(20),
                    borderRadius: 20,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Header with Active Badge
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: green,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                _selectedState?.label ?? 'TRIPS',
                                style: AppTypography.labelCaps(
                                  color: Colors.white,
                                  fontSize: 10,
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                            const Spacer(),
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: softGreen,
                              ),
                              child: const Icon(
                                Icons.directions_car_filled,
                                color: green,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        if (_offlineNeedsReview)
                          const Text(
                            'Needs review: open Offline Trips for details.',
                          )
                        else if (_offlineActionsPending)
                          const Text(
                            'Local trip actions are awaiting synchronization.',
                          ),
                        if (_activeTrip == null)
                          Padding(
                            padding: EdgeInsets.only(top: 24, bottom: 24),
                            child: Center(
                              child: Text(
                                'No active trips right now',
                                style: AppTypography.bodyStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF7C7C7C),
                                ),
                              ),
                            ),
                          )
                        else ...[
                          // Trip Details
                          Text(
                            _activeRoute(),
                            style: AppTypography.displayTitle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: textColor,
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Vehicle and Time Info
                          Row(
                            children: [
                              // Vehicle Info
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Vehicle',
                                      style: AppTypography.labelCaps(
                                        fontSize: 11,
                                        color: Color(0xFF7C7C7C),
                                        fontWeight: FontWeight.w500,
                                        letterSpacing: 0,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      _activeVehicle(),
                                      style: AppTypography.bodyStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: green,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Divider
                              Container(
                                width: 1,
                                height: 30,
                                color: borderColor,
                              ),
                              // Time Info
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Text(
                                      'Departure',
                                      style: AppTypography.labelCaps(
                                        fontSize: 11,
                                        color: Color(0xFF7C7C7C),
                                        fontWeight: FontWeight.w500,
                                        letterSpacing: 0,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      _activeDeparture(),
                                      style: AppTypography.bodyStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: green,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Status Info
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      'Status',
                                      style: AppTypography.labelCaps(
                                        fontSize: 11,
                                        color: Color(0xFF7C7C7C),
                                        fontWeight: FontWeight.w500,
                                        letterSpacing: 0,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      _selectedState?.approved == true
                                          ? 'APPROVED'
                                          : _selectedState?.label ?? '',
                                      style: AppTypography.labelCaps(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: green,
                                        letterSpacing: 0,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (_departureUnavailable case final String reason)
                            Text(reason),
                          if (_selectedState?.action case final String action)
                            Align(
                              alignment: Alignment.centerRight,
                              child: ElevatedButton(
                                onPressed: _actionAvailable()
                                    ? _showEndTripSheet
                                    : null,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: green,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                child: Text(action),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                // ===== ACTIVE TRIPS SECTION - END =====
                const SizedBox(height: 30),

                // ===== QUICK ACTION BUTTONS ROW - START =====
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 112,
                        child: _tripActionButton(
                          icon: Icons.assignment_outlined,
                          title: 'My Trips',
                          subtitle: 'Pending & Completed',
                          onPressed: _goToMyTrips,
                          badgeCount: _myTripsCount,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 112,
                        child: _tripActionButton(
                          icon: Icons.history_outlined,
                          title: 'History',
                          subtitle: 'Past Trips',
                          onPressed: _goToHistory,
                          badgeCount: _historyCount,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 112,
                        child: _tripActionButton(
                          icon: Icons.schedule_outlined,
                          title: 'Scheduled Trips',
                          subtitle: 'Upcoming Trips',
                          onPressed: _goToScheduledTrips,
                          badgeCount: _scheduledTripsCount,
                        ),
                      ),
                    ),
                  ],
                ),

                // ===== QUICK ACTION BUTTONS ROW - END =====
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
      // ===== MAIN BODY - END =====
    );
  }

  // ===== TRIP ACTION BUTTON WIDGET - START =====
  /// Builds a reusable action button for trip-related features
  /// Used for My Trips, History, and Scheduled Trips buttons
  Widget _tripActionButton({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onPressed,
    int badgeCount = 0,
  }) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.glassFill,
        elevation: 0,
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.glassBorder),
        ),
      ),
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: softGreen,
                    ),
                    child: Icon(icon, size: 24, color: green),
                  ),
                  if (badgeCount > 0) _buildUnreadBadge(badgeCount),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: textColor,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 8.5,
                  color: Color(0xFF7C7C7C),
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
  // ===== TRIP ACTION BUTTON WIDGET - END =====

  // ===== NAVIGATION FUNCTIONS - START =====
  /// Navigate to Create Trip page
  void _goToAddTrip() {
    Navigator.pushNamed(context, '/create-trip');
  }

  /// Navigate to My Trips page
  void _goToMyTrips() {
    Navigator.pushNamed(context, '/my-trips').then((_) {
      _loadNotificationCount();
      _loadDashboardTrips();
    });
  }

  /// Navigate to Trip History page
  void _goToHistory() {
    Navigator.pushNamed(context, '/history');
  }

  /// Navigate to Scheduled Trips page
  void _goToScheduledTrips() {
    Navigator.pushNamed(context, '/scheduled-trips').then((_) {
      _loadNotificationCount();
      _loadDashboardTrips();
    });
  }

  Widget _buildUnreadBadge(int count, {double right = 8, double top = 8}) {
    return Positioned(
      top: top,
      right: right,
      child: Container(
        constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.red,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          count > 99 ? '99+' : '$count',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 9,
            fontWeight: FontWeight.bold,
            height: 1.2,
          ),
        ),
      ),
    );
  }

  String _activeRoute() {
    final trip = _activeTrip;
    if (trip == null) return 'No active trip';
    return '${trip['origin'] ?? ''} to ${trip['destination'] ?? ''}';
  }

  String _activeVehicle() {
    final vehicle = _activeTrip?['vehicle'];
    if (vehicle is Map) {
      return '${vehicle['name'] ?? vehicle['plate_no'] ?? '—'}';
    }
    return '—';
  }

  String _activeDeparture() {
    final trip = _activeTrip;
    final departure = trip == null ? null : PhilippineTime.tripDeparture(trip);
    if (departure == null) return 'Unavailable';
    return PhilippineTime.format(departure.toIso8601String(), separator: ' ');
  }

  String? get _departureUnavailable {
    final state = _selectedState;
    return state?.action == 'Start Trip'
        ? OfflineTrips.departureUnavailable(state!.trip, DateTime.now())
        : null;
  }

  bool _actionAvailable() =>
      _selectedState?.action != null &&
      !_offlineActionsPending &&
      _departureUnavailable == null;

  String get _driverFirstName {
    final name = _driverName.trim();
    if (name.isEmpty) return 'Driver';
    return name.split(RegExp(r'\s+')).first;
  }

  Future<void> _showEndTripSheet() async {
    await _loadDashboardTrips();
    if (!mounted || !_actionAvailable()) return;
    final action = _selectedState!.action!;
    final tripId = int.tryParse('${_activeTrip?['id']}');
    if (tripId == null) return;
    final result = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                action,
                style: AppTypography.displayTitle(
                  color: textColor,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                action == 'Start Trip'
                    ? 'The system will record the departure time automatically.'
                    : action == 'Start Return Trip'
                    ? 'The system will record the return departure time automatically.'
                    : 'The system will record the current arrival time automatically.',
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(sheetContext, false),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(sheetContext, true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: Text(action),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );

    if (result == true && mounted) {
      try {
        if (_activeTrip?['id'].toString() != tripId.toString() ||
            _selectedState?.action != action ||
            !_actionAvailable()) {
          throw StateError(
            'This trip changed. Review its latest status and try again.',
          );
        }
        if (action == 'Start Trip') {
          await TripService.startTrip(tripId);
        } else if (action == 'Start Return Trip') {
          await TripService.startReturnTrip(tripId);
        } else if (action == 'End Return Trip') {
          await TripService.endReturnTrip(tripId);
        } else {
          await TripService.endTrip(tripId);
        }
        await _loadDashboardTrips(afterPending: true);
        if (!mounted) return;
        final message = switch (action) {
          'Start Trip' || 'Start Return Trip' => 'Trip started successfully.',
          'End Return Trip' =>
            'Trip completion confirmed. Keep the tracker powered on until GPS upload is confirmed.',
          _ => 'Trip ended. Arrival time was recorded automatically.',
        };
        AppNotification.show(context, SnackBar(content: Text(message)));
      } catch (error) {
        if (!mounted) return;
        AppNotification.show(
          context,
          SnackBar(content: Text('Unable to process trip: $error')),
        );
      }
    }
  }

  /// Navigate to Notifications page
  Future<void> _goToNotifications() async {
    await Navigator.pushNamed(context, '/notifications');
    if (mounted) await _loadNotificationCount();
  }

  /// Navigate to App Settings page (TODO: Create page)
  void _goToSettings() {
    Navigator.pushNamed(context, '/settings');
  }

  /// Handle logout with confirmation dialog
  /// Returns user to login page
  Future<void> _logout() async {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Logout'),
          content: const Text('Are you sure you want to logout?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () async {
                await AuthService.logout();
                if (!context.mounted) return;
                Navigator.pushNamedAndRemoveUntil(
                  context,
                  '/login',
                  (route) => false,
                );
              },
              child: Text(
                'Logout',
                style: AppTypography.buttonLabel(color: Colors.red),
              ),
            ),
          ],
        );
      },
    );
  }

  // ===== NAVIGATION FUNCTIONS - END =====
}

// ===== DRIVER DASHBOARD STATE - END =====
