import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sizer/sizer.dart';
import 'package:smart_inventory/main.dart';
import 'package:smart_inventory/services/chart_aggregator.dart';
import 'package:smart_inventory/services/filters.dart';
import 'package:smart_inventory/widgets/chart_filter_bar.dart';

const int _kIsolateThreshold = 500;

/// Copies only `date` and `total` into plain isolate-safe maps (`items` is unused here).
List<Map<String, dynamic>> _projectRevenueSalesForIsolate(
  List<Map<String, dynamic>> sales,
) {
  return List<Map<String, dynamic>>.generate(sales.length, (i) {
    final sale = sales[i];
    return <String, dynamic>{'date': sale['date'], 'total': sale['total']};
  }, growable: false);
}

class RevenueGraph extends StatefulWidget {
  final List<Map<String, dynamic>> sales;

  const RevenueGraph({super.key, required this.sales});

  @override
  State<RevenueGraph> createState() => _RevenueGraphState();
}

class _RevenueGraphState extends State<RevenueGraph> {
  GraphFilter _selectedFilter = GraphFilter.today;
  DateTimeRange? _customRange;

  ChartSeriesResult? _series;
  List<FlSpot> _spots = const [];
  double _minRevenue = 0.0;
  bool _isComputing = false;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _scheduleRecompute(notifyOnStart: false);
  }

  @override
  void didUpdateWidget(covariant RevenueGraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sales != oldWidget.sales) {
      _scheduleRecompute(notifyOnStart: false);
    }
  }

  void _applySeries(ChartSeriesResult series) {
    _series = series;
    if (!series.hasAnySale || series.buckets.isEmpty) {
      _spots = const [];
      _minRevenue = 0.0;
      return;
    }

    double minRev = 0.0;
    _spots = List<FlSpot>.generate(series.buckets.length, (i) {
      final raw = series.buckets[i].revenue;
      final double y = raw.isFinite ? raw : 0.0;
      if (y < minRev) minRev = y;
      return FlSpot(i.toDouble(), y);
    }, growable: false);
    _minRevenue = minRev;
  }

  /// Filters, aggregates, and builds chart spots outside of `build()`.
  void _scheduleRecompute({required bool notifyOnStart}) {
    final int requestId = ++_requestId;

    if (widget.sales.length < _kIsolateThreshold) {
      final result = ChartAggregator.aggregate(
        sales: widget.sales,
        filter: _selectedFilter,
        customRange: _customRange,
        kind: ChartKind.line,
        includeCost: false,
      );
      if (notifyOnStart) {
        setState(() {
          _applySeries(result);
          _isComputing = false;
        });
      } else {
        _applySeries(result);
        _isComputing = false;
      }
      return;
    }

    if (notifyOnStart) {
      setState(() => _isComputing = true);
    } else {
      _isComputing = true;
    }

    final projectedSales = _projectRevenueSalesForIsolate(widget.sales);
    final filter = _selectedFilter;
    final customRange = _customRange;

    unawaited(
      ChartAggregator.aggregateAsync(
            sales: projectedSales,
            filter: filter,
            customRange: customRange,
            kind: ChartKind.line,
            includeCost: false,
            isolateThreshold: _kIsolateThreshold,
          )
          .then((result) {
            if (!mounted || requestId != _requestId) return;
            setState(() {
              _applySeries(result);
              _isComputing = false;
            });
          })
          .catchError((Object error, StackTrace stackTrace) {
            debugPrint('RevenueGraph isolate fallback: $error');
            if (!mounted || requestId != _requestId) return;
            final fallback = ChartAggregator.aggregate(
              sales: widget.sales,
              filter: filter,
              customRange: customRange,
              kind: ChartKind.line,
              includeCost: false,
            );
            setState(() {
              _applySeries(fallback);
              _isComputing = false;
            });
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final lineColor = isDark ? Colors.indigoAccent : Colors.indigo;
    final series = _series;
    final double rawMax = (series != null && series.maxRevenue.isFinite)
        ? series.maxRevenue
        : 0.0;
    final double maxY = rawMax <= 0 ? 100.0 : rawMax * 1.25;
    final double minY = _minRevenue < 0 ? _minRevenue * 1.15 : 0.0;
    final bool showStaticDots = _spots.length <= 14;
    final bool singlePoint = _spots.length == 1;
    final double minX = singlePoint ? -0.5 : 0.0;
    final double maxX = singlePoint
        ? 0.5
        : (_spots.length > 1 ? (_spots.length - 1).toDouble() : 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ChartFilterBar(
          selectedFilter: _selectedFilter,
          customRange: _customRange,
          granularityLabel:
              _selectedFilter == GraphFilter.custom && series != null
              ? series.granularityLabel
              : null,
          padding: EdgeInsets.symmetric(horizontal: 3.w, vertical: 0.5.h),
          onFilterSelected: (filter) {
            if (_selectedFilter == filter) return;
            _selectedFilter = filter;
            _scheduleRecompute(notifyOnStart: true);
          },
          onCustomRangePicked: (pickedRange) {
            _customRange = pickedRange;
            _selectedFilter = GraphFilter.custom;
            _scheduleRecompute(notifyOnStart: true);
          },
        ),
        if (_isComputing && series != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 3.w),
            child: const LinearProgressIndicator(minHeight: 2),
          ),
        RepaintBoundary(
          child: Semantics(
            label: series == null
                ? 'Loading revenue chart'
                : _spots.isEmpty
                ? 'Revenue chart: no sales data for this period'
                : 'Revenue line chart showing ${series.granularityLabel} buckets',
            child: Container(
              height: 220,
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
              child: series == null
                  ? const Center(child: CircularProgressIndicator.adaptive())
                  : _spots.isEmpty
                  ? const Center(
                      child: Text(
                        'No sales data for this period',
                        style: TextStyle(color: Colors.grey),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final int bucketCount = series.buckets.length;
                        final int maxLabels = (constraints.maxWidth / 64)
                            .floor()
                            .clamp(3, 6);
                        final Set<int> visibleLabels =
                            ChartAggregator.visibleLabelIndices(
                              bucketCount,
                              maxLabels: maxLabels,
                            );

                        return LineChart(
                          LineChartData(
                            minX: minX,
                            maxX: maxX,
                            minY: minY,
                            maxY: maxY,
                            lineTouchData: LineTouchData(
                              handleBuiltInTouches: true,
                              getTouchedSpotIndicator: (barData, spotIndexes) {
                                return spotIndexes
                                    .map(
                                      (_) => TouchedSpotIndicatorData(
                                        const FlLine(
                                          color: Colors.transparent,
                                          strokeWidth: 0,
                                        ),
                                        FlDotData(
                                          show: true,
                                          getDotPainter:
                                              (spot, percent, bar, index) =>
                                                  FlDotCirclePainter(
                                                    radius: 5,
                                                    color: lineColor,
                                                    strokeWidth: 2,
                                                    strokeColor: isDark
                                                        ? const Color(
                                                            0xFF1E1E1E,
                                                          )
                                                        : Colors.white,
                                                  ),
                                        ),
                                      ),
                                    )
                                    .toList(growable: false);
                              },
                              touchTooltipData: LineTouchTooltipData(
                                tooltipMargin: 16,
                                fitInsideHorizontally: true,
                                fitInsideVertically: false,
                                getTooltipColor: (_) => isDark
                                    ? const Color(0xFF333333)
                                    : Colors.grey.shade900,
                                getTooltipItems: (touchedBarSpots) {
                                  return touchedBarSpots
                                      .map((barSpot) {
                                        final int index = barSpot.x.round();
                                        final String label =
                                            (index >= 0 && index < bucketCount)
                                            ? series.buckets[index].tooltipLabel
                                            : '';
                                        return LineTooltipItem(
                                          '$label\n${formatter.format(barSpot.y)}',
                                          TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13.5.sp,
                                          ),
                                        );
                                      })
                                      .toList(growable: false);
                                },
                              ),
                            ),
                            // Keep all grid and border lines disabled (no horizontal lines).
                            gridData: const FlGridData(show: false),
                            borderData: FlBorderData(show: false),
                            titlesData: FlTitlesData(
                              show: true,
                              leftTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              topTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              rightTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              bottomTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  interval: 1,
                                  reservedSize: 28,
                                  getTitlesWidget: (value, meta) {
                                    if ((value - value.roundToDouble()).abs() >
                                        0.01) {
                                      return const SizedBox.shrink();
                                    }
                                    final int index = value.round();
                                    if (!visibleLabels.contains(index) ||
                                        index < 0 ||
                                        index >= bucketCount) {
                                      return const SizedBox.shrink();
                                    }
                                    return Padding(
                                      padding: const EdgeInsets.only(top: 8.0),
                                      child: Text(
                                        series.buckets[index].axisLabel,
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          fontSize: 12.sp,
                                          fontWeight: FontWeight.w600,
                                          color: isDark
                                              ? Colors.white70
                                              : Colors.indigo.shade700,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                            lineBarsData: [
                              LineChartBarData(
                                spots: _spots,
                                isCurved: _spots.length > 2,
                                preventCurveOverShooting: true,
                                color: lineColor,
                                barWidth: _spots.length > 15 ? 2.4 : 3.0,
                                dotData: FlDotData(show: showStaticDots),
                                belowBarData: BarAreaData(
                                  show: true,
                                  color: lineColor.withValues(alpha: 0.12),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
