import 'package:uuid/uuid.dart';

import '../../models/shopping_item.dart';
import '../../models/shopping_list_group.dart';
import '../../models/shopping_session.dart';
import '../data/session_merge.dart';
import '../data/sync_store.dart' show sessionDay;

/// An in-memory receipt identifies exactly the additions that Undo may remove.
/// It is deliberately not a replacement snapshot of the destination date.
class ShoppingRepeatReceipt {
  const ShoppingRepeatReceipt({
    required this.date,
    required this.items,
    required this.createdLists,
  });

  final DateTime date;
  final List<ShoppingItem> items;
  final List<ShoppingListGroup> createdLists;
}

class ShoppingRepeatResult {
  const ShoppingRepeatResult(this.session, this.receipt);

  final ShoppingSession session;
  final ShoppingRepeatReceipt receipt;
}

class ShoppingRepeat {
  static List<ShoppingItem> itemsFor(
    ShoppingSession source,
    String listId, {
    bool pendingOnly = false,
  }) =>
      source
          .itemsForList(listId)
          .where((item) => !pendingOnly || !item.isPurchased)
          .toList()
        ..sort((a, b) {
          final position = a.position.compareTo(b.position);
          return position != 0 ? position : a.id.compareTo(b.id);
        });

  static String availableName(String name, Iterable<String> usedNames) {
    final used = usedNames.map((name) => name.trim().toLowerCase()).toSet();
    if (!used.contains(name.trim().toLowerCase())) return name;
    var suffix = 2;
    while (used.contains('$name ($suffix)'.trim().toLowerCase())) {
      suffix++;
    }
    return '$name ($suffix)';
  }

  /// null destinations create fresh named lists; explicit IDs append to a list.
  /// Build from serialized item data so clearing nullable prices cannot fall
  /// through copyWith's "null means retain" semantics or revive legacy prices.
  static ShoppingRepeatResult copy({
    required ShoppingSession source,
    required ShoppingSession target,
    required Map<String, String?> destinations,
    bool keepPrices = false,
    bool pendingOnly = false,
    String Function()? newId,
  }) {
    if (sessionDay(source.date) == sessionDay(target.date)) {
      throw StateError('Choose a different shopping date.');
    }
    final id = newId ?? const Uuid().v4;
    final lists = [...target.orderedLists];
    final items = [...target.items];
    final added = <ShoppingItem>[];
    final created = <ShoppingListGroup>[];
    final sourceLists = source.orderedLists;
    if (destinations.isEmpty ||
        destinations.keys.any((key) => !sourceLists.any((l) => l.id == key))) {
      throw StateError('The selected lists changed.');
    }
    for (final sourceList in sourceLists) {
      if (!destinations.containsKey(sourceList.id)) continue;
      final selected = itemsFor(
        source,
        sourceList.id,
        pendingOnly: pendingOnly,
      );
      if (selected.isEmpty) continue;
      var destination = destinations[sourceList.id];
      if (sourceList.id == ShoppingListGroup.defaultId) {
        destination = ShoppingListGroup.defaultId;
        if (!lists.any((l) => l.id == destination)) {
          lists.add(ShoppingListGroup.defaultList);
          created.add(ShoppingListGroup.defaultList);
        }
      } else if (destination == null) {
        destination = id();
        if (lists.any((l) => l.id == destination)) {
          throw StateError('The new list identity already exists.');
        }
        final list = ShoppingListGroup(
          id: destination,
          name: availableName(sourceList.name, lists.map((l) => l.name)),
          position:
              lists.fold(-1, (max, l) => l.position > max ? l.position : max) +
              1,
        );
        lists.add(list);
        created.add(list);
      } else if (!lists.any((l) => l.id == destination)) {
        throw StateError('The destination list changed.');
      }
      var position =
          items
              .where(
                (i) => (i.listId ?? ShoppingListGroup.defaultId) == destination,
              )
              .fold(-1, (max, i) => i.position > max ? i.position : max) +
          1;
      for (final original in selected) {
        final json = original.toJson()
          ..['id'] = id()
          ..['listId'] = destination
          ..['position'] = position++
          ..['isPurchased'] = false;
        if (!keepPrices) {
          json['price'] = null;
          json['priceValue'] = null;
        }
        final item = ShoppingItem.fromJson(json);
        if (items.any((existing) => existing.id == item.id)) {
          throw StateError('The new item identity already exists.');
        }
        items.add(item);
        added.add(item);
      }
    }
    if (added.isEmpty) throw StateError('Choose at least one item.');
    return ShoppingRepeatResult(
      target.copyWith(items: items, lists: lists),
      ShoppingRepeatReceipt(
        date: target.date,
        items: List.unmodifiable(added),
        createdLists: List.unmodifiable(created),
      ),
    );
  }

  static ShoppingSession undo(
    ShoppingSession latest,
    ShoppingRepeatReceipt receipt,
  ) {
    if (sessionDay(latest.date) != sessionDay(receipt.date)) {
      throw StateError('The shopping date changed.');
    }
    final current = {for (final item in latest.items) item.id: item};
    for (final item in receipt.items) {
      final now = current[item.id];
      if (now == null || !sameJson(now.toJson(), item.toJson())) {
        throw StateError('The copied items changed.');
      }
    }
    for (final list in receipt.createdLists) {
      final matches = latest.lists.where((l) => l.id == list.id);
      if (matches.length != 1 ||
          !sameJson(matches.single.toJson(), list.toJson())) {
        throw StateError('The copied lists changed.');
      }
    }
    final ids = receipt.items.map((i) => i.id).toSet();
    final remaining = latest.items.where((i) => !ids.contains(i.id)).toList();
    final removable = receipt.createdLists
        .where((l) => !remaining.any((i) => i.listId == l.id))
        .map((l) => l.id)
        .toSet();
    return latest.copyWith(
      items: remaining,
      lists: latest.lists.where((l) => !removable.contains(l.id)).toList(),
    );
  }
}
