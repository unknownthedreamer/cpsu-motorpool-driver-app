import 'time_format.dart';

typedef TripRow = Map<String, dynamic>;

class DashboardTripState {
  const DashboardTripState(this.trip);

  final TripRow trip;

  String get _status => (trip['status'] ?? trip['effective_status'] ?? '')
      .toString()
      .trim()
      .toLowerCase();

  String _leg(int number) {
    final movements = trip['movements'];
    if (movements is! List) return '';
    return movements
            .whereType<Map>()
            .where((row) => '${row['movement_no']}' == '$number')
            .firstOrNull?['status']
            ?.toString()
            .toLowerCase() ??
        '';
  }

  String get label {
    if (_status == 'completed') return 'COMPLETED';
    if (_status == 'active') {
      if (_leg(2) == 'active') return 'RETURN IN PROGRESS';
      if (_leg(1) == 'completed') return 'AWAITING RETURN';
      if (_leg(1) == 'active') return 'IN PROGRESS';
      return 'STATUS UNAVAILABLE';
    }
    return switch (_status) {
      'pending' => 'PENDING',
      'approved' || 'scheduled' => 'SCHEDULED',
      'denied' => 'DENIED',
      _ => 'STATUS UNAVAILABLE',
    };
  }

  String? get action => switch (label) {
    'SCHEDULED' => 'Start Trip',
    'IN PROGRESS' => 'End Trip',
    'AWAITING RETURN' => 'Start Return Trip',
    'RETURN IN PROGRESS' => 'End Return Trip',
    _ => null,
  };

  bool get approved => _status == 'approved' || _status == 'scheduled';

  static TripRow? select(Iterable<TripRow> trips, DateTime now) {
    TripRow? active, startable, upcoming, pending, missed, completed;
    for (final trip in trips) {
      final state = DashboardTripState(trip);
      if (state._status == 'active') {
        if (active == null ||
            (DashboardTripState(active).action == null &&
                state.action != null)) {
          active = trip;
        }
      } else if (state.approved) {
        final date = PhilippineTime.tripDeparture(trip);
        if (date == null) {
          missed ??= trip;
        } else if (PhilippineTime.startUnavailable(date, now) == null) {
          if (startable == null ||
              date.isBefore(PhilippineTime.tripDeparture(startable)!)) {
            startable = trip;
          }
        } else if (date.isAfter(now)) {
          if (upcoming == null ||
              date.isBefore(PhilippineTime.tripDeparture(upcoming)!)) {
            upcoming = trip;
          }
        } else {
          missed ??= trip;
        }
      } else if (state._status == 'pending') {
        pending ??= trip;
      } else if (state._status == 'completed') {
        completed ??= trip;
      }
    }
    if (active != null && DashboardTripState(active).action != null) {
      return active;
    }
    return startable ?? upcoming ?? active ?? pending ?? missed ?? completed;
  }
}
