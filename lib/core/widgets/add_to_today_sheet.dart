import 'package:flutter/material.dart';

import '../../models/shopping_item.dart';
import '../../models/shopping_list_group.dart';
import '../../models/shopping_session.dart';
import '../../models/app_settings.dart';
import '../calendar/shop_calendar.dart';
import '../data/session_merge.dart';
import '../data/shopping_repository.dart';
import '../data/sync_store.dart' show sessionDay;
import '../localization/shoptrack_text.dart';
import '../utils/shopping_repeat.dart';
import 'compact_amount_text.dart';
import 'shoptrack_modal.dart';
import 'shoptrack_motion.dart';

Future<DateTime?> showAddToTodaySheet(
  BuildContext context,
  ShoppingSession source, {
  LocalShoppingRepository? repository,
  NumberFormatPreference numberFormat = NumberFormatPreference.automatic,
}) => showShopBottomSheet<DateTime>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  requestFocus: false,
  isDismissible: false,
  enableDrag: false,
  builder: (_) => AddToTodaySheet(
    source: source,
    repository: repository ?? LocalShoppingRepository(),
    numberFormat: numberFormat,
  ),
);

enum _RepeatStep { choose, review, result }

class _ReviewChanged implements Exception {}

/// A two-stage confirmation preserves user choices after failed local saves.
class AddToTodaySheet extends StatefulWidget {
  const AddToTodaySheet({
    super.key,
    required this.source,
    required this.repository,
    this.clock,
    this.numberFormat = NumberFormatPreference.automatic,
  });
  final ShoppingSession source;
  final LocalShoppingRepository repository;
  final DateTime Function()? clock;
  final NumberFormatPreference numberFormat;

  @override
  State<AddToTodaySheet> createState() => _AddToTodaySheetState();
}

class _AddToTodaySheetState extends State<AddToTodaySheet> {
  late final Set<String> _selected;
  final Map<String, String?> _destinations = {};
  _RepeatStep _step = _RepeatStep.choose;
  bool _keepPrices = false;
  bool _pendingOnly = false;
  bool _busy = false;
  bool _undone = false;
  String? _error;
  ShoppingSession? _target;
  ShoppingSession? _saved;
  ShoppingRepeatReceipt? _receipt;

  DateTime _today() {
    final now = (widget.clock ?? DateTime.now)();
    return DateTime(now.year, now.month, now.day);
  }

  List<ShoppingListGroup> get _available => widget.source.orderedLists
      .where((l) => widget.source.itemsForList(l.id).isNotEmpty)
      .toList();
  List<ShoppingItem> _items(String id) =>
      ShoppingRepeat.itemsFor(widget.source, id, pendingOnly: _pendingOnly);
  List<ShoppingListGroup> get _chosen => _available
      .where((l) => _selected.contains(l.id) && _items(l.id).isNotEmpty)
      .toList();
  int get _count => _chosen.fold(0, (sum, l) => sum + _items(l.id).length);

  @override
  void initState() {
    super.initState();
    _selected = _available.map((l) => l.id).toSet();
  }

  String _tr(String text, [Map<String, String> values = const {}]) {
    var result = shopTr(context, text);
    for (final entry in values.entries) {
      result = result.replaceAll('{${entry.key}}', entry.value);
    }
    return result;
  }

  String _listName(ShoppingListGroup list) =>
      shopListName(context, id: list.id, name: list.name);

  Future<void> _review({bool changed = false}) async {
    if (_busy || _count == 0) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final today = _today();
      final target = await widget.repository.getSessionByDate(today);
      if (!mounted) return;
      if (sessionDay(today) == sessionDay(widget.source.date)) {
        setState(() => _error = 'Choose a shopping record from another date.');
        return;
      }
      // Keep explicit choices only while their destination still exists. A
      // renamed/removed list or midnight rollover always returns to review.
      final previous = Map<String, String?>.from(_destinations);
      _destinations.clear();
      for (final list in _chosen) {
        if (list.id == ShoppingListGroup.defaultId) {
          _destinations[list.id] = ShoppingListGroup.defaultId;
          continue;
        }
        if (previous.containsKey(list.id) &&
            (previous[list.id] == null ||
                target.orderedLists.any((l) => l.id == previous[list.id]))) {
          _destinations[list.id] = previous[list.id];
        } else {
          final matching = target.orderedLists.where(
            (l) =>
                l.id != ShoppingListGroup.defaultId &&
                l.name.trim().toLowerCase() == list.name.trim().toLowerCase(),
          );
          // Ambiguous same-name lists require a separate copy by default.
          _destinations[list.id] = matching.length == 1
              ? matching.single.id
              : null;
        }
      }
      setState(() {
        _target = target;
        _step = _RepeatStep.review;
        _error = changed
            ? 'Today’s date or lists changed. Review the updated destinations before adding.'
            : null;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not load Today. Your choices are kept. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Map<String, String>> _listSignature(ShoppingSession session) => [
    for (final l in session.orderedLists) {'id': l.id, 'name': l.name},
  ];

  Future<void> _add() async {
    if (_busy || _target == null) return;
    if (sessionDay(_today()) != sessionDay(_target!.date)) {
      await _review(changed: true);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    ShoppingRepeatResult? addition;
    try {
      final saved = await widget.repository.applySessionAction(_target!.date, (
        latest,
      ) {
        if (sessionDay(_today()) != sessionDay(_target!.date) ||
            !sameJson(_listSignature(latest), _listSignature(_target!))) {
          throw _ReviewChanged();
        }
        addition = ShoppingRepeat.copy(
          source: widget.source,
          target: latest,
          destinations: {for (final l in _chosen) l.id: _destinations[l.id]},
          keepPrices: _keepPrices,
          pendingOnly: _pendingOnly,
        );
        return addition!.session;
      });
      if (!mounted) return;
      setState(() {
        _receipt = addition!.receipt;
        _saved = saved;
        _step = _RepeatStep.result;
      });
    } on _ReviewChanged {
      if (mounted) {
        setState(() => _busy = false);
        await _review(changed: true);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not add these items. Nothing was added. Your choices are kept; try again or choose fewer items.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo() async {
    if (_busy || _receipt == null || _undone) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await widget.repository.applySessionAction(
        _receipt!.date,
        (latest) => ShoppingRepeat.undo(latest, _receipt!),
      );
      if (mounted) {
        setState(() {
          _saved = saved;
          _undone = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not undo these additions. The copied items or lists may have changed, or saving failed. Your latest data is kept.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy,
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .9,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ShopTrackSheetHeader(
                title: switch (_step) {
                  _RepeatStep.choose => 'Add to Today',
                  _RepeatStep.review => 'Review additions',
                  _RepeatStep.result =>
                    _undone ? 'Additions undone' : 'Items added to Today',
                },
                subtitle: shopDate(context, widget.source.date, 'd MMMM yyyy'),
                onClose: _busy ? null : () => Navigator.pop(context),
              ),
              Flexible(
                child: SingleChildScrollView(
                  key: ValueKey(_step),
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      switch (_step) {
                        _RepeatStep.choose => _choose(),
                        _RepeatStep.review => _reviewBody(),
                        _RepeatStep.result => _result(),
                      },
                      if (_error != null)
                        Semantics(
                          liveRegion: true,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(
                              _tr(_error!),
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: colors.outlineVariant)),
                ),
                child: _footer(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _note(String message, {IconData icon = Icons.info_outline}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(child: ShopText(message)),
      ],
    ),
  );

  Widget _choose() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const ShopText('Choose the lists you want to shop again.'),
      const SizedBox(height: 10),
      _destinationDate(_today()),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: _selected.length == _available.length
            ? true
            : _selected.isEmpty
            ? false
            : null,
        tristate: true,
        title: const ShopText('Select all lists'),
        onChanged: _busy
            ? null
            : (_) => setState(() {
                if (_selected.length == _available.length) {
                  _selected.clear();
                } else {
                  _selected.addAll(_available.map((l) => l.id));
                }
              }),
      ),
      for (final list in _available) ...[
        const Divider(height: 1),
        CheckboxListTile(
          key: ValueKey('repeat-list-${list.id}'),
          contentPadding: EdgeInsets.zero,
          value: _selected.contains(list.id),
          title: Text(_listName(list)),
          subtitle: Text(
            shopCount(
              context,
              _items(list.id).length,
              singular: 'item',
              plural: 'items',
            ),
          ),
          onChanged: _busy
              ? null
              : (checked) => setState(() {
                  if (checked == true) {
                    _selected.add(list.id);
                  } else {
                    _selected.remove(list.id);
                  }
                }),
        ),
      ],
      const Divider(),
      const ShopText(
        'Copy settings',
        style: TextStyle(fontWeight: FontWeight.w700),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('repeat-keep-prices'),
        contentPadding: EdgeInsets.zero,
        value: _keepPrices,
        title: const ShopText('Keep previous prices'),
        subtitle: const ShopText('Off: leave prices empty for your new trip.'),
        onChanged: _busy
            ? null
            : (value) => setState(() => _keepPrices = value),
      ),
      SwitchListTile.adaptive(
        key: const ValueKey('repeat-pending-only'),
        contentPadding: EdgeInsets.zero,
        value: _pendingOnly,
        title: const ShopText('Unpurchased items only'),
        subtitle: const ShopText('Off: include purchased and pending items.'),
        onChanged: _busy
            ? null
            : (value) => setState(() => _pendingOnly = value),
      ),
      _note(
        'Every copied item starts unchecked.',
        icon: Icons.check_box_outline_blank,
      ),
      if (_count == 0)
        const ShopText('Select a list with eligible items to continue.'),
    ],
  );

  Widget _destinationDate(DateTime date) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(
      _tr('Destination: Today · {date}', {
        'date': shopDate(context, date, 'd MMMM yyyy'),
      }),
    ),
  );

  /// Preview generated names in the same source-list order as the domain copy.
  Map<String, String> _newNames() {
    final used = _target!.orderedLists.map((l) => l.name).toList();
    final names = <String, String>{};
    for (final list in _chosen) {
      if (list.id != ShoppingListGroup.defaultId &&
          _destinations[list.id] == null) {
        final name = ShoppingRepeat.availableName(list.name, used);
        names[list.id] = name;
        used.add(name);
      }
    }
    return names;
  }

  Widget _reviewBody() {
    final names = _newNames();
    final targetNames = _target!.items
        .map((i) => i.name.trim().toLowerCase())
        .toSet();
    final duplicates = _chosen
        .expand((l) => _items(l.id))
        .where((i) => targetNames.contains(i.name.trim().toLowerCase()))
        .map((i) => i.name)
        .toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _destinationDate(_target!.date),
        Text(
          _tr('Existing items in Today: {count}. They will stay as they are.', {
            'count': shopNumber(context, _target!.items.length),
          }),
        ),
        const SizedBox(height: 12),
        for (final list in _chosen) ...[
          const Divider(),
          Text(
            _listName(list),
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            shopCount(
              context,
              _items(list.id).length,
              singular: 'item',
              plural: 'items',
            ),
          ),
          if (list.id == ShoppingListGroup.defaultId)
            _note(
              _tr('Add to existing: {list}', {
                'list': _listName(
                  _target!.orderedLists.firstWhere(
                    (l) => l.id == ShoppingListGroup.defaultId,
                    orElse: () => ShoppingListGroup.defaultList,
                  ),
                ),
              }),
              icon: Icons.playlist_add,
            )
          else if (_target!.orderedLists.any(
            (l) =>
                l.id != ShoppingListGroup.defaultId &&
                l.name.trim().toLowerCase() == list.name.trim().toLowerCase(),
          )) ...[
            const SizedBox(height: 8),
            const ShopText('A list with this name already exists today.'),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              key: ValueKey(
                'repeat-destination-${list.id}-${_destinations[list.id]}',
              ),
              initialValue: _destinations[list.id] ?? '',
              isExpanded: true,
              decoration: InputDecoration(labelText: _tr('Destination list')),
              items: [
                for (final existing in _target!.orderedLists.where(
                  (l) =>
                      l.id != ShoppingListGroup.defaultId &&
                      l.name.trim().toLowerCase() ==
                          list.name.trim().toLowerCase(),
                ))
                  DropdownMenuItem(
                    value: existing.id,
                    child: Text(
                      _tr('Add to existing: {list}', {
                        'list': _listName(existing),
                      }),
                    ),
                  ),
                DropdownMenuItem(
                  value: '',
                  child: Text(_tr('Create a separate copy')),
                ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(
                      () => _destinations[list.id] = value == '' ? null : value,
                    ),
            ),
          ],
          if (list.id != ShoppingListGroup.defaultId &&
              _destinations[list.id] == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _tr('Create list: {list}', {'list': names[list.id]!}),
              ),
            ),
          ExpansionTile(
            key: ValueKey('repeat-preview-${list.id}'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            title: const ShopText('Preview items'),
            children: [for (final item in _items(list.id)) _previewItem(item)],
          ),
        ],
        if (duplicates.isNotEmpty) ...[
          const Divider(),
          Text(
            _tr('Already listed today: {names}', {
              'names': duplicates.join(shopIsArabic(context) ? '، ' : ', '),
            }),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          const ShopText(
            'Copies stay separate. Existing quantities and prices will not change.',
          ),
        ],
        _note(
          _keepPrices
              ? 'Previous prices will be included.'
              : 'Copied prices will be empty.',
        ),
        _note(
          'The original shopping record stays unchanged.',
          icon: Icons.history,
        ),
      ],
    );
  }

  Widget _previewItem(ShoppingItem item) {
    final quantity = item.quantityValue;
    final detail = [
      if (quantity != null) shopNumber(context, quantity),
      if (item.shoppingUnit != null) _tr(item.shoppingUnit!.symbol),
      if (quantity == null && item.quantity != null)
        shopDigits(context, item.quantity!),
      if (item.shoppingUnit == null && item.unit != null) item.unit!,
    ].join(' ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(item.name, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (detail.isNotEmpty) Text(detail),
          if (item.notes?.isNotEmpty == true) Text(item.notes!),
          if (_keepPrices && item.priceValue != null)
            CompactAmountText(
              value: item.pricing.totalPrice,
              currencyCode: item.currencyCode,
              includeCode: true,
              preference: widget.numberFormat,
              textAlign: TextAlign.start,
              style: Theme.of(context).textTheme.bodyMedium!,
            )
          else
            const ShopText('No Price'),
        ],
      ),
    );
  }

  Widget _result() => Semantics(
    liveRegion: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          _undone ? Icons.undo : Icons.check_circle_outline,
          size: 44,
          color: Theme.of(context).colorScheme.primary,
        ),
        const SizedBox(height: 14),
        Text(
          _tr(
            _undone
                ? 'Only the copied additions were removed.'
                : _receipt!.items.length == 1
                ? 'One item added to Today.'
                : '{count} items added to Today.',
            {'count': shopNumber(context, _receipt!.items.length)},
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _tr('Items now in this shopping date: {count}', {
            'count': shopNumber(context, _saved!.items.length),
          }),
        ),
        _note(
          _undone
              ? 'Your original items and historical record are unchanged.'
              : 'Saved on this device. Cloud upload follows your normal sync status.',
        ),
        if (!_undone) ...[
          const ShopText(
            'Undo is available while the copied items and lists have not changed.',
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _undo,
            icon: const Icon(Icons.undo),
            label: const ShopText('Undo these additions'),
          ),
        ],
      ],
    ),
  );

  Widget _footer() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (_busy) ...[
        const LinearProgressIndicator(),
        const SizedBox(height: 8),
      ],
      if (_step == _RepeatStep.choose) ...[
        Text(
          _tr('Selected: {items} · {lists}', {
            'items': _tr(_count == 1 ? '{count} item' : '{count} items', {
              'count': shopNumber(context, _count),
            }),
            'lists': _tr(
              _chosen.length == 1 ? '{count} list' : '{count} lists',
              {'count': shopNumber(context, _chosen.length)},
            ),
          }),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _busy || _count == 0 ? null : _review,
          child: const ShopText('Review additions'),
        ),
      ] else if (_step == _RepeatStep.review) ...[
        FilledButton(
          onPressed: _busy ? null : _add,
          child: Text(
            _tr(
              _count == 1
                  ? 'Add one item to Today'
                  : 'Add {count} items to Today',
              {'count': shopNumber(context, _count)},
            ),
          ),
        ),
        TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _step = _RepeatStep.choose;
                  _error = null;
                }),
          child: const ShopText('Back to list selection'),
        ),
      ] else
        FilledButton(
          onPressed: _busy
              ? null
              : () => Navigator.pop(context, _receipt!.date),
          child: ShopText(
            sessionDay(_today()) == sessionDay(_receipt!.date)
                ? 'View Today'
                : 'View shopping date',
          ),
        ),
    ],
  );
}
