# History: Add to Today

This implements the approved interactive wireframe. It is independent of the
existing plain-text Copy or Share action. No sprint number was supplied.

## User flow

1. Open another nonempty date's History menu and choose **Add to Today**.
2. Select one, several, or all lists. Prices are cleared by default. Optional
   switches retain previous prices or include only unpurchased items.
3. Review destinations and expand item previews. My List appends to today's
   built-in list. Named lists get new identities unless the user chooses a
   matching existing named list. A unique same-name match is shown explicitly
   as the default; ambiguous matches default to a separate copy. New names use
   the first available numeric suffix when needed. User-authored names remain
   unchanged by language selection.
4. Confirm. Items append with new IDs, preserved quantities/units/notes/currency,
   and unchecked purchase state. Both legacy and numeric price fields clear
   together when prices are not retained. Duplicate names are warned about;
   quantities and prices are never silently merged.
5. Success follows the completed local save. View Today opens the copied date.
   Undo stays available in the result sheet. The dialog cannot close during a
   save, and failed writes retain choices for retry.

## Data safeguards

- `ShoppingRepeat` contains the pure copy and Undo transformations and an
  in-memory receipt identifying added items and newly created lists.
- `LocalShoppingRepository.applySessionAction` applies a transformation through
  `SyncStore.mutateSession`. Validation and transformation run inside the same
  serialized write as local persistence and queue creation, against the latest
  visible destination. Existing editor baselines are not overwritten.
- The source date is never written. Only the destination date enters the normal
  schema-2 cloud queue; existing merge, revision and operation-receipt behavior
  applies. Unseen cloud edits conflict with Undo rather than silently disappearing.
- Undo requires all copied items to match their receipt, including purchase,
  pricing, notes, placement and order. It refuses removed items or renamed/moved
  created lists. A created list that acquired unrelated items is kept. Original
  destination items and unrelated later changes are preserved.
- Account generation is checked again in the queued transformation. Closed
  account stores reject the action. The legacy repository fallback strictly
  decodes existing data instead of treating malformed data as empty.
- Mutation payloads remain below the existing 700 KiB safeguard. A rejected
  mutation leaves the date and pending queue unchanged.
- Midnight and destination-list identity/name changes return to updated review;
  item-only changes can safely coexist and are preserved at confirmation.
- Dates remain local Gregorian civil-day keys regardless of the display calendar.
  There is no new persistence field, migration, sunset logic or location access.

## Verification and remaining acceptance

Automated tests cover copying/clearing legacy prices, keeping prices and pricing
basis/currencies, ordering, pending-only selection, collisions, source preservation,
Undo after edits, queued-update races, restart/offline queues, account isolation,
cloud three-way merge/retry behavior, payload limits and malformed legacy input.
Widget checks cover save retry, midnight, changed destinations, all languages,
Arabic RTL, 320x640 and 640x360 layouts at 1.3x text, and light/dark presentation.
Optional real-font previews are produced by `add_to_today_sheet_test.dart` under
`SHOPTRACK_VISUAL_PREVIEW` and per-language `SHOPTRACK_PREVIEW_*_FONT` defines.

25 October 2026 verification: static analysis is clean; the complete Flutter
suite passed 431 tests with 17 optional visual previews skipped. The separate
real-font preview check passed and English, Bangla, Arabic and Chinese sheet
renders were inspected. No Android APK was built.

26 October 2026: the user requested a debug APK. `flutter build apk --debug`
completed successfully at `build/app/outputs/flutter-apk/app-debug.apk`.
Existing Java native-access and Firebase Kotlin-plugin migration warnings were
reported; the build succeeded without dependency upgrades or release changes.

On the physical phone, check the actual History menu and sheet motion, copy into
an already populated Today with several currencies/lists, retained vs cleared
prices, and guarded Undo. Then confirm offline/restart/reconnect on the same
account and an independent addition from another device. Automated tests do not
prove hardware feel or live Firebase behavior. No production data was accessed.
