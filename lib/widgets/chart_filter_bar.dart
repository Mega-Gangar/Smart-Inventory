import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:sizer/sizer.dart';
import 'package:smart_inventory/services/chart_aggregator.dart';
import 'package:smart_inventory/services/filters.dart';

class ChartFilterBar extends StatelessWidget {
  static final DateTime _minPickerDate = DateTime(2020);

  final GraphFilter selectedFilter;
  final DateTimeRange? customRange;
  final String? granularityLabel;
  final ValueChanged<GraphFilter> onFilterSelected;
  final ValueChanged<DateTimeRange> onCustomRangePicked;
  final EdgeInsetsGeometry padding;

  const ChartFilterBar({
    super.key,
    required this.selectedFilter,
    required this.customRange,
    required this.onFilterSelected,
    required this.onCustomRangePicked,
    this.granularityLabel,
    this.padding = EdgeInsets.zero,
  });

  DateTimeRange _clampDateRange(
    DateTimeRange range,
    DateTime firstDate,
    DateTime lastDate,
  ) {
    DateTime clampDate(DateTime date) {
      final normalized = DateUtils.dateOnly(date);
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

  Future<void> _pickCustomRange(BuildContext context) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final firstDate = today.isBefore(_minPickerDate) ? today : _minPickerDate;
    final defaultStart = DateTime(today.year, today.month, today.day - 6);
    final rawInitialRange =
        customRange ?? DateTimeRange(start: defaultStart, end: today);
    final initialRange = _clampDateRange(rawInitialRange, firstDate, today);

    final pickedRange = await showDateRangePicker(
      context: context,
      firstDate: firstDate,
      lastDate: today,
      initialDateRange: initialRange,
    );

    if (pickedRange == null || !context.mounted) return;
    onCustomRangePicked(pickedRange);
  }

  void _handleFilterTap(
    BuildContext context,
    GraphFilter filterValue,
    bool selected,
  ) {
    if (filterValue == GraphFilter.custom) {
      unawaited(_pickCustomRange(context));
      return;
    }
    if (!selected) return;
    onFilterSelected(filterValue);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final trimmedGranularity = granularityLabel?.trim();
    final hasGranularity =
        trimmedGranularity != null && trimmedGranularity.isNotEmpty;

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _FilterChipItem(
                  label: 'Today',
                  icon: Icons.today_rounded,
                  isSelected: selectedFilter == GraphFilter.today,
                  theme: theme,
                  onSelected: (selected) =>
                      _handleFilterTap(context, GraphFilter.today, selected),
                ),
                SizedBox(width: 2.w),
                _FilterChipItem(
                  label: 'Last 7 Days',
                  icon: Icons.date_range_rounded,
                  isSelected: selectedFilter == GraphFilter.last7Days,
                  theme: theme,
                  onSelected: (selected) => _handleFilterTap(
                    context,
                    GraphFilter.last7Days,
                    selected,
                  ),
                ),
                SizedBox(width: 2.w),
                _FilterChipItem(
                  label: 'Custom',
                  icon: Icons.tune_rounded,
                  isSelected: selectedFilter == GraphFilter.custom,
                  theme: theme,
                  onSelected: (selected) =>
                      _handleFilterTap(context, GraphFilter.custom, selected),
                ),
              ],
            ),
          ),
          if (selectedFilter == GraphFilter.custom && customRange != null) ...[
            SizedBox(height: 0.8.h),
            Semantics(
              button: true,
              label: 'Edit custom date range',
              child: InkWell(
                borderRadius: const BorderRadius.all(Radius.circular(8)),
                onTap: () => unawaited(_pickCustomRange(context)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 4,
                  ),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.calendar_today_rounded,
                            size: 13.5.sp,
                            color: isDark
                                ? Colors.white60
                                : Colors.grey.shade600,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              ChartAggregator.formatRangeLabel(
                                customRange!.start,
                                customRange!.end,
                              ),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5.sp,
                                color: isDark
                                    ? Colors.white70
                                    : Colors.grey.shade700,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.edit_rounded,
                            size: 13.sp,
                            color: colorScheme.primary,
                          ),
                        ],
                      ),
                      if (hasGranularity)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.primary.withValues(alpha: 0.12),
                            borderRadius: const BorderRadius.all(
                              Radius.circular(6),
                            ),
                          ),
                          child: Text(
                            trimmedGranularity,
                            style: TextStyle(
                              fontSize: 12.sp,
                              fontWeight: FontWeight.w600,
                              color: colorScheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FilterChipItem extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final ThemeData theme;
  final ValueChanged<bool> onSelected;

  const _FilterChipItem({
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
        fontSize: 14.5.sp,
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
