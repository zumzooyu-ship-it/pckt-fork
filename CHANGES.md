# Pckt v1.1.0: audit fixes, category explorer, bills & notifications polish

## What changed

* **Categories, Search & Insights:**
  * `SpendingBreakdownScreen` now supports **Spent | Income | All** modes (works with both Expense and Income custom categories).
  * `CategoryDetailScreen` adds live in-category search, direction toggle (All / Spent / Income), **Merchants vs Notes** grouping with full expandable list, case-insensitive merging (`SWIGGY` + `Swiggy`), counterparty/note fallbacks, and deep-linking into Activity.
  * `InsightsScreen` adds a **By payment mode** breakdown (`UPI`, `Card`, `Wallet`, `Cash`, etc.) with drilldowns.
  * `ActivityScreen` adds **Sort & group** (`Newest`, `Oldest`, `Highest`, `Lowest`; group by Date, Merchant/Header, or Note), **`#tag`** filter chips extracted from notes, unconverted foreign currency totals notice, and `/activity?category=&q=` routing.
* **Transactions & Rules:**
  * `AddTransactionSheet` suggests categories as you type from learned rules & keywords, prevents stale archived account IDs from leaking on save, and disables foreign currency changes on Transfers.
  * `EditTransactionSheet` and `TransactionSheet` ask *"Only this"* vs *"Always"* when recategorising a merchant instead of silently rewriting rules, keep Transfer currency locked, add **`#tag`** quick chips inside notes, and add a **Link bill** shortcut.
  * `Settings → Categories` adds a direct *View transactions* shortcut and an **Auto-rules** manager to inspect/delete learned merchant rules.
* **Bills, Subscriptions & Recurring:**
  * Fixed `_BillEditor` initial currency & added a currency picker, active/paused toggle, clamped date picker ranges for overdue bills, dynamic reminder time caption, and clearable optional `CategoryField`.
  * Fixed `BillsScreen` `Next 30 days` summary (counts multiple weekly/biweekly cycles in `[0, 30]` days without counting overdue as upcoming; shows overdue separately).
  * Fixed `BillDetailScreen` missing future due cycles (`> 31` days) and out-of-order weekly `_MonthCard` cycle matching, and surfaces unconverted foreign transactions clearly.
  * Fixed `markBillPaid` & `addDetectedBill` foreign currency amount recording and duplicate transaction-link guards; `MarkPaidSheet` adds a manual paid-date picker and prefers matching-currency candidates.
  * Fixed 30-day calendar drift on `RecurringPayment.next` (`advanceDue`), short-name substring false suppression (`sameBillName`), and made recurring tiles open the full list of payments.
* **Notifications, Database, CSV & Backup:**
  * Unified all notification providers onto one `LocalNotifications` instance, initialized timezone DB once on Android, deep-linked `bill:<id>` notifications to bill details, suppressed background SMS snackbars when paused, awaited SQLCipher DB close before `pckt/bg` shutdown, and made Android `requestNotifications` await the OS dialog result.
  * Consolidated notification controls under **Settings → Notifications** (with Bill reminder time picker & permission warning banner) and consolidated `Scan period manually` in Settings to `showScanPeriodSheet`.
  * Fixed `mergeInto`, `deleteTxn`, `updateTxn`, `setConversion`, and `applyTemplateToMessage` sync for `billPayments`, `bills.lastPaidAt`, `txnLinks`, and `duplicateOfId`; fixed `Reset imported data` clearing `sms.pendingRealtimeMillis`.
  * Fixed `CsvImporter` same-day `00:00:00` duplicate false skips via pre-existing quota matching + `last4` account matching, and fixed `AutoBackupController` clearing stale fallback errors & warning clearly on Android scoped storage fallback.
* **Dashboard, Onboarding & Forms:**
  * Fixed zero-spend bar tooltip (`₹0` instead of 2% bar height), added month-over-month spend pill & tappable Income/Spends pills on `HeroCard`, hoisted bill lookups out of `SliverList.builder`, separated Credit Card balances summary cleanly, made Onboarding scrollable on small screens, disabled runtime Google Fonts HTTP fetches offline, and preserved cursor position in `AmountInputFormatter`.
* **Schema & Data Compatibility:** Kept `schemaVersion => 6` unchanged for seamless in-place updates and backup/restore from `v1.0.9`.

---

# Pckt v1.0.9: instant background add, notification clean-up, audit fixes

## What was wrong in v1.0.8 (found in the audit)

1. **Transactions were only added when you opened the app.** The native `SmsAlertReceiver` posted a
   "₹250 debited · tap to add it to Pckt" notification and left a marker; the Dart pipeline (parser, dedup, store)
   only ran when the app next came to the foreground. That notification added nothing, and the real
   "Expense added" notification fired only at that moment, so it looked like it arrived late.
2. **"Auto-scan inbox on app open" did nothing.** The switch was stored but no code read it.
3. **Notification taps went nowhere.** Payloads (`activity`, `budgets`, `bills`) were never handled.
4. **Budget alerts only ran with the app open.**
5. **The CI workflow `build-pckt-v108-r2.yml` unpacked an embedded copy of the v1.0.8 source over the repo on every
   run**, so any change you committed was overwritten before building. Removed; the workflow now builds exactly
   what is in the repo. Its signing key lived only in a GitHub cache (deleted after 7 days of no use, which makes Android
   refuse to update the app in place); the workflow now supports a permanent key from repository secrets.
6. `timezone` was imported but not declared in `pubspec.yaml`; two tests were stale (schema version 6, CSV header);
   one test file lacked imports; a method was named `ReloadIfPossible`.
7. Merchant names were empty for Axis card spends, for `refund ... at MYNTRA has been credited` and for the dashed
   `UPI-DR/<ref>/<name>. Bal ...` form.

## What changed

* **Instant add, app open or closed.** `SmsAlertReceiver` now only pre-filters (so OTPs/chats don't start anything) and
  hands the SMS to `SmsBackgroundIngest`:
  * app process alive: the running app is told over `pckt/live` and adds it at once (snackbar if you are looking at it,
    notification if the app is in the background);
  * app closed: a short-lived headless Flutter engine runs `smsBackgroundMain` (`lib/main.dart`), which runs the
    normal pipeline and posts the notification. Jobs are serialised, capped at 9 s (the OS limit for receivers) and fall
    back to the next app open if anything fails.
  * The message is always read back from the inbox, never from the broadcast text, so it has its real id and cannot be
    added twice (the receiver waits for Android to write it, up to ~3.6 s).
* **Notifications:** removed "tap to add". "Expense added / Income added / Transfer added" is the only transaction
  notification; it is skipped while the app is on screen. Tap it to open Activity.
* **Settings → SMS:** *Add transactions instantly* (default on) and *Notify me when one is added* (default on).
  The dead auto-scan switch is gone.
* **Database:** `busy_timeout = 5000` so two connections never fail with "database is locked".
* **Parser:** the three merchant fixes above (with regression tests).
* **Build:** `build_apk.sh`, `scripts/make_keystore.sh`, a clean GitHub workflow with analyze and tests, `RELEASE_NOTES.md`.
* **Tests:** `test/live_sms_test.dart` (inbox delay, no duplicates, marker kept, not connected), merchant tests, stale tests fixed.

---

# Pckt v1.0.7 Master — Unified Release (Combining All v1.0.5 + v1.0.6 Improvements)

# What changed in v1.0.5 (built on top of v1.0.4)

## 1. Fixed automatic historical SMS scan on app open / resume
* **Root cause fixed**: Previously, opening or resuming the app ran `SmsSyncController.sync()`, which fell back to `smsImportFrom` (the 1-month or 6-month period picked during setup) whenever `smsLastSync` was missing, cleared by *Reset imported data*, or left unset after `scanPeriod` / `refreshLatest`, and also wiped and re-imported SMS when `smsParserVersion` was checked before saving.
* **New behavior**: Opening or resuming the app **never** scans past periods (`1 month`, `6 months`, etc.) automatically. It runs `pickupIncomingSms()`, which only picks up brand-new SMS messages that arrived since the app was last open (or flagged by `SmsAlertReceiver.kt`), and immediately pins `smsLastSync`.
* **Manual scan when you want it**: Use the top-right **Scan** button on Home (*Latest only · Last 7 days · Last month · Last 3 months · Last 6 months · Last year · Custom period*) or *Scan period manually* in Settings whenever you want to scan past messages.
* **Onboarding & Settings**: Added **From now on (do not scan past SMS)** so you can connect SMS for live incoming transactions without scanning past inbox history at all. *Reset imported data* now pins the sync marker to `now` so reopening the app never re-imports deleted past messages.

## 2. "Debit / Credit" (Dr / Cr) label in Teach Pckt + Built-in Parser Direction Upgrade
* **New `Debit / Credit` label in Teach Pckt**: Tap **Debit / Credit** in Step 2 of the template editor and tap the word in the message (`debited`, `credited`, `Dr`, `Cr`, `spent`, `received`, `withdrawn`, `deposited`, etc.).
* **Teach what the word means**: An interactive card lets you select whether the tapped word (e.g. `"Cr"` or `"Dr"`) means **Credited · Income (Money in)** or **Debited · Expense (Money out)**.
* **Dynamic two-way matching**: With *Also detect opposite messages from this bank* enabled (default), teaching Pckt one message with `"Cr"` = Income automatically lets the same template read `"Dr"` / `"debited"` in the same position as Expense (and vice versa). Direction words inside adjacent amount anchors are generalized automatically, and you can also customize the bank's Debit and Credit word lists or use `(?<type>Dr|Cr|…)` in regex rules.
* **Teach Pckt from anywhere**: Added **Teach Pckt** to *Parsed* messages in the SMS log, to source cards inside any transaction's detail sheet, and added a one-tap **Restore** button on user-deleted messages in the SMS log. Even if a message was already parsed with the wrong direction, teaching Pckt from it updates that transaction immediately.
* **Built-in `SmsParser` direction fixes**:
  * Strips closing-balance `Cr`/`Dr` markers (`Avl Bal Rs 12,000 Cr`, `Bal: 500 Cr.`, `Cr Bal`) before direction detection so balance signs never cause a debit to be misread as income (or vice versa).
  * Strips doctor titles (`to Dr. Sharma`, `from Dr. Ramesh`, `at Dr. Lal Pathlabs`) so `"Dr."` before a person/clinic name is never misread as `Dr` (Debited).
  * Prioritizes explicit own-account phrasing (`credited to your A/c`, `debited from your A/c`, `; MERCHANT credited`) so two-party alerts like `"Rs 500 debited from Sender and credited to your A/c XX1234"` are always classified accurately.

## 3. Stability & Feature Correlations Across the App
* **Editing transactions**: Flipping a transaction between Expense and Income in *Edit details* now automatically cleans up invalidated split/repayment links and recomputes `linkedMinor`; changing an account to/from *Cash* updates the payment mode; editing an amount or date updates any linked *BillPayment* history row.
* **Recurring → Bills**: Every detected recurring subscription in *Insights → Recurring* now has a one-tap **Track in bills** button that adds it to *Bills & subscriptions* along with all its past payments pre-linked.
* **AI Assistant tools**: `list_accounts` now includes known account balances, and a new `upcoming_bills` tool lets the *Ask* assistant answer questions about your upcoming bills and subscriptions.
* **Multi-currency BalanceParser**: Reads closing balances in all supported currencies, not just INR.

---

# What changed in v1.0.4 (built on top of v1.0.3)

Everything is in the source in this folder. `flutter analyze` is clean (only the pre-existing `material.dart`
deprecation infos); the new unit tests (`test/v104_features_test.dart`) pass. The database-backed tests need
SQLCipher and could not be run in the build sandbox, so run `flutter test` on your machine / CI.
**Database schema is now v6** (new `bill_payments` table, `bills.started_on`); old data migrates automatically and
the JSON backup includes the new table.

## 1. Pull-to-refresh vs. the top-right Refresh button (Home)
* **Pull down** now only reads the *latest* messages: today and the last day or two (`SmsSyncController.refreshLatest`).
  It never re-reads the scan period, never re-parses, and does not touch the incremental-sync marker.
* **Top-right button** opens *Scan messages*: Latest only · Last month · 3 months · 6 months · Last year ·
  **Custom period** (date-range picker). `SmsSyncController.scanPeriod` reads just that window, adds only what was
  missed (already-read messages are skipped, nothing is duplicated) and re-applies your taught templates to skipped
  messages. The saved scan period in Settings is left alone.
* Settings → SMS lost its redundant *Sync now* button (Home does that); *Scan period* stays there as the saved start date.

## 2. Balances stay hidden
Tapping an account row while balances are hidden no longer reveals them (it used to switch the eye on). Only the
eye icon shows balances; while hidden, tapping a balance does nothing but hint at the eye, and the balance editor
cannot be opened blind (Home and Settings → Accounts).

## 3. "Cash" + bank bug
A manual transaction's payment mode now follows the account you pick: bank → no "Cash" label, Cash account → Cash,
credit card → Card, wallet → Wallet. The detail screen shows the "Cash" pill only for the Cash account itself (old
entries that were wrongly tagged cash are fixed too, no migration needed). A **Cash** account is created
automatically the first time you open *Add*, so "paid in cash" is one explicit choice.

## 4. Bills & subscriptions
* **One button**: *Add bill / subscription* (the sheet still has the Bill / Subscription switch).
* **Clean Home card**: shows only running bills (nearest due first, with a one-tap ✓ *Mark as paid*). The create button
  appears on Home **only when you have none**; otherwise a small **+** next to the title (and inside *All bills*).
* **Auto-detect**: recurring payments found in your SMS/email transactions (steady cadence + similar amount, or just
  two payments when the text says EMI / insurance / rent / Netflix / mandate / autopay…) appear as
  *Found in your messages* on Home and in All bills: **Add** creates the bill *with the payments already made as its
  history*, **✕** dismisses it for good. (`features/bills/bill_detection.dart`)
* **Link a transaction to mark paid**: *Mark as paid* opens a picker of your recent unlinked debits (best matches by
  name/date first, searchable). The amount can be anything: the bill's amount is optional and only a reference
  (Rs 320 bill, Rs 310 / 325 / 330 payment all work). Also: *Mark paid without linking*, or *add the bill amount as an
  expense*. Each transaction can be linked to one payment only.
* **Payment history per bill**: tap a bill → month-by-month list since it started (set *Started on* in the editor) with
  every linked payment, its date, amount, merchant and account, status (Paid / Not paid / Upcoming), totals
  (paid so far, count, average), **Link the payment** for a missed month, and unlink. Deleting a bill asks first.

## 5. Insights: full donut view
Tap the donut (or *Full view · periods*) → full screen with **This month · Last month · 3 months · 6 months ·
1 year · All time · Custom**. Tap a category → merchants, the bills & subscriptions in that category (with what you
paid in the period) and every transaction; tap a merchant or a transaction to go deeper.

## 6. "Acc Bal" label in Teach Pckt
The template editor (pasted message, or *Teach Pckt* on an ignored message) has an optional **Acc Bal** label for the
closing balance in the SMS. Regex rules accept an optional `(?<balance>…)` group. The balance is stored on the
account the message names (newest message wins) and follows the eye toggle.

## 7. Audit, privacy and backup
* Removed the redundant **Make transfer** button (Edit details already has Expense / Income / Transfer).
* Removed duplicate **Add bill / Add subscription** buttons, the duplicate empty-state + FAB, and *Sync now* in Settings.
* **Automatic backup** (Settings → Data): one daily backup that **replaces the previous file**
  (`pckt-auto-backup.json`, written atomically). Choose a folder yourself or let Pckt create its private folder; you
  can name the folder. Optional **also after every change** (20 s after the last edit). If the chosen folder isn't
  writable, Pckt falls back to its private folder and says so. Backups are plain JSON (they contain your messages),
  so the default private app folder is the safest place; keep any folder you choose private.
* Privacy checks: database stays SQLCipher-encrypted, no cloud backup (`allowBackup=false`), screenshots/recents blocked,
  balances hidden by default, nothing leaves the phone unless you connect an LLM.

---

# What changed in this build (v1.0.3)

Everything below is in the source in this folder. `flutter analyze` is clean apart from the pre-existing
`material.dart deprecated` infos; the unit, DB and widget tests pass (see **Tests**).

## IMPORTANT: GitHub workflow
`.github/workflows/build-pckt-all-6-features.yml` used to **unpack an old base64 tarball over the source on every
build**, which would have silently reverted any change you committed. That step is removed. The workflow now just
checks out the repo, runs `build_runner`, and builds the APK.

## 1. Home
* **Eye toggle** on *Account balances*: every balance and the total show `••••••` until you tap the eye. Hidden again
  every time the app starts. (Settings → Accounts follows the same switch.)
* **Pie chart removed** from Home (moved to Insights). *Recent transactions* now follows directly (12 rows, "See all").
* **Bills & subscriptions card** is always on Home: upcoming items, plus **Add bill** / **Add subscription** buttons,
  also when you have none yet. The Ask tab is untouched.

## 2. Adding a transaction
* Date **and time** pickers (also for transfers); future times are rejected.
* **Paid from / Received in** account for Expense and Income (remembers the last one you used).
* **Collapsible category**: one compact row; tap to open the grid, pick one and it closes.
* **Notes** field.

## 3. Viewing / editing
* Transaction screen: category is a compact row (tap *Change* to expand), then notes, Edit / Make transfer, then
  sources, split-with-friends, etc.
* **Notes** editable straight from the transaction screen (tap the note) and in *Edit details*.
* *Edit details* now has **Expense / Income / Transfer**. Switching an existing transaction to Transfer lets you pick
  the other account (with a swap button), pair it with a matching entry that already exists, or have the other leg
  created for you. Editing one leg of a paired transfer updates the other (amount, time, note, direction).
  *Not a transfer* undoes it and asks what to do with the other leg.
* **Split indicator** on every list row: a small coins icon plus "your share ₹250" (payment) or "repayment ₹250"
  (money received that settled a split). A note icon shows when a transaction has notes.

## 4. Transfers
Auto-detection already existed (debit from one own account + equal credit to another within an hour). It now
uses a 90-minute window, picks the closest *unpaired* match (a leg can no longer be paired twice), also pairs
messages the parser already flagged as transfers, and locks both legs into *Transfers*. Detected transfers are edited exactly like
manual ones (see 3).

## 5. Insights
Pie chart "Where it went" for the selected month, a month-by-month **Income / Spent table** under the 6-month bar
chart (plus the month's totals in the chart header). Tap any **category** or **merchant** to see every payment behind
that total for the month.

## 6. Notifications
Before: a native alert ("₹250 debited · HDFC, tap to add it") appeared when an SMS arrived, but nothing was
announced once the transaction was actually added. Now **"Expense added · ₹250"**, **"Income added · …"** and
**"Transfer added · HDFC ••1 → SBI ••2"** are posted whenever the app adds a transaction by itself (SMS or email).
Only transactions from the last 3 days are announced, more than three at once become one summary, and a transfer
is one notification. Switch: Settings → SMS → *Transaction added alerts*.
Android cannot run Pckt's parser while the app is closed, so the transaction is added the next time Pckt opens
(or from the notification tap); the instant alert tells you a message arrived.

## 7. Parsers and import / export
* **Message rules** (Settings → Message templates): saved rules are listed, can be switched off, edited
  (the editor now shows the exact words you originally tapped) or deleted. New: **regex rules**
  (named groups `amount`, `merchant`, `account`, `reference`) with live testing, and **import / export** of rules as
  JSON (menu in the top-right). Import accepts Pckt's own export, a full Pckt backup, or a generic list of regex rules
  (`[{"name","sender","direction","pattern","sample"}]`, also with numbered `groups`).
* **CSV import** (Settings → Data → *Import transactions (CSV)*): new. Reads Pckt's own export (notes, accounts,
  times, transfers and their pairs round-trip) and other apps / bank statements such as **Axio**: columns are found by
  name in any order; dates in 20+ layouts, optional separate time column; signed amounts, a Type column, or separate
  Debit / Credit columns. Missing accounts and categories are created, duplicates are skipped (importing twice is
  safe), transfer legs are paired. A preview shows what will happen first.
* **CSV export** gains `id` and `transfer_pair_id` (appended; old column positions are unchanged).
* **JSON backup** is a raw table dump, so it already carries notes, rules, links and everything new.
* Not carried by CSV: friend-split links (`settled_amount` / `your_share` are exported for reading, but links need
  both transactions). Use the JSON backup to keep them.

## 9. Activity filters
Filters button: by **account** (several at once, or "No account"), **time period** (today, 7 / 30 days, this / last
month, 3 months, this year, or a custom range), and **category**. Combine with the existing type chips and search
(which now also searches notes and account digits). Active filters show as removable chips, with a totals row
(count, spent, received) for what is on screen.

## 8. Review fixes
* The day totals in Activity were recalculated per row (quadratic); now computed once.
* Switching Expense ↔ Income in the editor clears a category that no longer fits (instead of leaving it behind).
* Existing template editor re-guessed fields instead of showing the saved ones.
* Deleting / reverting a transfer clears pair links on both ends; making a transaction a transfer removes its split
  links (a transfer can't be split).
* Three test fixtures did not compile after schema v5 (`linkedMinor`), and the v4 migration test expected schema 4.

## Tests
`flutter test` (needs SQLCipher, i.e. run it on your machine). New: `test/stability_features_test.dart` (CSV
parsing, rule import, regex rules), `test/transfers_import_db_test.dart` (convert/revert transfers, sync, CSV round
trip), `test/ui_smoke_test.dart` (home balance toggle, add sheet, transaction sheet, activity filters, insights
drill-down, split indicator).
