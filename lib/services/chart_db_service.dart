import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_inventory/database/database_helper.dart';
import 'package:smart_inventory/services/chart_aggregator.dart';
import 'package:smart_inventory/services/filters.dart';
import 'package:sqflite/sqflite.dart';

class DbChartBucket {
  final String axisLabel;
  final String tooltipLabel;
  final double revenue;
  final double cost;

  const DbChartBucket({
    required this.axisLabel,
    required this.tooltipLabel,
    required this.revenue,
    required this.cost,
  });
}

class DbChartSeries {
  final List<DbChartBucket> buckets;
  final String granularityLabel;
  final bool hasAnySale;
  final double maxRevenue;
  final double maxBarValue;

  const DbChartSeries({
    required this.buckets,
    required this.granularityLabel,
    required this.hasAnySale,
    required this.maxRevenue,
    required this.maxBarValue,
  });

  static const DbChartSeries empty = DbChartSeries(
    buckets: [],
    granularityLabel: '',
    hasAnySale: false,
    maxRevenue: 0.0,
    maxBarValue: 0.0,
  );
}

class DbBreakdownMetrics {
  final double periodRevenue;
  final double periodCost;
  final double periodNet;
  final double todayNet;
  final DateTime computedAt;

  const DbBreakdownMetrics({
    required this.periodRevenue,
    required this.periodCost,
    required this.periodNet,
    required this.todayNet,
    required this.computedAt,
  });
}

enum _SqlBucketMode { fourHour, daily, weekly, monthly, yearly }

class _BucketTotals {
  double revenue = 0.0;
  double cost = 0.0;
  int count = 0;
}

class ChartDbService {
  ChartDbService._();

  static const int _chunkSize = 2000;
  static bool? _hasTotalCostColumn;
  static bool _supportsJson1 = true;

  static final DateFormat _weekdayFormat = DateFormat('E');
  static final DateFormat _shortDateFormat = DateFormat('d MMM');
  static final DateFormat _tooltipDayFormat = DateFormat('EEE, d MMM');
  static final DateFormat _fullDateFormat = DateFormat('d MMM yyyy');
  static final DateFormat _monthShortFormat = DateFormat('MMM');
  static final DateFormat _monthShortYearFormat = DateFormat("MMM ''yy");
  static final DateFormat _monthFullFormat = DateFormat('MMM yyyy');

  static const List<String> _slotAxisLabels = [
    '12AM',
    '4AM',
    '8AM',
    '12PM',
    '4PM',
    '8PM',
  ];

  static const List<String> _slotTooltipLabels = [
    '12 AM - 4 AM',
    '4 AM - 8 AM',
    '8 AM - 12 PM',
    '12 PM - 4 PM',
    '4 PM - 8 PM',
    '8 PM - 12 AM',
  ];

  static String _formatDateOnly(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static String _formatYearMonth(int year, int month) {
    final y = year.toString().padLeft(4, '0');
    final m = month.toString().padLeft(2, '0');
    return '$y-$m';
  }

  static int _inclusiveDays(DateTime start, DateTime end) {
    final utcStart = DateTime.utc(start.year, start.month, start.day);
    final utcEnd = DateTime.utc(end.year, end.month, end.day);
    return utcEnd.difference(utcStart).inDays + 1;
  }

  static double _toDouble(dynamic value) {
    if (value is num) {
      final d = value.toDouble();
      return d.isFinite ? d : 0.0;
    }
    final parsed = double.tryParse(value?.toString() ?? '') ?? 0.0;
    return parsed.isFinite ? parsed : 0.0;
  }

  static int _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static Future<bool> _checkHasTotalCostColumn(Database db) async {
    if (_hasTotalCostColumn != null) return _hasTotalCostColumn!;
    try {
      final info = await db.rawQuery('PRAGMA table_info(sales)');
      _hasTotalCostColumn = info.any(
        (col) => col['name']?.toString().toLowerCase() == 'total_cost',
      );
    } catch (_) {
      _hasTotalCostColumn = false;
    }
    return _hasTotalCostColumn!;
  }

  static String _sqlCostExpr({required bool hasTotalCostColumn}) {
    if (hasTotalCostColumn) {
      return 'COALESCE(SUM(s.total_cost), 0.0)';
    }
    return '''
      COALESCE(
        SUM(
          CASE
            WHEN s.items IS NOT NULL AND json_valid(s.items) THEN (
              SELECT COALESCE(
                SUM(
                  COALESCE(
                    CAST(json_extract(j.value, '\$.cost') AS REAL),
                    CAST(json_extract(j.value, '\$.cost_price') AS REAL),
                    0.0
                  ) * COALESCE(
                    CAST(json_extract(j.value, '\$.qty') AS REAL),
                    CAST(json_extract(j.value, '\$.quantity') AS REAL),
                    1.0
                  )
                ),
                0.0
              )
              FROM json_each(s.items) AS j
            )
            ELSE 0.0
          END
        ),
        0.0
      )
    ''';
  }

  static String _sqlBucketKeyExpr(_SqlBucketMode mode) {
    switch (mode) {
      case _SqlBucketMode.fourHour:
        return 'MIN(5, MAX(0, CAST(substr(s.date, 12, 2) AS INTEGER) / 4))';
      case _SqlBucketMode.daily:
      case _SqlBucketMode.weekly:
        return 'substr(s.date, 1, 10)';
      case _SqlBucketMode.monthly:
        return 'substr(s.date, 1, 7)';
      case _SqlBucketMode.yearly:
        return 'substr(s.date, 1, 4)';
    }
  }

  /// Queries the full `sales` table directly in SQLite and builds chart buckets.
  static Future<DbChartSeries> getChartSeries({
    required GraphFilter filter,
    DateTimeRange? customRange,
    required bool includeCost,
    DateTime? now,
  }) async {
    final referenceNow = now ?? DateTime.now();
    final today = DateTime(
      referenceNow.year,
      referenceNow.month,
      referenceNow.day,
    );

    late final DateTime startDate;
    late final DateTime endDateInclusive;

    switch (filter) {
      case GraphFilter.today:
        startDate = today;
        endDateInclusive = today;
      case GraphFilter.last7Days:
        startDate = DateTime(today.year, today.month, today.day - 6);
        endDateInclusive = today;
      case GraphFilter.custom:
        if (customRange != null) {
          final rawStart = customRange.start.isUtc
              ? customRange.start.toLocal()
              : customRange.start;
          final rawEnd = customRange.end.isUtc
              ? customRange.end.toLocal()
              : customRange.end;
          final s = DateTime(rawStart.year, rawStart.month, rawStart.day);
          final e = DateTime(rawEnd.year, rawEnd.month, rawEnd.day);
          if (e.isBefore(s)) {
            startDate = e;
            endDateInclusive = s;
          } else {
            startDate = s;
            endDateInclusive = e;
          }
        } else {
          startDate = DateTime(today.year, today.month, today.day - 6);
          endDateInclusive = today;
        }
    }

    final endExclusive = DateTime(
      endDateInclusive.year,
      endDateInclusive.month,
      endDateInclusive.day + 1,
    );
    final totalDays = _inclusiveDays(startDate, endDateInclusive);

    final _SqlBucketMode mode;
    final String granularityLabel;
    if (filter == GraphFilter.today || totalDays == 1) {
      mode = _SqlBucketMode.fourHour;
      granularityLabel = '4-Hour';
    } else if (filter == GraphFilter.last7Days || totalDays <= 31) {
      mode = _SqlBucketMode.daily;
      granularityLabel = 'Daily';
    } else if (totalDays <= 120) {
      mode = _SqlBucketMode.weekly;
      granularityLabel = 'Weekly';
    } else if (totalDays <= 730) {
      mode = _SqlBucketMode.monthly;
      granularityLabel = 'Monthly';
    } else {
      mode = _SqlBucketMode.yearly;
      granularityLabel = 'Yearly';
    }

    final db = await DBProvider.db.database;
    final startStr = _formatDateOnly(startDate);
    final endStr = _formatDateOnly(endExclusive);

    final Map<String, _BucketTotals> rawBuckets = await _queryGroupedBuckets(
      db: db,
      startStr: startStr,
      endStr: endStr,
      mode: mode,
      includeCost: includeCost,
    );

    final buckets = _materializeBuckets(
      rawBuckets: rawBuckets,
      mode: mode,
      filter: filter,
      startDate: startDate,
      endDateInclusive: endDateInclusive,
      totalDays: totalDays,
    );

    bool hasAnySale = false;
    double maxRevenue = 0.0;
    double maxBarValue = 0.0;

    for (final totals in rawBuckets.values) {
      if (totals.count > 0) {
        hasAnySale = true;
        break;
      }
    }

    for (final bucket in buckets) {
      if (bucket.revenue > maxRevenue) maxRevenue = bucket.revenue;
      if (bucket.revenue > maxBarValue) maxBarValue = bucket.revenue;
      if (bucket.cost > maxBarValue) maxBarValue = bucket.cost;
    }

    return DbChartSeries(
      buckets: buckets,
      granularityLabel: granularityLabel,
      hasAnySale: hasAnySale,
      maxRevenue: maxRevenue,
      maxBarValue: maxBarValue,
    );
  }

  /// Queries Today's net and the selected period's Revenue/Cost/Net across the whole DB.
  static Future<DbBreakdownMetrics> getBreakdownMetrics({
    required BreakdownFilter filter,
    DateTimeRange? customRange,
    DateTime? now,
  }) async {
    final referenceNow = now ?? DateTime.now();
    final todayStart = DateTime(
      referenceNow.year,
      referenceNow.month,
      referenceNow.day,
    );
    final todayEndExclusive = DateTime(
      referenceNow.year,
      referenceNow.month,
      referenceNow.day + 1,
    );

    late final DateTime periodStart;
    late final DateTime periodEndExclusive;

    switch (filter) {
      case BreakdownFilter.thisMonth:
        periodStart = DateTime(referenceNow.year, referenceNow.month, 1);
        periodEndExclusive = DateTime(
          referenceNow.year,
          referenceNow.month + 1,
          1,
        );
      case BreakdownFilter.lastMonth:
        periodStart = DateTime(referenceNow.year, referenceNow.month - 1, 1);
        periodEndExclusive = DateTime(referenceNow.year, referenceNow.month, 1);
      case BreakdownFilter.thisYear:
        periodStart = DateTime(referenceNow.year, 1, 1);
        periodEndExclusive = DateTime(referenceNow.year + 1, 1, 1);
      case BreakdownFilter.custom:
        if (customRange != null) {
          final rawStart = customRange.start.isUtc
              ? customRange.start.toLocal()
              : customRange.start;
          final rawEnd = customRange.end.isUtc
              ? customRange.end.toLocal()
              : customRange.end;
          final s = DateTime(rawStart.year, rawStart.month, rawStart.day);
          final e = DateTime(rawEnd.year, rawEnd.month, rawEnd.day);
          if (e.isBefore(s)) {
            periodStart = e;
            periodEndExclusive = DateTime(s.year, s.month, s.day + 1);
          } else {
            periodStart = s;
            periodEndExclusive = DateTime(e.year, e.month, e.day + 1);
          }
        } else {
          periodStart = DateTime(referenceNow.year, referenceNow.month, 1);
          periodEndExclusive = todayEndExclusive;
        }
    }

    final db = await DBProvider.db.database;

    final results = await Future.wait([
      _queryPeriodTotals(
        db: db,
        startStr: _formatDateOnly(todayStart),
        endStr: _formatDateOnly(todayEndExclusive),
      ),
      _queryPeriodTotals(
        db: db,
        startStr: _formatDateOnly(periodStart),
        endStr: _formatDateOnly(periodEndExclusive),
      ),
    ]);

    final todayTotals = results[0];
    final periodTotals = results[1];

    return DbBreakdownMetrics(
      periodRevenue: periodTotals.revenue,
      periodCost: periodTotals.cost,
      periodNet: periodTotals.revenue - periodTotals.cost,
      todayNet: todayTotals.revenue - todayTotals.cost,
      computedAt: referenceNow,
    );
  }

  static Future<Map<String, _BucketTotals>> _queryGroupedBuckets({
    required Database db,
    required String startStr,
    required String endStr,
    required _SqlBucketMode mode,
    required bool includeCost,
  }) async {
    final bucketExpr = _sqlBucketKeyExpr(mode);

    if (!includeCost) {
      final rows = await db.rawQuery(
        '''
        SELECT
          $bucketExpr AS bucket_key,
          COALESCE(SUM(s.total), 0.0) AS revenue,
          COUNT(*) AS sale_count
        FROM sales s
        WHERE s.date >= ? AND s.date < ?
        GROUP BY bucket_key
      ''',
        [startStr, endStr],
      );

      return _rowsToBucketMap(rows, includeCost: false);
    }

    final hasTotalCost = await _checkHasTotalCostColumn(db);
    if (hasTotalCost || _supportsJson1) {
      try {
        final costExpr = _sqlCostExpr(hasTotalCostColumn: hasTotalCost);
        final rows = await db.rawQuery(
          '''
          SELECT
            $bucketExpr AS bucket_key,
            COALESCE(SUM(s.total), 0.0) AS revenue,
            $costExpr AS cost,
            COUNT(*) AS sale_count
          FROM sales s
          WHERE s.date >= ? AND s.date < ?
          GROUP BY bucket_key
        ''',
          [startStr, endStr],
        );

        return _rowsToBucketMap(rows, includeCost: true);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('ChartDbService SQLite JSON1 fallback triggered: $e');
        }
        _supportsJson1 = false;
      }
    }

    // Memory-safe chunked fallback (reads at most 2,000 rows per batch)
    return _streamBucketsInChunks(
      db: db,
      startStr: startStr,
      endStr: endStr,
      mode: mode,
    );
  }

  static Future<_BucketTotals> _queryPeriodTotals({
    required Database db,
    required String startStr,
    required String endStr,
  }) async {
    final hasTotalCost = await _checkHasTotalCostColumn(db);
    if (hasTotalCost || _supportsJson1) {
      try {
        final costExpr = _sqlCostExpr(hasTotalCostColumn: hasTotalCost);
        final rows = await db.rawQuery(
          '''
          SELECT
            COALESCE(SUM(s.total), 0.0) AS revenue,
            $costExpr AS cost,
            COUNT(*) AS sale_count
          FROM sales s
          WHERE s.date >= ? AND s.date < ?
        ''',
          [startStr, endStr],
        );

        final totals = _BucketTotals();
        if (rows.isNotEmpty) {
          totals.revenue = _toDouble(rows.first['revenue']);
          totals.cost = _toDouble(rows.first['cost']);
          totals.count = _toInt(rows.first['sale_count']);
        }
        return totals;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('ChartDbService period SQLite JSON1 fallback: $e');
        }
        _supportsJson1 = false;
      }
    }

    return _streamTotalsInChunks(db: db, startStr: startStr, endStr: endStr);
  }

  static Map<String, _BucketTotals> _rowsToBucketMap(
    List<Map<String, Object?>> rows, {
    required bool includeCost,
  }) {
    final map = <String, _BucketTotals>{};
    for (final row in rows) {
      final key = row['bucket_key']?.toString();
      if (key == null || key.isEmpty) continue;
      final totals = _BucketTotals()
        ..revenue = _toDouble(row['revenue'])
        ..cost = includeCost ? _toDouble(row['cost']) : 0.0
        ..count = _toInt(row['sale_count']);
      map[key] = totals;
    }
    return map;
  }

  static Future<Map<String, _BucketTotals>> _streamBucketsInChunks({
    required Database db,
    required String startStr,
    required String endStr,
    required _SqlBucketMode mode,
  }) async {
    final map = <String, _BucketTotals>{};
    String? lastDate;
    int? lastId;

    while (true) {
      final chunk = lastDate == null
          ? await db.rawQuery(
              '''
              SELECT id, date, total, items
              FROM sales
              WHERE date >= ? AND date < ?
              ORDER BY date ASC, id ASC
              LIMIT ?
            ''',
              [startStr, endStr, _chunkSize],
            )
          : await db.rawQuery(
              '''
              SELECT id, date, total, items
              FROM sales
              WHERE date >= ? AND date < ?
                AND (date > ? OR (date = ? AND id > ?))
              ORDER BY date ASC, id ASC
              LIMIT ?
            ''',
              [startStr, endStr, lastDate, lastDate, lastId, _chunkSize],
            );

      if (chunk.isEmpty) break;

      for (final sale in chunk) {
        final rawDate = ChartAggregator.parseDate(sale['date']);
        if (rawDate == null) continue;
        final localDate = rawDate.isUtc ? rawDate.toLocal() : rawDate;

        final String key = switch (mode) {
          _SqlBucketMode.fourHour =>
            (localDate.hour ~/ 4).clamp(0, 5).toString(),
          _SqlBucketMode.daily ||
          _SqlBucketMode.weekly => _formatDateOnly(localDate),
          _SqlBucketMode.monthly => _formatYearMonth(
            localDate.year,
            localDate.month,
          ),
          _SqlBucketMode.yearly => localDate.year.toString().padLeft(4, '0'),
        };

        final bucket = map.putIfAbsent(key, _BucketTotals.new);
        bucket.revenue += ChartAggregator.parseDouble(sale['total']);
        bucket.cost += ChartAggregator.parseSaleCost(sale['items']);
        bucket.count += 1;
      }

      if (chunk.length < _chunkSize) break;
      lastDate = chunk.last['date']?.toString();
      lastId = _toInt(chunk.last['id']);
      if (lastDate == null) break;
    }

    return map;
  }

  static Future<_BucketTotals> _streamTotalsInChunks({
    required Database db,
    required String startStr,
    required String endStr,
  }) async {
    final totals = _BucketTotals();
    String? lastDate;
    int? lastId;

    while (true) {
      final chunk = lastDate == null
          ? await db.rawQuery(
              '''
              SELECT id, date, total, items
              FROM sales
              WHERE date >= ? AND date < ?
              ORDER BY date ASC, id ASC
              LIMIT ?
            ''',
              [startStr, endStr, _chunkSize],
            )
          : await db.rawQuery(
              '''
              SELECT id, date, total, items
              FROM sales
              WHERE date >= ? AND date < ?
                AND (date > ? OR (date = ? AND id > ?))
              ORDER BY date ASC, id ASC
              LIMIT ?
            ''',
              [startStr, endStr, lastDate, lastDate, lastId, _chunkSize],
            );

      if (chunk.isEmpty) break;

      for (final sale in chunk) {
        totals.revenue += ChartAggregator.parseDouble(sale['total']);
        totals.cost += ChartAggregator.parseSaleCost(sale['items']);
        totals.count += 1;
      }

      if (chunk.length < _chunkSize) break;
      lastDate = chunk.last['date']?.toString();
      lastId = _toInt(chunk.last['id']);
      if (lastDate == null) break;
    }

    return totals;
  }

  static List<DbChartBucket> _materializeBuckets({
    required Map<String, _BucketTotals> rawBuckets,
    required _SqlBucketMode mode,
    required GraphFilter filter,
    required DateTime startDate,
    required DateTime endDateInclusive,
    required int totalDays,
  }) {
    switch (mode) {
      case _SqlBucketMode.fourHour:
        return List<DbChartBucket>.generate(6, (slot) {
          final totals = rawBuckets[slot.toString()];
          return DbChartBucket(
            axisLabel: _slotAxisLabels[slot],
            tooltipLabel: _slotTooltipLabels[slot],
            revenue: totals?.revenue ?? 0.0,
            cost: totals?.cost ?? 0.0,
          );
        }, growable: false);

      case _SqlBucketMode.daily:
        final bool useWeekday = filter == GraphFilter.last7Days;
        return List<DbChartBucket>.generate(totalDays, (offset) {
          final day = DateTime(
            startDate.year,
            startDate.month,
            startDate.day + offset,
          );
          final totals = rawBuckets[_formatDateOnly(day)];
          return DbChartBucket(
            axisLabel: useWeekday
                ? _weekdayFormat.format(day)
                : _shortDateFormat.format(day),
            tooltipLabel: useWeekday
                ? _tooltipDayFormat.format(day)
                : _fullDateFormat.format(day),
            revenue: totals?.revenue ?? 0.0,
            cost: totals?.cost ?? 0.0,
          );
        }, growable: false);

      case _SqlBucketMode.weekly:
        final int weekCount = ((totalDays - 1) ~/ 7) + 1;
        return List<DbChartBucket>.generate(weekCount, (weekIndex) {
          final int startOffset = weekIndex * 7;
          final int endOffset = (startOffset + 6) < (totalDays - 1)
              ? (startOffset + 6)
              : (totalDays - 1);
          final weekStart = DateTime(
            startDate.year,
            startDate.month,
            startDate.day + startOffset,
          );
          final weekEnd = DateTime(
            startDate.year,
            startDate.month,
            startDate.day + endOffset,
          );

          double rev = 0.0;
          double cost = 0.0;
          for (int d = startOffset; d <= endOffset; d++) {
            final day = DateTime(
              startDate.year,
              startDate.month,
              startDate.day + d,
            );
            final totals = rawBuckets[_formatDateOnly(day)];
            if (totals != null) {
              rev += totals.revenue;
              cost += totals.cost;
            }
          }

          final String startLabel = _shortDateFormat.format(weekStart);
          final String tooltip = startOffset == endOffset
              ? _fullDateFormat.format(weekStart)
              : '$startLabel - ${_shortDateFormat.format(weekEnd)}';

          return DbChartBucket(
            axisLabel: startLabel,
            tooltipLabel: tooltip,
            revenue: rev,
            cost: cost,
          );
        }, growable: false);

      case _SqlBucketMode.monthly:
        final bool sameYear = startDate.year == endDateInclusive.year;
        final buckets = <DbChartBucket>[];
        var cursor = DateTime(startDate.year, startDate.month, 1);
        final lastMonth = DateTime(
          endDateInclusive.year,
          endDateInclusive.month,
          1,
        );

        while (!cursor.isAfter(lastMonth)) {
          final totals =
              rawBuckets[_formatYearMonth(cursor.year, cursor.month)];
          buckets.add(
            DbChartBucket(
              axisLabel: sameYear
                  ? _monthShortFormat.format(cursor)
                  : _monthShortYearFormat.format(cursor),
              tooltipLabel: _monthFullFormat.format(cursor),
              revenue: totals?.revenue ?? 0.0,
              cost: totals?.cost ?? 0.0,
            ),
          );
          cursor = DateTime(cursor.year, cursor.month + 1, 1);
        }
        return buckets;

      case _SqlBucketMode.yearly:
        final buckets = <DbChartBucket>[];
        for (int year = startDate.year; year <= endDateInclusive.year; year++) {
          final key = year.toString().padLeft(4, '0');
          final totals = rawBuckets[key];
          buckets.add(
            DbChartBucket(
              axisLabel: year.toString(),
              tooltipLabel: year.toString(),
              revenue: totals?.revenue ?? 0.0,
              cost: totals?.cost ?? 0.0,
            ),
          );
        }
        return buckets;
    }
  }
}
