import 'package:cpsumotorpooldriverapp/pages/offline_trips_page.dart';
import 'package:cpsumotorpooldriverapp/services/dashboard_trip_state.dart';
import 'package:cpsumotorpooldriverapp/services/offline_trips.dart';
import 'package:cpsumotorpooldriverapp/services/time_format.dart';
import 'package:flutter_test/flutter_test.dart';

TripRow trip(
  int id,
  String status,
  String departure, {
  String outbound = 'scheduled',
  String returning = 'scheduled',
}) => {
  'id': id,
  'status': status,
  'scheduled_departure': departure,
  'movements': [
    {'movement_no': 1, 'status': outbound},
    {'movement_no': 2, 'status': returning},
  ],
};

void main() {
  final now = DateTime.utc(2026, 12, 5, 0);
  final future = trip(4, 'approved', '2026-12-06 08:00:00');
  final pending = trip(5, 'pending', '2026-12-05 08:00:00');
  final eligible = trip(6, 'approved', '2026-12-05 08:10:00');

  test('approved and pending tickets show their real server status', () {
    expect(DashboardTripState(future).label, 'SCHEDULED');
    expect(DashboardTripState(future).approved, isTrue);
    expect(OfflineTrips.departureUnavailable(future, now), isNotNull);
    expect(DashboardTripState.select([pending], now), pending);
    expect(DashboardTripState(pending).label, 'PENDING');
    expect(DashboardTripState(pending).action, isNull);
  });

  test(
    'current action wins over future trips and movement statuses refresh',
    () {
      final started = trip(
        9,
        'active',
        '2026-12-05 07:00:00',
        outbound: 'active',
      );
      expect(
        DashboardTripState.select([future, eligible, started], now),
        started,
      );
      expect(DashboardTripState.select([future, eligible], now), eligible);
      expect(DashboardTripState(started).label, 'IN PROGRESS');
      final arrived = trip(
        9,
        'active',
        '2026-12-05 07:00:00',
        outbound: 'completed',
      );
      expect(DashboardTripState(arrived).label, 'AWAITING RETURN');
      expect(DashboardTripState(arrived).action, 'Start Return Trip');
      final returning = {
        ...arrived,
        'movements': [
          {'movement_no': 1, 'status': 'completed'},
          {'movement_no': 2, 'status': 'active'},
        ],
      };
      expect(DashboardTripState(returning).label, 'RETURN IN PROGRESS');
      expect(
        DashboardTripState({...returning, 'status': 'completed'}).label,
        'COMPLETED',
      );
      expect(
        DashboardTripState({...started, 'movements': []}).label,
        'STATUS UNAVAILABLE',
      );
      expect(
        DashboardTripState({...pending, 'status': 'approved'}).label,
        'SCHEDULED',
      );
      final nearer = trip(7, 'approved', '2026-12-05 11:00:00');
      expect(DashboardTripState.select([future, nearer], now), nearer);
    },
  );

  test(
    'departure boundary is inclusive and keeps the Philippine scheduled day',
    () {
      expect(OfflineTrips.departureUnavailable(eligible, now), isNull);
      expect(
        OfflineTrips.departureUnavailable(
          eligible,
          now.subtract(const Duration(seconds: 1)),
        ),
        isNotNull,
      );
      expect(
        OfflineTrips.departureUnavailable(
          eligible,
          now.add(const Duration(hours: 5)),
        ),
        isNull,
      );
      expect(
        OfflineTrips.departureUnavailable(
          eligible,
          now.add(const Duration(days: 1)),
        ),
        isNotNull,
      );
      expect(
        PhilippineTime.parseInstant('2026-12-05T00:10:00Z'),
        PhilippineTime.parseInstant('2026-12-05T08:10:00+08:00'),
      );
      final midnight = trip(8, 'approved', '2026-12-05 00:05:00');
      expect(
        OfflineTrips.departureUnavailable(
          midnight,
          DateTime.utc(2026, 12, 4, 15, 59),
        ),
        isNotNull,
      );
      expect(
        OfflineTrips.departureUnavailable(
          midnight,
          DateTime.utc(2026, 12, 4, 16),
        ),
        isNull,
      );
    },
  );

  test('only offline and failed refresh states warn about cached trips', () {
    expect(OfflineCacheState.checking.warning, isNull);
    expect(OfflineCacheState.fresh.warning, isNull);
    expect(OfflineCacheState.offline.warning, contains('outdated'));
    expect(
      OfflineCacheState.refreshFailed.warning,
      contains('last saved trips'),
    );
  });
}
