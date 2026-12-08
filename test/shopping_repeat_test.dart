import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shoptrack/core/data/session_merge.dart';
import 'package:shoptrack/core/data/shopping_repository.dart';
import 'package:shoptrack/core/data/sync_store.dart';
import 'package:shoptrack/core/utils/shopping_repeat.dart';
import 'package:shoptrack/models/shopping_item.dart';
import 'package:shoptrack/models/shopping_list_group.dart';
import 'package:shoptrack/models/shopping_session.dart';

const defaultId = ShoppingListGroup.defaultId;
const groceries = ShoppingListGroup(
  id: 'old-groceries',
  name: 'Groceries',
  position: 1,
);
const currentGroceries = ShoppingListGroup(
  id: 'new-groceries',
  name: 'Groceries',
  position: 1,
);
const oldMilk = ShoppingItem(
  id: 'old-milk',
  name: 'Milk',
  quantity: '2',
  quantityValue: 2,
  unit: 'L',
  shoppingUnit: ShoppingUnit.l,
  price: '30',
  priceValue: 30,
  currencyCode: 'USD',
  priceBasis: ShoppingUnit.l,
  pricingMode: PricingMode.unit,
  isPurchased: true,
  notes: 'Keep cold',
  position: 4,
);
final today = DateTime(2026, 10, 25);
ShoppingSession historical() => ShoppingSession(
  id: 'historical',
  date: DateTime(2026, 10, 17),
  lists: [ShoppingListGroup.defaultList, groceries],
  items: [
    oldMilk,
    const ShoppingItem(
      id: 'old-rice',
      name: 'Rice',
      listId: 'old-groceries',
      currencyCode: 'BDT',
      priceValue: 300,
    ),
  ],
);
ShoppingSession target() => ShoppingSession(
  id: 'today',
  date: today,
  lists: [ShoppingListGroup.defaultList, currentGroceries],
  items: [
    const ShoppingItem(
      id: 'existing',
      name: 'Milk',
      priceValue: 99,
      position: 10,
    ),
  ],
);
ShoppingRepeatResult repeat(
  ShoppingSession destination, {
  bool keep = false,
  bool pending = false,
  String? namedDestination,
}) => ShoppingRepeat.copy(
  source: historical(),
  target: destination,
  destinations: {defaultId: defaultId, groceries.id: namedDestination},
  keepPrices: keep,
  pendingOnly: pending,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalShoppingRepository.activeStore = null;
  });
  tearDown(() => LocalShoppingRepository.activeStore = null);

  Future<SyncStore> store({
    String uid = 'repeat-test',
    bool seed = true,
  }) async {
    final local = SyncStore(await SharedPreferences.getInstance(), uid);
    await local.load(seed: seed ? [historical(), target()] : []);
    return local;
  }

  test(
    'Copy is append-only, uses new identities, and resets both price fields',
    () {
      final original = historical().toJson();
      final result = repeat(target());
      expect(result.session.id, 'today');
      expect(
        result.session.items.first.toJson(),
        target().items.first.toJson(),
      );
      expect(result.session.items, hasLength(3));
      final copied = result.receipt.items.first;
      expect(copied.id, isNot(oldMilk.id));
      expect(copied.isPurchased, false);
      expect(copied.priceValue, isNull);
      expect(copied.price, isNull);
      expect(copied.currencyCode, 'USD');
      expect(copied.quantityValue, 2);
      expect(copied.shoppingUnit, ShoppingUnit.l);
      expect(copied.priceBasis, ShoppingUnit.l);
      expect(copied.pricingMode, PricingMode.unit);
      expect(copied.notes, 'Keep cold');
      expect(copied.position, 11);
      expect(result.receipt.createdLists.single.name, 'Groceries (2)');
      expect(historical().toJson(), original);
      expect(
        ShoppingSession.fromJson(result.session.toJson()).toJson(),
        result.session.toJson(),
      );
    },
  );

  test(
    'Keep prices retains total/unit pricing and currency; pending filter skips purchased',
    () {
      final result = repeat(
        target(),
        keep: true,
        namedDestination: currentGroceries.id,
      );
      expect(result.receipt.createdLists, isEmpty);
      expect(result.receipt.items.first.priceValue, 30);
      expect(result.receipt.items.first.price, '30');
      expect(result.receipt.items.first.pricing.totalPrice, 60);
      expect(result.receipt.items.last.currencyCode, 'BDT');
      expect(result.receipt.items.last.listId, currentGroceries.id);
      final pending = repeat(target(), pending: true);
      expect(pending.receipt.items.single.name, 'Rice');
      expect(pending.receipt.items.single.priceValue, isNull);
    },
  );

  test('Recreated built-in list is included in guarded Undo', () {
    final destination = target().copyWith(lists: [currentGroceries], items: []);
    final result = repeat(destination, namedDestination: currentGroceries.id);
    expect(result.receipt.createdLists.single.id, defaultId);
    expect(
      ShoppingRepeat.undo(result.session, result.receipt).toJson(),
      destination.toJson(),
    );
  });

  test(
    'Reject same date, stale selected lists, missing destination and zero eligible items',
    () {
      expect(
        () => repeat(target().copyWith(date: historical().date)),
        throwsStateError,
      );
      expect(
        () => ShoppingRepeat.copy(
          source: historical(),
          target: target(),
          destinations: {'removed': null},
        ),
        throwsStateError,
      );
      expect(
        () => repeat(target(), namedDestination: 'removed'),
        throwsStateError,
      );
      expect(
        () => ShoppingRepeat.copy(
          source: historical(),
          target: target(),
          destinations: {defaultId: defaultId},
          pendingOnly: true,
        ),
        throwsStateError,
      );
      expect(
        ShoppingRepeat.availableName('Groceries', [
          'groceries',
          'Groceries (2)',
        ]),
        'Groceries (3)',
      );
    },
  );

  test(
    'Undo removes only this batch and preserves unrelated later edits/additions',
    () {
      final result = repeat(target());
      final created = result.receipt.createdLists.single;
      final edited = result.session.copyWith(
        items: [
          for (final item in result.session.items)
            item.id == 'existing' ? item.copyWith(priceValue: 120) : item,
          ShoppingItem(id: 'later', name: 'Tea', listId: created.id),
        ],
      );
      final undone = ShoppingRepeat.undo(edited, result.receipt);
      expect(undone.items.map((i) => i.id), ['existing', 'later']);
      expect(undone.items.first.priceValue, 120);
      expect(undone.lists.any((l) => l.id == created.id), true);
      final cleanUndo = ShoppingRepeat.undo(result.session, result.receipt);
      expect(cleanUndo.toJson(), target().toJson());
    },
  );

  test(
    'Undo refuses price, purchase, name, order, placement, list rename and deletion changes',
    () {
      final result = repeat(target());
      final item = result.receipt.items.first;
      for (final changed in [
        item.copyWith(priceValue: 5),
        item.copyWith(isPurchased: true),
        item.copyWith(name: 'Fresh Milk'),
        item.copyWith(position: 100),
        item.copyWith(listId: currentGroceries.id),
      ]) {
        final edited = result.session.copyWith(
          items: [
            for (final i in result.session.items)
              if (i.id == item.id) changed else i,
          ],
        );
        expect(
          () => ShoppingRepeat.undo(edited, result.receipt),
          throwsStateError,
        );
      }
      final removed = result.session.copyWith(
        items: result.session.items.where((i) => i.id != item.id).toList(),
      );
      expect(
        () => ShoppingRepeat.undo(removed, result.receipt),
        throwsStateError,
      );
      final renamed = result.session.copyWith(
        lists: [
          for (final l in result.session.lists)
            l.id == result.receipt.createdLists.single.id
                ? l.copyWith(name: 'Renamed')
                : l,
        ],
      );
      expect(
        () => ShoppingRepeat.undo(renamed, result.receipt),
        throwsStateError,
      );
    },
  );

  test(
    'Atomic action reads after queued saves and keeps the source record unchanged',
    () async {
      final local = await store();
      final one = LocalShoppingRepository(store: local);
      final two = LocalShoppingRepository(store: local);
      final before = await one.getSessionByDate(today);
      final write = one.saveSession(
        before.copyWith(
          items: [
            ...before.items,
            const ShoppingItem(id: 'queued', name: 'Eggs'),
          ],
        ),
      );
      final copy = two.applySessionAction(
        today,
        (latest) => repeat(latest).session,
      );
      await write;
      final result = await copy;
      expect(result.items, hasLength(4));
      expect(result.items.any((i) => i.id == 'queued'), true);
      expect(
        (await one.getSessionByDate(historical().date)).toJson(),
        historical().toJson(),
      );
      final reopened = await store(seed: false);
      expect(reopened.sessions.first.toJson(), result.toJson());
    },
  );

  test(
    'Undo validation runs after queued edits and never erases the later update',
    () async {
      final local = await store();
      final repo = LocalShoppingRepository(store: local);
      ShoppingRepeatResult? addition;
      final saved = await repo.applySessionAction(today, (latest) {
        addition = repeat(latest);
        return addition!.session;
      });
      await repo.getSessionByDate(today);
      final id = addition!.receipt.items.first.id;
      final write = repo.saveSession(
        saved.copyWith(
          items: [
            for (final i in saved.items)
              i.id == id ? i.copyWith(notes: 'Changed') : i,
          ],
        ),
      );
      final undo = repo.applySessionAction(
        today,
        (latest) => ShoppingRepeat.undo(latest, addition!.receipt),
      );
      await expectLater(undo, throwsStateError);
      await write;
      expect(
        (await repo.getSessionByDate(
          today,
        )).items.firstWhere((i) => i.id == id).notes,
        'Changed',
      );
    },
  );

  test(
    'Offline queue and fresh item IDs survive restart; remote additions merge and retries are idempotent',
    () async {
      final local = await store();
      await local.enableCloud();
      for (final op in local.pending) {
        await local.acknowledge(op, op['value'] as Json, []);
      }
      final repo = LocalShoppingRepository(store: local);
      final saved = await repo.applySessionAction(
        today,
        (latest) => repeat(latest, keep: true).session,
      );
      final op = local.pending.single;
      expect(op['day'], sessionDay(today));
      final restarted = await store(seed: false);
      expect(restarted.pending.single['id'], op['id']);
      expect(restarted.sessions.first.toJson(), saved.toJson());
      final remote = target().copyWith(
        items: [
          ...target().items,
          const ShoppingItem(id: 'remote', name: 'Tea'),
        ],
      );
      final merged = SessionMerge(
        op['base'] as Json,
        op['value'] as Json,
        remote.toJson(),
      );
      expect(merged.conflicts, isEmpty);
      expect((merged.value!['items'] as List), hasLength(4));
      final retry = SessionMerge(
        op['base'] as Json,
        op['value'] as Json,
        merged.value,
      );
      expect(retry.conflicts, isEmpty);
      expect(retry.value, merged.value);
      final bob = await store(uid: 'other-account', seed: false);
      expect(bob.sessions, isEmpty);
    },
  );

  test(
    'Unseen remote edits to a copied item conflict with cloud Undo instead of being deleted',
    () {
      final result = repeat(target());
      final undone = ShoppingRepeat.undo(result.session, result.receipt);
      final copied = result.receipt.items.first;
      final remote = result.session.copyWith(
        items: [
          for (final i in result.session.items)
            i.id == copied.id ? i.copyWith(notes: 'Other device') : i,
        ],
      );
      final merge = SessionMerge(
        result.session.toJson(),
        undone.toJson(),
        remote.toJson(),
      );
      expect(merge.conflicts, isNotEmpty);
    },
  );

  test(
    'Account generation changes and oversized copies fail without adding items',
    () async {
      final local = await store();
      final repo = LocalShoppingRepository(store: local);
      final unchanged = jsonEncode(
        local.sessions.map((s) => s.toJson()).toList(),
      );
      await expectLater(
        repo.applySessionAction(
          today,
          (latest) => latest.copyWith(
            items: [ShoppingItem(id: 'huge', name: 'x' * (701 * 1024))],
          ),
        ),
        throwsStateError,
      );
      expect(
        jsonEncode(local.sessions.map((s) => s.toJson()).toList()),
        unchanged,
      );
      final closing = local.closeForEdits();
      await expectLater(
        repo.applySessionAction(today, (latest) => repeat(latest).session),
        throwsStateError,
      );
      await closing;
      expect(
        jsonEncode(local.sessions.map((s) => s.toJson()).toList()),
        unchanged,
      );
    },
  );

  test(
    'Legacy fallback preserves existing items and rejects malformed data',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'shopping_sessions',
        jsonEncode([historical().toJson(), target().toJson()]),
      );
      final repo = LocalShoppingRepository();
      expect(
        (await repo.applySessionAction(
          today,
          (latest) => repeat(latest).session,
        )).items,
        hasLength(3),
      );
      await prefs.setString('shopping_sessions', 'corrupt');
      await expectLater(
        repo.applySessionAction(today, (latest) => repeat(latest).session),
        throwsFormatException,
      );
      expect(prefs.getString('shopping_sessions'), 'corrupt');
    },
  );
}
