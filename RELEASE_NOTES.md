## Pckt v1.1.0

**Deeper category & search exploration, reliable bills, unified notifications, and full v1.0.9 data compatibility.**

* New: **Categories & breakdown** now supports **Spent | Income | All**, full in-category search, case-insensitive merging, and **Merchants vs Notes** grouping across every built-in and custom category.
* New: **Activity** adds **Sort & group** (Newest/Oldest/Highest/Lowest, Group by Date, Merchant/Header, or Note) and one-tap **`#tag`** filter chips (with quick tag chips inside transaction notes).
* New: Dedicated **Settings → Notifications** section for Transaction added alerts, Budget alerts, Bill & subscription reminders, reminder time-of-day picker, and OS permission status.
* New: **Settings → Categories** adds *Auto-rules* management and direct *View transactions*; recategorising now asks *"Only this"* vs *"Always for Merchant"*; *Add transaction* suggests categories as you type.
* Fixed: Bills & subscriptions currency handling, date picker bounds, due-cycle payment matching, upcoming cycles, 30-day recurring drift, same-day CSV duplicate false-skips, `mergeInto` / `deleteTxn` / template re-apply data sync, background SMS DB close ordering, Home zero-spend bar tooltip, and small-screen onboarding scrolling.
* Compatible upgrade from **v1.0.9** (`schemaVersion == 6` preserved; seamless in-place APK update and JSON backup restore).

See CHANGES.md for the full list.
