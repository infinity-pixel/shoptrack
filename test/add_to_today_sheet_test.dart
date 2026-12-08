import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shoptrack/core/data/shopping_repository.dart';
import 'package:shoptrack/core/data/sync_store.dart';
import 'package:shoptrack/core/localization/shoptrack_text.dart';
import 'package:shoptrack/core/theme/theme_presets.dart';
import 'package:shoptrack/core/widgets/add_to_today_sheet.dart';
import 'package:shoptrack/features/history/presentation/widgets/session_card.dart';
import 'package:shoptrack/models/shopping_list_group.dart';
import 'package:shoptrack/models/shopping_session.dart';
import 'package:shoptrack/models/app_settings.dart';

import 'shopping_repeat_test.dart' show historical, target, today;

final _previewFamilies = <String, String>{};

class RepeatFailingStore extends SyncStore {
  RepeatFailingStore(super.preferences, super.scope);
  bool fail = true;
  @override
  Future<ShoppingSession> mutateSession(
    DateTime date,
    ShoppingSession Function(ShoppingSession? current) change,
  ) async {
    if (fail) throw StateError('Simulated local save failure');
    return super.mutateSession(date, change);
  }
}

Widget app(
  Widget child, {
  String language = 'en',
  bool dark = false,
  double scale = 1,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: _theme(language, dark),
  locale: Locale(language),
  supportedLocales: const [
    Locale('en'),
    Locale('bn'),
    Locale('ar'),
    Locale('zh'),
  ],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: true),
    child: child!,
  ),
  home: Scaffold(
    body: Align(alignment: Alignment.bottomCenter, child: child),
  ),
);

ThemeData _theme(String language, bool dark) {
  final theme =
      (dark
              ? ThemePresets.darkPresets[DarkPreset.deepForest]!
              : ThemePresets.lightPresets[LightPreset.spring]!)
          .toThemeData();
  final family = _previewFamilies[language];
  return family == null
      ? theme
      : theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: family),
          primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: family),
        );
}

void main() {
  const preview = bool.fromEnvironment('SHOPTRACK_VISUAL_PREVIEW');
  const previewFont = String.fromEnvironment('SHOPTRACK_PREVIEW_FONT');
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LocalShoppingRepository.activeStore = null;
  });
  tearDown(() => LocalShoppingRepository.activeStore = null);

  Future<SyncStore> makeStore() async {
    final local = SyncStore(
      await SharedPreferences.getInstance(),
      'sheet-test',
    );
    await local.load(seed: [historical(), target()]);
    return local;
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Widget sheet(SyncStore local, {DateTime Function()? clock}) =>
      AddToTodaySheet(
        source: historical(),
        repository: LocalShoppingRepository(store: local),
        clock: clock ?? () => today,
      );

  testWidgets('History menu exposes Add to Today alongside text sharing', (
    tester,
  ) async {
    var invoked = false;
    await tester.pumpWidget(
      app(
        SessionCard(
          session: historical(),
          onTap: () {},
          onShare: () {},
          onAddToToday: () => invoked = true,
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Copy or Share'), findsOneWidget);
    await tester.tap(find.text('Add to Today'));
    await tester.pumpAndSettle();
    expect(invoked, true);
  });

  testWidgets(
    'Choose, review named-list collision, save, and Undo preserve existing items',
    (tester) async {
      final local = await makeStore();
      await tester.pumpWidget(app(sheet(local)));
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Review additions'),
      );
      expect(
        find.text('A list with this name already exists today.'),
        findsOneWidget,
      );
      await tapVisible(tester, find.byType(DropdownButtonFormField<String>));
      await tapVisible(tester, find.text('Create a separate copy').last);
      expect(find.text('Create list: Groceries (2)'), findsOneWidget);
      await tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Add 2 items to Today'),
      );
      expect(find.text('2 items added to Today.'), findsOneWidget);
      final copied = local.sessions.first;
      expect(copied.items, hasLength(3));
      expect(
        copied.items
            .where((i) => i.id != 'existing')
            .every((i) => i.priceValue == null && !i.isPurchased),
        true,
      );
      await tapVisible(tester, find.text('Undo these additions'));
      expect(
        find.text('Only the copied additions were removed.'),
        findsOneWidget,
      );
      expect(local.sessions.first.toJson(), target().toJson());
      expect(local.sessions.last.toJson(), historical().toJson());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'No selection disables continuation; pending-only and retained prices are honored',
    (tester) async {
      final local = await makeStore();
      await tester.pumpWidget(app(sheet(local)));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Select all lists'));
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Review additions'),
            )
            .onPressed,
        isNull,
      );
      await tapVisible(tester, find.text('Select all lists'));
      await tapVisible(
        tester,
        find.byKey(const ValueKey('repeat-keep-prices')),
      );
      await tapVisible(
        tester,
        find.byKey(const ValueKey('repeat-pending-only')),
      );
      await tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Review additions'),
      );
      await tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Add one item to Today'),
      );
      final additions = local.sessions.first.items.where(
        (i) => i.id != 'existing',
      );
      expect(additions.single.name, 'Rice');
      expect(additions.single.priceValue, 300);
      expect(additions.single.currencyCode, 'BDT');
    },
  );

  testWidgets(
    'Failed save retains review and retries without duplicate additions',
    (tester) async {
      final local = RepeatFailingStore(
        await SharedPreferences.getInstance(),
        'failure',
      );
      await local.load(seed: [historical(), target()]);
      await tester.pumpWidget(app(sheet(local)));
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Review additions'),
      );
      final add = find.widgetWithText(FilledButton, 'Add 2 items to Today');
      await tapVisible(tester, add);
      expect(find.textContaining('Nothing was added.'), findsOneWidget);
      expect(local.sessions.first.items, hasLength(1));
      local.fail = false;
      await tapVisible(tester, add);
      expect(local.sessions.first.items, hasLength(3));
      expect(find.text('2 items added to Today.'), findsOneWidget);
    },
  );

  testWidgets('Midnight and changed destination lists require another review', (
    tester,
  ) async {
    final local = await makeStore();
    var now = today;
    await tester.pumpWidget(app(sheet(local, clock: () => now)));
    await tester.pumpAndSettle();
    await tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Review additions'),
    );
    now = today.add(const Duration(days: 1));
    await tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Add 2 items to Today'),
    );
    expect(
      find.textContaining('Today’s date or lists changed.'),
      findsOneWidget,
    );
    expect(local.sessions.first.items, hasLength(1));
    await LocalShoppingRepository(store: local).applySessionAction(
      now,
      (latest) => latest.copyWith(
        lists: [
          ...latest.lists,
          const ShoppingListGroup(id: 'late', name: 'Other list', position: 1),
        ],
      ),
    );
    await tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Add 2 items to Today'),
    );
    expect(
      find.textContaining('Today’s date or lists changed.'),
      findsOneWidget,
    );
    expect(local.sessions.first.items, isEmpty);
    await tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Add 2 items to Today'),
    );
    expect(local.sessions.first.items, hasLength(2));
  });

  testWidgets('Changed copied item makes Undo refuse without losing the edit', (
    tester,
  ) async {
    final local = await makeStore();
    await tester.pumpWidget(app(sheet(local)));
    await tester.pumpAndSettle();
    await tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Review additions'),
    );
    await tapVisible(
      tester,
      find.widgetWithText(FilledButton, 'Add 2 items to Today'),
    );
    await LocalShoppingRepository(store: local).applySessionAction(
      today,
      (latest) => latest.copyWith(
        items: [
          for (final i in latest.items)
            i.id == 'existing' ? i : i.copyWith(isPurchased: true),
        ],
      ),
    );
    await tapVisible(tester, find.text('Undo these additions'));
    expect(
      find.textContaining('Could not undo these additions.'),
      findsOneWidget,
    );
    expect(local.sessions.first.items, hasLength(3));
    expect(local.sessions.first.items.last.isPurchased, true);
  });

  testWidgets(
    'All languages fit narrow portrait, short landscape and scaled text in light/dark',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final language in ['en', 'bn', 'ar', 'zh']) {
        for (final size in [const Size(320, 640), const Size(640, 360)]) {
          await tester.binding.setSurfaceSize(size);
          final local = await makeStore();
          await tester.pumpWidget(
            app(
              sheet(local),
              language: language,
              dark: size.width > 400,
              scale: 1.3,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text(shopTrLanguage(language, 'Add to Today')),
            findsOneWidget,
          );
          expect(
            Directionality.of(tester.element(find.byType(AddToTodaySheet))),
            language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
          );
          await tapVisible(
            tester,
            find.widgetWithText(
              FilledButton,
              shopTrLanguage(language, 'Review additions'),
            ),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$language $size review',
          );
          final button = find.byType(FilledButton).last;
          await tapVisible(tester, button);
          expect(
            find.text(shopTrLanguage(language, 'Items added to Today')),
            findsOneWidget,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$language $size result',
          );
          await tester.pumpWidget(const SizedBox());
        }
      }
    },
  );

  testWidgets(
    'Preview multilingual repeat sheet using real fonts',
    (tester) async {
      for (final entry in {
        'en': previewFont,
        'bn': const String.fromEnvironment('SHOPTRACK_PREVIEW_BANGLA_FONT'),
        'ar': const String.fromEnvironment('SHOPTRACK_PREVIEW_ARABIC_FONT'),
        'zh': const String.fromEnvironment('SHOPTRACK_PREVIEW_CHINESE_FONT'),
      }.entries) {
        if (entry.value.isEmpty) continue;
        final bytes = ByteData.sublistView(File(entry.value).readAsBytesSync());
        final family = 'RepeatPreview_${entry.key}';
        await (FontLoader(family)..addFont(Future.value(bytes))).load();
        _previewFamilies[entry.key] = family;
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final language in ['en', 'bn', 'ar', 'zh']) {
        final key = GlobalKey();
        final local = await makeStore();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: app(
              sheet(local),
              language: language,
              dark: language == 'ar',
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> capture(String name) async {
          await tester.runAsync(() async {
            final image =
                await (key.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage(pixelRatio: 1.5);
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final file = File('build/repeat_shopping/$language-$name.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
            image.dispose();
          });
        }

        await capture('choose');
        await tapVisible(
          tester,
          find.widgetWithText(
            FilledButton,
            shopTrLanguage(language, 'Review additions'),
          ),
        );
        await capture('review');
        await tester.pumpWidget(const SizedBox());
      }
    },
    skip: !preview || previewFont.isEmpty,
  );
}
