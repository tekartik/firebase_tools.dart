/// Pacific time (`America/Los_Angeles`) for the usage: the free quotas of
/// Firestore reset and Cloud Monitoring daily buckets end at midnight
/// Pacific time.
///
/// US daylight saving time: from the second Sunday of March 2:00 (PST, UTC-8
/// to PDT, UTC-7) to the first Sunday of November 2:00 (PDT back to PST).
/// Every [DateTime] taken or returned here is an UTC instant.
library;

const _dayDuration = Duration(days: 1);

/// Day of March of the second Sunday of [year].
int _secondSundayOfMarch(int year) =>
    8 + (DateTime.sunday - DateTime.utc(year, 3, 1).weekday) % 7;

/// Day of November of the first Sunday of [year].
int _firstSundayOfNovember(int year) =>
    1 + (DateTime.sunday - DateTime.utc(year, 11, 1).weekday) % 7;

/// Offset of Pacific time at the UTC instant [utc], -7 (PDT) or -8 (PST)
/// hours.
Duration _offsetAt(DateTime utc) {
  var year = utc.year;
  var start = DateTime.utc(year, 3, _secondSundayOfMarch(year), 10);
  var end = DateTime.utc(year, 11, _firstSundayOfNovember(year), 9);
  var summer = !utc.isBefore(start) && utc.isBefore(end);
  return Duration(hours: summer ? -7 : -8);
}

/// The Pacific calendar date of the UTC instant [utc], as an UTC midnight
/// (only its year, month and day mean something).
DateTime _localDate(DateTime utc) {
  var local = utc.toUtc().add(_offsetAt(utc.toUtc()));
  return DateTime.utc(local.year, local.month, local.day);
}

/// The UTC instant of the Pacific midnight starting the date [date] (an UTC
/// midnight holding the Pacific year, month and day).
///
/// Midnight is never ambiguous: the changes happen at 2:00, so the midnight
/// of the March change is still PST and the one of the November change still
/// PDT.
DateTime _midnightOf(DateTime date) {
  var year = date.year;
  var marchChange = DateTime.utc(year, 3, _secondSundayOfMarch(year));
  var novemberChange = DateTime.utc(year, 11, _firstSundayOfNovember(year));
  var summer = date.isAfter(marchChange) && !date.isAfter(novemberChange);
  return date.add(Duration(hours: summer ? 7 : 8));
}

/// The first Pacific midnight strictly after the UTC instant [utc] (an UTC
/// instant, 07:00 or 08:00 UTC), the end of the Pacific day holding [utc].
DateTime pacificMidnightAfter(DateTime utc) =>
    _midnightOf(_localDate(utc).add(_dayDuration));

/// The Pacific midnight starting the day holding the UTC instant [utc].
DateTime pacificDayStart(DateTime utc) => _midnightOf(_localDate(utc));

/// The Pacific midnight starting the day [days] (negative: before) days
/// after the Pacific day holding [utc].
DateTime pacificDayStartOffset(DateTime utc, int days) {
  var date = _localDate(utc);
  return _midnightOf(DateTime.utc(date.year, date.month, date.day + days));
}

/// The Pacific midnight starting the month holding the UTC instant [utc].
DateTime pacificMonthStart(DateTime utc) {
  var date = _localDate(utc);
  return _midnightOf(DateTime.utc(date.year, date.month));
}

/// The Pacific day holding the UTC instant [utc] as `2026-11-29`.
String pacificDay(DateTime utc) {
  var date = _localDate(utc);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-${two(date.month)}-'
      '${two(date.day)}';
}

/// Consecutive Pacific days of the same length: [start] and [end] are
/// Pacific midnights, every day of the run lasts [periodSeconds].
class PacificDayRun {
  /// UTC instant of the first midnight.
  final DateTime start;

  /// UTC instant of the last midnight.
  final DateTime end;

  /// Length of each day of the run in seconds (86400, or 82800 and 90000 on
  /// the daylight saving changes).
  final int periodSeconds;

  /// A run of days of the same length.
  PacificDayRun(this.start, this.end, this.periodSeconds);

  @override
  String toString() => '$start - $end ($periodSeconds s)';
}

/// The Pacific days between the Pacific midnights [start] and [end] split in
/// runs of days of the same length, oldest first.
///
/// A Cloud Monitoring alignment period has a fixed length and its buckets
/// end on the end of the interval: one query per run keeps every bucket on
/// the Pacific days, the 23 and 25 hour days of the daylight saving changes
/// are a run of their own.
List<PacificDayRun> pacificDayRuns(DateTime start, DateTime end) {
  var runs = <PacificDayRun>[];
  var dayStart = start;
  while (dayStart.isBefore(end)) {
    var dayEnd = pacificMidnightAfter(dayStart);
    var seconds = dayEnd.difference(dayStart).inSeconds;
    if (runs.isNotEmpty && runs.last.periodSeconds == seconds) {
      var last = runs.removeLast();
      runs.add(PacificDayRun(last.start, dayEnd, seconds));
    } else {
      runs.add(PacificDayRun(dayStart, dayEnd, seconds));
    }
    dayStart = dayEnd;
  }
  return runs;
}
