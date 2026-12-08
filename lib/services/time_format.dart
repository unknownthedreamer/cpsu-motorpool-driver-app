class PhilippineTime {
  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static const _offset = Duration(hours: 8);
  static const _earlyStart = Duration(minutes: 10);

  static DateTime? parseInstant(Object? value) {
    if (value is! String || value.trim().isEmpty) return null;
    final text = value.trim().replaceFirst(' ', 'T');
    final hasTime = text.contains('T');
    final offset = RegExp(r'(?:[zZ]|[+-]\d{2}:?\d{2})$').hasMatch(text);
    if (!hasTime) return DateTime.tryParse('${text}T00:00:00+08:00')?.toUtc();
    return DateTime.tryParse(offset ? text : '$text+08:00')?.toUtc();
  }

  static DateTime parse(String? value) =>
      (parseInstant(value) ?? DateTime.now().toUtc()).add(_offset);

  static DateTime? tripDeparture(Map<String, dynamic> trip) {
    final movements = trip['movements'];
    if (movements is List) {
      final outbound = movements
          .whereType<Map>()
          .where((row) => '${row['movement_no']}' == '1')
          .firstOrNull;
      final value = outbound?['scheduled_departure'];
      if (value != null) return parseInstant(value);
    }
    return parseInstant(trip['scheduled_departure']);
  }

  static String? startUnavailable(DateTime? departure, DateTime now) {
    if (departure == null) return 'Scheduled departure is unavailable.';
    final scheduledDay = departure.toUtc().add(_offset);
    final today = now.toUtc().add(_offset);
    if (today.year != scheduledDay.year ||
        today.month != scheduledDay.month ||
        today.day != scheduledDay.day ||
        now.isBefore(departure.subtract(_earlyStart))) {
      return 'Start is allowed on the scheduled day, up to 10 minutes early.';
    }
    return null;
  }

  static DateTime now() => parse(DateTime.now().toUtc().toIso8601String());

  static String format(String? value, {String separator = '\n'}) {
    final date = parse(value);
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '${_months[date.month - 1]} ${date.day}, ${date.year}'
        '$separator$hour:$minute $period PHT';
  }
}
