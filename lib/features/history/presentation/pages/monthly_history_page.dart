import 'package:flutter/material.dart';
import 'package:shoptrack/core/widgets/shoptrack_motion.dart';
import 'package:shoptrack/core/localization/shoptrack_text.dart';
import 'package:shoptrack/core/calendar/shop_calendar.dart';
import 'package:shoptrack/core/calendar/calendar_date_dialog.dart';
import '../../../../core/data/shopping_repository.dart';
import '../../../../core/utils/session_date_manager.dart';
import '../../../../core/widgets/scroll_aware_fab.dart';
import '../../../../models/monthly_summary.dart';
import '../../../../models/shopping_session.dart';
import '../../../../core/widgets/shopping_list_share_sheet.dart';
import '../../../../core/widgets/add_to_today_sheet.dart';
import '../../../home/presentation/pages/home_page.dart';
import '../widgets/session_card.dart';

class MonthlyHistoryPage extends StatefulWidget {
  final MonthlySummary summary;
  final Function(DateTime) onSessionSelected;

  const MonthlyHistoryPage({
    super.key,
    required this.summary,
    required this.onSessionSelected,
  });

  @override
  State<MonthlyHistoryPage> createState() => _MonthlyHistoryPageState();
}

class _MonthlyHistoryPageState extends State<MonthlyHistoryPage> {
  late List<ShoppingSession> _sessions;
  final ShoppingRepository _repository = LocalShoppingRepository();

  @override
  void initState() {
    super.initState();
    _sessions = List.from(widget.summary.sessions);
  }

  Future<void> _openSession(DateTime date) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => HomePage(
          sessionDate: date,
          onBackToHistory: () => Navigator.pop(context, true),
        ),
      ),
    );

    // Always reload from repository to ensure consistency
    final all = await _repository.getAllSessions(includeEmpty: true);
    final monthSessions =
        all
            .where(
              (s) =>
                  s.date.year == widget.summary.year &&
                  s.date.month == widget.summary.month &&
                  s.items.isNotEmpty,
            )
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));

    if (mounted) {
      setState(() {
        _sessions = monthSessions;
      });
      if (_sessions.isEmpty) {
        Navigator.pop(context, true);
      }
    }
  }

  Future<void> _deleteSession(ShoppingSession session) async {
    final confirmed = await showShopDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const ShopText('Delete this date?'),
        content: const ShopText(
          'This will permanently delete this shopping record and all of its items. This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const ShopText('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const ShopText('Delete Permanently'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _repository.deleteSession(session.id);
      setState(() {
        _sessions.removeWhere((s) => s.id == session.id);
      });

      if (_sessions.isEmpty && mounted) {
        Navigator.pop(context, true);
      }
    }
  }

  Future<void> _editSessionDate(ShoppingSession session) async {
    await SessionDateManager.editSessionDate(
      context: context,
      session: session,
      repository: _repository,
      onUpdated: () async {
        final all = await _repository.getAllSessions(includeEmpty: true);
        final monthSessions =
            all
                .where(
                  (s) =>
                      s.date.year == widget.summary.year &&
                      s.date.month == widget.summary.month &&
                      s.items.isNotEmpty,
                )
                .toList()
              ..sort((a, b) => b.date.compareTo(a.date));

        if (mounted) {
          setState(() {
            _sessions = monthSessions;
          });
          if (_sessions.isEmpty) {
            Navigator.pop(context, true);
          }
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          ShopCalendarScope.of(context).isHijri
              ? '${shopDate(context, DateTime(widget.summary.year, widget.summary.month), 'd MMM')} — ${shopDate(context, DateTime(widget.summary.year, widget.summary.month + 1, 0), 'd MMM yyyy')}'
              : shopDate(
                  context,
                  DateTime(widget.summary.year, widget.summary.month),
                  'MMMM yyyy',
                ),
        ),
        centerTitle: true,
      ),
      body: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
        itemCount: _sessions.length,
        itemBuilder: (context, index) {
          final session = _sessions[index];
          return SessionCard(
            session: session,
            onTap: () => _openSession(session.date),
            onShare: () => showShoppingListShareSheet(context, session),
            onAddToToday: session.isToday || session.items.isEmpty
                ? null
                : () async {
                    final date = await showAddToTodaySheet(context, session);
                    if (!context.mounted || date == null) return;
                    Navigator.pop(context, true);
                    widget.onSessionSelected(date);
                  },
            onEdit: () => _editSessionDate(session),
            onDelete: () => _deleteSession(session),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _showAddDateDialog,
        child: const CalendarAddIcon(),
      ),
    );
  }

  Future<void> _showAddDateDialog() async {
    final firstDate = DateTime(widget.summary.year, widget.summary.month, 1);
    final lastDate = DateTime(widget.summary.year, widget.summary.month + 1, 0);

    // Task 3: Use the first day of the month as a neutral default initial date
    final initialDate = firstDate;

    final selectedDate = await showPreferredDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      helpText: 'Select Date',
    );

    if (selectedDate == null || !mounted) return;

    final confirmed = await showShopDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const ShopText('Add Shopping Date'),
        content: Text(shopDate(context, selectedDate, 'd MMMM yyyy')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const ShopText('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const ShopText('Create'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      _openSession(selectedDate);
    }
  }
}
