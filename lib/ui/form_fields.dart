import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/format.dart';
import '../core/theme/icons.dart';
import '../data/db/database.dart';
import '../features/activity/category_picker.dart';
import '../features/settings/manage_widgets.dart' show accountLabel, AccountBadge;
import '../providers.dart';
import 'widgets.dart';

/// A compact category row. Shows only the chosen category; tapping it opens
/// the full grid, and picking one closes it again.
class CategoryField extends ConsumerStatefulWidget {
  const CategoryField({
    super.key,
    required this.selectedId,
    required this.income,
    required this.onSelected,
    this.placeholder = 'Choose a category',
    this.isTransfer = false,
    this.onCleared,
  });

  final int? selectedId;
  final bool income;
  final ValueChanged<Category> onSelected;
  final String placeholder;
  final bool isTransfer;
  final VoidCallback? onCleared;

  @override
  ConsumerState<CategoryField> createState() => _CategoryFieldState();
}

class _CategoryFieldState extends ConsumerState<CategoryField> {
  var _open = false;

  @override
  Widget build(BuildContext context) {
    final cats = ref.watch(categoriesProvider).value ?? const <Category>[];
    final selected = cats.where((c) => c.id == widget.selectedId).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: context.colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  CategoryBadge(category: selected, isTransfer: widget.isTransfer, size: 36),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.isTransfer ? 'Transfer' : (selected?.name ?? widget.placeholder),
                      style: context.text.titleSmall?.copyWith(
                        color: selected == null && !widget.isTransfer ? context.colors.onSurfaceVariant : null,
                      ),
                    ),
                  ),
                  if (widget.onCleared != null && selected != null && !widget.isTransfer) ...[
                    IconButton(
                      tooltip: 'Clear category',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      onPressed: () {
                        widget.onCleared!();
                        setState(() => _open = false);
                      },
                      icon: Icon(Icons.close, size: 16, color: context.colors.onSurfaceVariant),
                    ),
                    const SizedBox(width: 2),
                  ],
                  Text(
                    _open ? 'Close' : (selected == null ? 'Pick' : 'Change'),
                    style: context.text.labelMedium?.copyWith(color: context.colors.primary),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: const Icon(PhosphorIconsBold.caretDown, size: 16),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          alignment: Alignment.topCenter,
          child: _open
              ? Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: CategoryPicker(
                    selectedId: widget.selectedId,
                    income: widget.income,
                    onSelected: (c) {
                      widget.onSelected(c);
                      setState(() => _open = false);
                    },
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// Date and time side by side, each opening its own picker.
class DateTimeRow extends StatelessWidget {
  const DateTimeRow({super.key, required this.value, required this.onChanged});

  final DateTime value;
  final ValueChanged<DateTime> onChanged;

  @override
  Widget build(BuildContext context) {
    final future = value.isAfter(DateTime.now().add(const Duration(minutes: 2)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: value,
                    firstDate: DateTime(2015),
                    lastDate: DateTime.now().add(const Duration(days: 1)),
                  );
                  if (d != null) onChanged(DateTime(d.year, d.month, d.day, value.hour, value.minute));
                },
                icon: const Icon(PhosphorIconsRegular.calendarBlank, size: 18),
                label: Text(dayLabel(value)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(value));
                  if (t != null) onChanged(DateTime(value.year, value.month, value.day, t.hour, t.minute));
                },
                icon: const Icon(PhosphorIconsRegular.clock, size: 18),
                label: Text(timeLabel(value)),
              ),
            ),
          ],
        ),
        if (future)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text(
              'That time is in the future.',
              style: context.text.bodySmall?.copyWith(color: context.colors.error),
            ),
          ),
      ],
    );
  }
}

/// Account dropdown with badges. [allowNone] adds a "No account" entry.
class AccountDropdown extends StatelessWidget {
  const AccountDropdown({
    super.key,
    required this.accounts,
    required this.value,
    required this.onChanged,
    this.label = 'Account',
    this.allowNone = true,
    this.noneLabel = 'No account',
  });

  final List<Account> accounts;
  final int? value;
  final ValueChanged<int?> onChanged;
  final String label;
  final bool allowNone;
  final String noneLabel;

  @override
  Widget build(BuildContext context) {
    // A value that isn't in the list (archived account) would assert.
    final safe = accounts.any((a) => a.id == value) ? value : null;
    return DropdownButtonFormField<int?>(
      key: ValueKey('acct-$label-$safe-${accounts.length}'),
      initialValue: safe,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        if (allowNone) DropdownMenuItem<int?>(value: null, child: Text(noneLabel)),
        for (final a in accounts)
          DropdownMenuItem<int?>(
            value: a.id,
            child: Row(
              children: [
                AccountBadge(account: a, size: 26),
                const SizedBox(width: 10),
                Flexible(child: Text(accountLabel(a), overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
      ],
      onChanged: onChanged,
    );
  }
}
