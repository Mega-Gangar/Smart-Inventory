import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sizer/sizer.dart';
import 'package:smart_inventory/main.dart';
import 'package:smart_inventory/services/chart_aggregator.dart';
import 'package:smart_inventory/services/chart_db_service.dart';
import 'package:smart_inventory/services/filters.dart';
import 'package:smart_inventory/widgets/chart_filter_bar.dart';

final DateTime _kMinPickerDate = DateTime(2020);

DateTimeRange _clampDateRange(
    DateTimeRange range,
    DateTime firstDate,
    DateTime lastDate,
    ) {
  DateTime clampDate(DateTime date) {
    final normalized = DateUtils.dateOnly(date.isUtc ? date.toLocal() : date);
    if (normalized.isBefore(firstDate)) return firstDate;
    if (normalized.isAfter(lastDate)) return lastDate;
    return normalized;
  }

  final start = clampDate(range.start);
  final end = clampDate(range.end);
  return start.isAfter(end)
      ? DateTimeRange(start: end, end: end)
      : DateTimeRange(start: start, end: end);
}

class ProfitBarChart extends StatefulWidget {
  final int refreshTrigger;

  const ProfitBarChart({super.key, this.refreshTrigger = 0});

  @override
  State<ProfitBarChart> createState() => _ProfitBarChartState();
}

class _ProfitBarChartState extends State<ProfitBarChart> {
  GraphFilter _selectedFilter = GraphFilter.last7Days;
  DateTimeRange? _customRange;

  DbChartSeries? _series;
  bool _isLoading = false;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _loadChartData(notifyOnStart: false);
  }

  @override
  void didUpdateWidget(covariant ProfitBarChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshTrigger != oldWidget.refreshTrigger) {
      _loadChartData(notifyOnStart: false);
    }
  }

  void _loadChartData({required bool notifyOnStart}) {
    final int requestId = ++_requestId;
    final filter = _selectedFilter;
    final customRange = _customRange;

    if (notifyOnStart) {
      setState(() => _isLoading = true);
    } else {
      _isLoading = true;
    }

    unawaited(
      ChartDbService.getChartSeries(
        filter: filter,
        customRange: customRange,
        includeCost: true,
      )
          .then((result) {
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _series = result;
          _isLoading = false;
        });
      })
          .catchError((Object error, StackTrace stackTrace) {
        debugPrint('ProfitBarChart SQL load error: $error');
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _series ??= DbChartSeries.empty;
          _isLoading = false;
        });
      }),
    );
  }

  String _chartTitle() => switch (_selectedFilter) {
    GraphFilter.today => "Today's Performance",
    GraphFilter.last7Days => 'Weekly Performance',
    GraphFilter.custom => 'Performance Overview',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colorScheme = theme.colorScheme;
    final Color revenueColor = isDark ? Colors.greenAccent : Colors.green;
    final Color costColor = isDark ? Colors.orangeAccent : Colors.orange;
    final series = _series;
    final double rawMax = (series != null && series.maxBarValue.isFinite)
        ? series.maxBarValue
        : 0.0;
    final double maxYValue = rawMax <= 0 ? 100.0 : rawMax * 1.35;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(4.w, 1.2.h, 4.w, 0.6.h),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  _chartTitle(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 17.sp,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _LegendItem(
                    label: 'Rev',
                    color: revenueColor,
                    isDark: isDark,
                  ),
                  const SizedBox(width: 10),
                  _LegendItem(label: 'Cost', color: costColor, isDark: isDark),
                ],
              ),
            ],
          ),
        ),
        ChartFilterBar(
          selectedFilter: _selectedFilter,
          customRange: _customRange,
          granularityLabel:
          _selectedFilter == GraphFilter.custom && series != null
              ? series.granularityLabel
              : null,
          padding: EdgeInsets.symmetric(horizontal: 4.w, vertical: 0.5.h),
          onFilterSelected: (filter) {
            if (_selectedFilter == filter) return;
            _selectedFilter = filter;
            _loadChartData(notifyOnStart: true);
          },
          onCustomRangePicked: (pickedRange) {
            _customRange = pickedRange;
            _selectedFilter = GraphFilter.custom;
            _loadChartData(notifyOnStart: true);
          },
        ),
        if (_isLoading && series != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 4.w),
            child: const LinearProgressIndicator(minHeight: 2),
          ),
        RepaintBoundary(
          child: Container(
            height: 250,
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 14),
            child: series == null
                ? const Center(child: CircularProgressIndicator.adaptive())
                : !series.hasAnySale
                ? const Center(
              child: Text(
                'No sales data for this period',
                style: TextStyle(color: Colors.grey),
              ),
            )
                : LayoutBuilder(
              builder: (context, constraints) {
                final int bucketCount = series.buckets.length;
                final double availablePerGroup = math.max(
                  12.0,
                  (constraints.maxWidth - 20) / math.max(1, bucketCount),
                );
                final double barWidth = ((availablePerGroup * 0.50) / 2)
                    .clamp(4.0, 13.0);
                final double barsSpace = barWidth >= 8.0 ? 3.0 : 2.0;
                final int maxLabels = (constraints.maxWidth / 54)
                    .floor()
                    .clamp(3, 6);
                final Set<int> visibleLabels =
                ChartAggregator.visibleLabelIndices(
                  bucketCount,
                  maxLabels: maxLabels,
                );

                final Color bgRodColor = isDark
                    ? Colors.white.withValues(alpha: 0.05)
                    : Colors.grey.shade100;

                return BarChart(
                  BarChartData(
                    alignment: BarChartAlignment.spaceAround,
                    minY: 0,
                    maxY: maxYValue,
                    barTouchData: BarTouchData(
                      touchTooltipData: BarTouchTooltipData(
                        fitInsideHorizontally: true,
                        fitInsideVertically: true,
                        getTooltipColor: (group) => isDark
                            ? const Color(0xFF333333)
                            : Colors.grey.shade900,
                        getTooltipItem: (group, groupIndex, rod, rodIndex) {
                          final String periodLabel =
                          (groupIndex >= 0 &&
                              groupIndex < bucketCount)
                              ? series.buckets[groupIndex].tooltipLabel
                              : '';
                          final String metric = rodIndex == 0
                              ? 'Revenue'
                              : 'Cost';
                          return BarTooltipItem(
                            '$periodLabel\n$metric: ${formatter.format(rod.toY)}',
                            TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5.sp,
                            ),
                          );
                        },
                      ),
                    ),
                    titlesData: FlTitlesData(
                      show: true,
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          interval: 1,
                          reservedSize: 28,
                          getTitlesWidget: (value, meta) {
                            final int index = value.round();
                            if ((value - index).abs() > 0.01 ||
                                !visibleLabels.contains(index) ||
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
                                  fontWeight: FontWeight.bold,
                                  color: isDark
                                      ? Colors.white70
                                      : Colors.black87,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      leftTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      topTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      rightTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                    ),
                    gridData: const FlGridData(show: false),
                    borderData: FlBorderData(show: false),
                    barGroups: List<BarChartGroupData>.generate(
                      bucketCount,
                          (index) {
                        final bucket = series.buckets[index];
                        final double rev =
                        bucket.revenue.isFinite && bucket.revenue > 0
                            ? bucket.revenue
                            : 0.0;
                        final double cost =
                        bucket.cost.isFinite && bucket.cost > 0
                            ? bucket.cost
                            : 0.0;
                        return BarChartGroupData(
                          x: index,
                          barsSpace: barsSpace,
                          barRods: [
                            BarChartRodData(
                              toY: rev,
                              color: revenueColor,
                              width: barWidth,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(3),
                              ),
                              backDrawRodData: BackgroundBarChartRodData(
                                show: true,
                                toY: maxYValue,
                                color: bgRodColor,
                              ),
                            ),
                            BarChartRodData(
                              toY: cost,
                              color: costColor,
                              width: barWidth,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(3),
                              ),
                              backDrawRodData: BackgroundBarChartRodData(
                                show: true,
                                toY: maxYValue,
                                color: bgRodColor,
                              ),
                            ),
                          ],
                        );
                      },
                      growable: false,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  final String label;
  final Color color;
  final bool isDark;

  const _LegendItem({
    required this.label,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5.sp,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white70 : Colors.grey.shade700,
          ),
        ),
      ],
    );
  }
}

// --- Profit Breakdown Section ---

class ProfitBreakdownWidget extends StatefulWidget {
  final int refreshTrigger;

  const ProfitBreakdownWidget({super.key, this.refreshTrigger = 0});

  @override
  State<ProfitBreakdownWidget> createState() => _ProfitBreakdownWidgetState();
}

class _ProfitBreakdownWidgetState extends State<ProfitBreakdownWidget> {
  static final DateFormat _shortMonthFormat = DateFormat('MMM');

  BreakdownFilter _selectedFilter = BreakdownFilter.thisMonth;
  DateTimeRange? _customRange;

  DbBreakdownMetrics? _metrics;
  bool _isLoading = false;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _loadMetrics(notifyOnStart: false);
  }

  @override
  void didUpdateWidget(covariant ProfitBreakdownWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshTrigger != oldWidget.refreshTrigger) {
      _loadMetrics(notifyOnStart: false);
    }
  }

  void _loadMetrics({required bool notifyOnStart}) {
    final int requestId = ++_requestId;
    final filter = _selectedFilter;
    final customRange = _customRange;

    if (notifyOnStart) {
      setState(() => _isLoading = true);
    } else {
      _isLoading = true;
    }

    unawaited(
      ChartDbService.getBreakdownMetrics(
        filter: filter,
        customRange: customRange,
      )
          .then((computed) {
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _metrics = computed;
          _isLoading = false;
        });
      })
          .catchError((Object error, StackTrace stackTrace) {
        debugPrint('ProfitBreakdownWidget SQL load error: $error');
        if (!mounted || requestId != _requestId) return;
        setState(() {
          _metrics ??= DbBreakdownMetrics(
            periodRevenue: 0.0,
            periodCost: 0.0,
            periodNet: 0.0,
            todayNet: 0.0,
            computedAt: DateTime.now(),
          );
          _isLoading = false;
        });
      }),
    );
  }

  Future<void> _selectCustomDateRange(BuildContext context) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final firstDate = today.isBefore(_kMinPickerDate) ? today : _kMinPickerDate;
    final defaultRange = DateTimeRange(
      start: DateTime(today.year, today.month, 1),
      end: today,
    );
    final initialRange = _clampDateRange(
      _customRange ?? defaultRange,
      firstDate,
      today,
    );

    final pickedRange = await showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: today,
      initialDateRange: initialRange,
    );

    if (pickedRange == null || !mounted) return;
    _customRange = pickedRange;
    _selectedFilter = BreakdownFilter.custom;
    _loadMetrics(notifyOnStart: true);
  }

  void _handleChipSelected(
      BuildContext context,
      BreakdownFilter filterValue,
      bool selected,
      ) {
    if (filterValue == BreakdownFilter.custom) {
      unawaited(_selectCustomDateRange(context));
      return;
    }
    if (!selected || _selectedFilter == filterValue) return;
    _selectedFilter = filterValue;
    _loadMetrics(notifyOnStart: true);
  }

  String _getFilterLabel(DateTime referenceNow) {
    switch (_selectedFilter) {
      case BreakdownFilter.thisMonth:
        return "This Month's";
      case BreakdownFilter.lastMonth:
        final lastMonth = DateTime(
          referenceNow.year,
          referenceNow.month - 1,
          1,
        );
        return "${_shortMonthFormat.format(lastMonth)}'s";
      case BreakdownFilter.thisYear:
        return "This Year's";
      case BreakdownFilter.custom:
        if (_customRange != null) {
          return ChartAggregator.formatRangeLabel(
            _customRange!.start,
            _customRange!.end,
            now: referenceNow,
          );
        }
        return 'Custom Range';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final metrics = _metrics;
    final DateTime referenceNow = metrics?.computedAt ?? DateTime.now();
    final String filterLabel = _getFilterLabel(referenceNow);

    final Color revenueColor = isDark
        ? Colors.lightBlueAccent
        : Colors.blue.shade700;
    final Color costColor = isDark
        ? Colors.orangeAccent
        : Colors.orange.shade800;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Profit Breakdown',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 17.sp,
              color: colorScheme.onSurface,
            ),
          ),
          SizedBox(height: 1.h),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _BreakdownChip(
                  label: 'This Month',
                  icon: Icons.calendar_view_month_rounded,
                  isSelected: _selectedFilter == BreakdownFilter.thisMonth,
                  theme: theme,
                  onSelected: (selected) => _handleChipSelected(
                    context,
                    BreakdownFilter.thisMonth,
                    selected,
                  ),
                ),
                SizedBox(width: 2.w),
                _BreakdownChip(
                  label: 'Last Month',
                  icon: Icons.history_rounded,
                  isSelected: _selectedFilter == BreakdownFilter.lastMonth,
                  theme: theme,
                  onSelected: (selected) => _handleChipSelected(
                    context,
                    BreakdownFilter.lastMonth,
                    selected,
                  ),
                ),
                SizedBox(width: 2.w),
                _BreakdownChip(
                  label: 'This Year',
                  icon: Icons.calendar_today_rounded,
                  isSelected: _selectedFilter == BreakdownFilter.thisYear,
                  theme: theme,
                  onSelected: (selected) => _handleChipSelected(
                    context,
                    BreakdownFilter.thisYear,
                    selected,
                  ),
                ),
                SizedBox(width: 2.w),
                _BreakdownChip(
                  label: 'Custom',
                  icon: Icons.tune_rounded,
                  isSelected: _selectedFilter == BreakdownFilter.custom,
                  theme: theme,
                  onSelected: (selected) => _handleChipSelected(
                    context,
                    BreakdownFilter.custom,
                    selected,
                  ),
                ),
              ],
            ),
          ),
          if (_selectedFilter == BreakdownFilter.custom &&
              _customRange != null) ...[
            SizedBox(height: 0.6.h),
            Semantics(
              button: true,
              label: 'Edit custom breakdown date range',
              child: InkWell(
                borderRadius: const BorderRadius.all(Radius.circular(8)),
                onTap: () => unawaited(_selectCustomDateRange(context)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 2,
                  ),
                  child: Text(
                    'Range: ${ChartAggregator.formatRangeLabel(_customRange!.start, _customRange!.end, now: referenceNow)}',
                    style: TextStyle(
                      fontSize: 13.5.sp,
                      color: isDark ? Colors.white60 : Colors.grey.shade600,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (_isLoading && metrics != null) ...[
            const LinearProgressIndicator(minHeight: 2),
            const SizedBox(height: 8),
          ],
          if (metrics == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator.adaptive()),
            )
          else ...[
            _PeriodTile(
              label: metrics.todayNet < 0 ? "Today's Loss" : "Today's Profit",
              amount: metrics.todayNet,
              isDark: isDark,
            ),
            _PeriodTile(
              label: '$filterLabel Revenue',
              amount: metrics.periodRevenue,
              customColor: revenueColor,
              isDark: isDark,
            ),
            _PeriodTile(
              label: '$filterLabel Cost',
              amount: metrics.periodCost,
              customColor: costColor,
              isDark: isDark,
            ),
            _PeriodTile(
              label: metrics.periodNet < 0
                  ? '$filterLabel Loss'
                  : '$filterLabel Profit',
              amount: metrics.periodNet,
              isDark: isDark,
            ),
          ],
        ],
      ),
    );
  }
}

class _BreakdownChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final ThemeData theme;
  final ValueChanged<bool> onSelected;

  const _BreakdownChip({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.theme,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return ChoiceChip(
      label: Text(label),
      avatar: Icon(
        icon,
        size: 16.sp,
        color: isSelected
            ? colorScheme.primary
            : (isDark ? Colors.white70 : Colors.grey.shade700),
      ),
      selected: isSelected,
      showCheckmark: false,
      selectedColor: colorScheme.primary.withValues(alpha: 0.15),
      backgroundColor: theme.cardColor,
      labelStyle: TextStyle(
        fontSize: 15.sp,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        color: isSelected
            ? colorScheme.primary
            : (isDark ? Colors.white70 : Colors.grey.shade800),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        side: BorderSide(
          color: isSelected
              ? colorScheme.primary
              : (isDark ? Colors.white12 : Colors.grey.shade300),
        ),
      ),
      onSelected: onSelected,
    );
  }
}

class _PeriodTile extends StatelessWidget {
  final String label;
  final double amount;
  final Color? customColor;
  final bool isDark;

  const _PeriodTile({
    required this.label,
    required this.amount,
    required this.isDark,
    this.customColor,
  });

  @override
  Widget build(BuildContext context) {
    final bool isLoss = amount < 0;
    final Color defaultColor = isLoss
        ? (isDark ? Colors.redAccent : Colors.red)
        : (isDark ? Colors.greenAccent : Colors.green);
    final Color textColor = customColor ?? defaultColor;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: textColor.withValues(alpha: 0.08),
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        border: Border.all(color: textColor.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5.sp),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                formatter.format(amount),
                maxLines: 1,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16.5.sp,
                  color: textColor,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}