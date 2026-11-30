import 'package:tekartik_firebase_tools_common/src/firebase_manager/usage_time.dart';
import 'package:test/test.dart';

void main() {
  group('pacific time', () {
    test('midnight in winter (UTC-8) and summer (UTC-7)', () {
      // 2026-11-29 22:00Z is 14:00 PST: the next midnight is 08:00Z.
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 11, 29, 22)),
        DateTime.utc(2026, 11, 30, 8),
      );
      // 2026-07-15 02:00Z is 19:00 PDT on the 14th: next midnight 07:00Z.
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 7, 15, 2)),
        DateTime.utc(2026, 7, 15, 7),
      );
      // Strictly after: on a midnight, the next one.
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 11, 30, 8)),
        DateTime.utc(2026, 12, 1, 8),
      );
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 11, 30, 7, 59, 59)),
        DateTime.utc(2026, 11, 30, 8),
      );
    });

    test('8 March 2026, spring forward at 2:00 (10:00Z)', () {
      // Midnight of the 8th is still PST: the day is 23 hours long.
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 3, 7, 20)),
        DateTime.utc(2026, 3, 8, 8),
      );
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 3, 8, 9, 59)),
        DateTime.utc(2026, 3, 9, 7),
      );
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 3, 8, 10)),
        DateTime.utc(2026, 3, 9, 7),
      );
      expect(pacificDay(DateTime.utc(2026, 3, 8, 9, 59)), '2026-03-08');
      expect(pacificDay(DateTime.utc(2026, 3, 9, 6, 59)), '2026-03-08');
      expect(pacificDay(DateTime.utc(2026, 3, 9, 7)), '2026-03-09');
    });

    test('1 November 2026, fall back at 2:00 (09:00Z)', () {
      // Midnight of the 1st is still PDT: the day is 25 hours long.
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 10, 31, 20)),
        DateTime.utc(2026, 11, 1, 7),
      );
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 11, 1, 7)),
        DateTime.utc(2026, 11, 2, 8),
      );
      // The repeated hour 01:00-02:00: 08:30Z is 01:30 PDT, 09:30Z 01:30 PST.
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 11, 1, 8, 30)),
        DateTime.utc(2026, 11, 2, 8),
      );
      expect(
        pacificMidnightAfter(DateTime.utc(2026, 11, 1, 9, 30)),
        DateTime.utc(2026, 11, 2, 8),
      );
      expect(pacificDay(DateTime.utc(2026, 11, 2, 7, 59)), '2026-11-01');
      expect(pacificDay(DateTime.utc(2026, 11, 2, 8)), '2026-11-02');
    });

    test('pacificDay', () {
      expect(pacificDay(DateTime.utc(2026, 11, 29, 7, 59)), '2026-11-28');
      expect(pacificDay(DateTime.utc(2026, 11, 29, 8)), '2026-11-29');
      expect(pacificDay(DateTime.utc(2026, 11, 30, 7, 59)), '2026-11-29');
      expect(pacificDay(DateTime.utc(2026, 7, 1, 6, 59)), '2026-06-30');
      expect(pacificDay(DateTime.utc(2026, 7, 1, 7)), '2026-07-01');
    });

    test('pacificMonthStart', () {
      expect(
        pacificMonthStart(DateTime.utc(2026, 11, 29, 22)),
        DateTime.utc(2026, 11, 1, 7),
      );
      // 2026-12-01 03:00Z is still the 30th of November in Pacific time.
      expect(
        pacificMonthStart(DateTime.utc(2026, 12, 1, 3)),
        DateTime.utc(2026, 11, 1, 7),
      );
      expect(
        pacificMonthStart(DateTime.utc(2026, 12, 1, 8)),
        DateTime.utc(2026, 12, 1, 8),
      );
      // March: the month starts in PST, April in PDT.
      expect(
        pacificMonthStart(DateTime.utc(2026, 3, 20)),
        DateTime.utc(2026, 3, 1, 8),
      );
      expect(
        pacificMonthStart(DateTime.utc(2026, 4, 20)),
        DateTime.utc(2026, 4, 1, 7),
      );
      expect(
        pacificMonthStart(DateTime.utc(2027, 1, 1, 7)),
        DateTime.utc(2026, 12, 1, 8),
      );
    });

    test('pacificDayRuns', () {
      // A plain week: one run of 86400s days.
      var runs = pacificDayRuns(
        DateTime.utc(2026, 11, 23, 8),
        DateTime.utc(2026, 11, 30, 8),
      );
      expect(runs.length, 1);
      expect(runs.single.start, DateTime.utc(2026, 11, 23, 8));
      expect(runs.single.end, DateTime.utc(2026, 11, 30, 8));
      expect(runs.single.periodSeconds, 86400);

      // Around 8 March: before, the 23 hour day alone, after.
      runs = pacificDayRuns(
        DateTime.utc(2026, 3, 6, 8),
        DateTime.utc(2026, 3, 11, 7),
      );
      expect(
        [for (var r in runs) (r.start, r.end, r.periodSeconds)],
        [
          (DateTime.utc(2026, 3, 6, 8), DateTime.utc(2026, 3, 8, 8), 86400),
          (DateTime.utc(2026, 3, 8, 8), DateTime.utc(2026, 3, 9, 7), 82800),
          (DateTime.utc(2026, 3, 9, 7), DateTime.utc(2026, 3, 11, 7), 86400),
        ],
      );

      // Around 1 November: the 25 hour day alone.
      runs = pacificDayRuns(
        DateTime.utc(2026, 10, 30, 7),
        DateTime.utc(2026, 11, 4, 8),
      );
      expect(
        [for (var r in runs) (r.start, r.end, r.periodSeconds)],
        [
          (DateTime.utc(2026, 10, 30, 7), DateTime.utc(2026, 11, 1, 7), 86400),
          (DateTime.utc(2026, 11, 1, 7), DateTime.utc(2026, 11, 2, 8), 90000),
          (DateTime.utc(2026, 11, 2, 8), DateTime.utc(2026, 11, 4, 8), 86400),
        ],
      );
    });

    test('pacificDayStartOffset', () {
      expect(
        pacificDayStartOffset(DateTime.utc(2026, 3, 10, 12), -6),
        DateTime.utc(2026, 3, 4, 8),
      );
      expect(
        pacificDayStartOffset(DateTime.utc(2026, 11, 2, 12), -2),
        DateTime.utc(2026, 10, 31, 7),
      );
    });
  });
}
