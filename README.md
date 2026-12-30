<p align="center">
  <img src="screenshots/app-icon.png" width="112" height="112" alt="Life2Gpx App Icon" />
</p>

<h1 align="center">Life2Gpx</h1>

<p align="center">
  <strong>An automatic, privacy-first personal life tracker for iOS — stored entirely as open, standard GPX 1.1 files you truly own.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.2%2B-007AFF?style=flat-square&logo=apple" alt="iOS 17.2+" />
  <img src="https://img.shields.io/badge/SwiftUI-5%20%2F%206-F05138?style=flat-square&logo=swift&logoColor=white" alt="SwiftUI" />
  <img src="https://img.shields.io/badge/Format-GPX%201.1-34C759?style=flat-square" alt="GPX 1.1" />
  <img src="https://img.shields.io/badge/Storage-Local--First-5856D6?style=flat-square" alt="Local-First" />
  <img src="https://img.shields.io/badge/Version-1.0-orange?style=flat-square" alt="Version 1.0" />
</p>

---

Life2Gpx quietly records your daily visits and movements in the background with minimal battery impact, automatically matches places, classifies activities (walking, running, cycling, driving, transit, and custom types), syncs workouts and steps, and saves every single day into a clean, human-readable `.gpx` file on your device.

No accounts. No proprietary cloud lock-in. No subscriptions. Your entire location history remains accessible in the Files app, backed up locally and optionally to your own iCloud Drive, ready to inspect, edit, clean up, or export anytime.

> *All screenshots below were captured on iPhone 16 Pro using 100% synthetic demo data in Zurich.*

<p align="center">
  <img src="screenshots/01-timeline-map.png" width="260" alt="Daily Timeline and Map" />
  &nbsp;&nbsp;
  <img src="screenshots/06-manage-places.png" width="260" alt="Manage Places with Map and Polygons" />
  &nbsp;&nbsp;
  <img src="screenshots/09-data-cleanup.png" width="260" alt="Historical Data Cleanup" />
</p>

---

## Table of Contents

- [Core Principles](#core-principles)
- [Features in Depth](#features-in-depth)
  - [1. Daily Timeline, Map & Calendar](#1-daily-timeline-map--calendar)
  - [2. Edit Mode, Saved Groups & Overlap Intelligence](#2-edit-mode-saved-groups--overlap-intelligence)
  - [3. Places, OSM Polygons & Duplicate Resolution](#3-places-osm-polygons--duplicate-resolution)
  - [4. Activity Classification Engine & Rules](#4-activity-classification-engine--rules)
  - [5. Backup Browser & Historical Data Cleanup](#5-backup-browser--historical-data-cleanup)
  - [6. Sharing, PDF Reports & Data Anonymizer](#6-sharing-pdf-reports--data-anonymizer)
  - [7. Importing Data (Arc Backups, GPX, Places & Settings)](#7-importing-data-arc-backups-gpx-places--settings)
  - [8. Widgets, Notifications & Tracking Reliability](#8-widgets-notifications--tracking-reliability)
- [On-Device File Layout & GPX Extensions](#on-device-file-layout--gpx-extensions)
- [Building from Source](#building-from-source)

---

## Core Principles

- **Open Data Ownership:** Every day is written directly to `Documents/Gpx/YYYY/YYYY-MM-DD.gpx` using standard GPX 1.1 (`<wpt>` for visits, `<trk>`/`<trkseg>`/`<trkpt>` for movements) enriched with clean `<extensions>`.
- **Battery-Aware 24/7 Tracking:** Dynamically switches CoreLocation accuracy and distance filters between stationary and moving states, suppresses indoor GPS drift inside known places, and recovers cleanly across app restarts, midnight rollovers, and timezone changes.
- **Privacy First:** Zero third-party analytics or remote servers. Optional place-search API keys are stored in iOS Keychain, iCloud backups stay in your private container, and exports support one-tap **Data Anonymization**.
- **Safety Net Everywhere:** Every user edit, split, merge, cleanup fix, or backup recovery automatically writes a versioned local backup first so changes are always reversible.

---

## Features in Depth

### 1. Daily Timeline, Map & Calendar

<p align="center">
  <img src="screenshots/01-timeline-map.png" width="260" alt="Main Timeline and Interactive Map" />
  &nbsp;&nbsp;
  <img src="screenshots/03-calendar-picker.png" width="260" alt="Available Days Calendar Picker" />
  &nbsp;&nbsp;
  <img src="screenshots/11-onboarding.png" width="260" alt="Guided Onboarding Walkthrough" />
</p>

- **Resizable Split Map & Timeline:** Drag the handle to expand the map, collapse it for full-screen timeline browsing, or tap any visit, track, or group to zoom directly to it.
- **Rich Activity & Visit Cards:** Displays timestamps (with configurable local-time handling for travel), durations, distances, average speeds, step counts, custom place icons, and optional inline Photos from your library.
- **Available-Days Calendar Picker:** Native iOS calendar sheet (`UICalendarView`) that automatically grays out days without recorded GPX data and shows your total recorded days at a glance.
- **Global & External GPX Compatibility:** Handles huge pole-to-pole date ranges and International Date Line (`-180°` / `+180°`) crossings without wrapping artifacts, preserves distinct polylines and accurate speeds for multi-segment (`<trkseg>`) external GPX files, and supports Mainland China GCJ-02 / WGS-84 coordinate conversion.
- **Guided Onboarding:** A 5-page walkthrough introduces Life2Gpx and steps through Location, Motion & Fitness, Notifications, and HealthKit permissions (with an immediate **Skip** option and a top banner if location access is missing).

---

### 2. Edit Mode, Saved Groups & Overlap Intelligence

<p align="center">
  <img src="screenshots/02-edit-mode.png" width="260" alt="Edit Mode with Live Map Selection" />
  &nbsp;&nbsp;
  <img src="screenshots/05-overlap-warning.png" width="260" alt="Temporal Overlap Warning and Inline Split Fix" />
</p>

- **Live Map Selection in Edit Mode:** Selecting visits, tracks, or groups highlights them directly on the map and frames everything in view.
- **Full Timeline Editing:**
  - **Add Visit / Add Track** right from Edit Mode when nothing is selected, including a **Tap Map to Add Trackpoints** mode inside the track editor.
  - **Merge** contiguous tracks or visits, **Split** any track or visit at a chosen point/time, or **Delete** items — with automatic post-edit merging of adjacent same-type tracks and consecutive same-place visits.
  - **Pinpoint Trackpoint Editor:** Inspect and edit coordinates, timestamps, elevations, and extensions with pinned Cancel/Done controls and auto-commit on save.
- **Persistent Saved GPX Groups:** Group multiple visits and tracks under a custom name and SF Symbol or Emoji icon (e.g., *Midday Errands*). Groups are stored cleanly inside the GPX file's root `<TimelineGroups>` extension so they persist across sessions and devices, alongside temporary quick-grouping via the timeline slider.
- **Temporal Overlap Warnings:** Optionally flags items whose time intervals collide with a red `!` badge. Tap the badge to inspect the exact overlaps in a scrollable popover and run a lossless one-tap **Split Track at N Visits** fix.
- **Midnight Place Proposal:** Optional prompt to carry over the previous day's last place if a day begins after `00:00` without a midnight visit.

---

### 3. Places, OSM Polygons & Duplicate Resolution

<p align="center">
  <img src="screenshots/06-manage-places.png" width="260" alt="Manage Places Map and List" />
  &nbsp;&nbsp;
  <img src="screenshots/07-duplicates-overlaps.png" width="260" alt="Duplicates and Radius Overlaps Inspector" />
</p>

- **Manage Places:** Interactive split map and searchable list displaying circular radii, multi-vertex polygons, custom icons, favorites, street addresses, and live conflict counters (`⚠️ N issues`).
- **Multi-Provider Place Search:** Search across **Apple Maps**, **OpenStreetMap**, **Google Places**, **Foursquare**, **Mapbox**, **Yelp**, **HERE**, and **Gaode**, with drag-to-reorder priority, Keychain-secured API keys, and liberal search that matches non-Latin place names from Romanized/Latin input.
- **Create Place from Visit:** Turn any unknown or one-time visit directly into a saved Place from the visit editor, carrying over coordinates, address, and provider category IDs.
- **Keyless OpenStreetMap Polygon Outlines:** Inside the polygon editor, fetch real building footprints and park boundaries directly from OpenStreetMap (no API key required) — tap to cycle overlapping shapes, simplify vertices (20/40 pts), and undo edits cleanly.
- **Duplicates & Overlaps:** Fast sweep-line detector identifies nearby similarly named duplicates, shared provider IDs, and overlapping circle/polygon perimeters. Inspect each pair on a dual-overlay Apple Map and **Merge** (preserving `previousIds` and metadata from all providers), **Edit**, **Ignore**, or **Delete**.

---

### 4. Activity Classification Engine & Rules

<p align="center">
  <img src="screenshots/10-activity-rules.png" width="260" alt="Customizable Activity Splitting and Categorization Rules" />
</p>

- **Two-Stage Rule Pipeline:**
  1. **Splitting Rules:** Break long raw movement tracks into distinct activity segments using CoreMotion confidence/activity flags and HealthKit workout boundaries.
  2. **Categorization Rules:** Classify tracks using configurable combinations of speed, distance, duration, steps, elevation, and motion evidence (including built-in types like walking, running, cycling, scooter, motorcycle, automotive, train, bus, boat, airplane, plus unlimited custom track types and colors).
- **Auto-Merge & Track Locking:**
  - Automatically absorbs small adjacent `unknown` tracks once a neighboring known track stabilizes, and auto-merges contiguous same-type tracks after manual edits or deletions.
  - **Lock Type (`<UserConfirmed>`):** Protect manually confirmed tracks — and optionally the currently active track — from being overwritten by the Activity Engine or HealthKit sync.
- **Reset to Defaults:** Restore splitting or categorization rules cleanly anytime.

---

### 5. Backup Browser & Historical Data Cleanup

<p align="center">
  <img src="screenshots/08-backup-browser.png" width="260" alt="Side-by-Side Backup Browser" />
  &nbsp;&nbsp;
  <img src="screenshots/09-data-cleanup.png" width="260" alt="Historical Data Cleanup Scanner" />
</p>

- **Side-by-Side Backup Browser (`Data management → Backup browser`):**
  - Opens directly on the day you're currently viewing and loads backups lazily per day for instant performance.
  - Browse days with local or iCloud backups via the header day picker and restricted calendar sheet.
  - Compares your **Current** timeline against any backup snapshot side-by-side across every GPX field, coordinate, trackpoint count, extension, and saved `<TimelineGroups>` assignment, highlighting exact changes with color-coded diff tags.
  - **Safe Atomic Recovery:** Always writes a forced safety snapshot of your current file before restoring a backup.
- **Historical Data Cleanup (`Data management → Data cleanup`):**
  - Scan a selected date range or your entire multi-year archive across **6 checks**:
    1. **Overlapping Items** — compacted per spanning track with one-tap lossless **Split Track at N Visits**.
    2. **Missing Time Ranges** — large unrecorded day gaps.
    3. **Flip-Flopping** — rapid back-and-forth track type oscillations.
    4. **Extreme Fragmentation** — chains of sub-minute micro-visits.
    5. **Speed / Type Sanity** — physically implausible combinations (e.g., `walking` at 40+ km/h) with suggested reclassification.
    6. **Places Outside Perimeter** — visits linked to places beyond their radius, proposing exact circular radius enlargement (skipping polygon-only places) and automatically re-evaluating all affected days.
  - Tap any issue to inspect and edit that day in the full timeline card, automatically scrolled to and highlighted in orange.

---

### 6. Sharing, PDF Reports & Data Anonymizer

<p align="center">
  <img src="screenshots/04-share-popover.png" width="260" alt="Share Timeline Popover with GPX, PDF, and Anonymize Options" />
</p>

- **GPX & PDF Timeline Exports:** Export **This Day** or any **Range of Dates** as individual GPX files, a single **combined GPX**, or a formatted **PDF Report** (at least one fitted page per day with an embedded map of visits, tracks, and groups).
- **Place Sharing:** From **Manage Places**, share all saved places or just the currently selected place as a Life2Gpx-importable JSON file.
- **One-Tap Data Anonymization:** Available on single-day, date-range, PDF, and Place exports — strips place and group names/IDs, converts all timestamps to UTC, and shifts all coordinates by a random global vector so you can share routes or bug reports without exposing private locations.

---

### 7. Importing Data (Arc Backups, GPX, Places & Settings)

Under **Options → Data management → Import data**:

- **Native Arc Backup Importer:** Streaming, native `zlib` importer for full **Arc App** backups (both **Places** and **Timeline** from `Import/Arc` or the Files app). Features a **Dry Run** preview, live sub-stage progress bar, conservative existing-day policies (`Skip Existing` default, `Merge Non-Overlapping`, `Replace with Backup`), Moves-era sensor handling, physical speed sanity guards, multi-day stay bridging, and automatic archiving of processed folders to `Import/Done/<timestamp>/`.
- **Import GPX:** Automatically organizes loose `.gpx` files dropped into the app's main folder into `Gpx/YYYY/` year folders with configurable duplicate handling.
- **Import Places:** Imports Life2Gpx `places.json` exports (via `Import/` or the file picker) and Arc place folders with duplicate detection and configurable merge strategies.
- **Portable Settings JSON:** Whenever backups are enabled, Life2Gpx automatically saves a versioned `Preferences/settings.json` (plus `Backups/Settings/`), including API keys, custom track types, activity rules, and category icons — importable on a new device via **Import settings** or shareable (with or without API keys) from **Settings → Logging**.

---

### 8. Widgets, Notifications & Tracking Reliability

- **Home Screen & Lock Screen Widgets:** Supports `.accessoryInline`, `.accessoryCircular`, `.accessoryRectangular`, `.systemSmall`, and `.systemMedium` displaying your current/last place name & icon, moving/stationary state, daily steps, and top 3 activities.
- **Smart Notifications:**
  - Optional **Unknown Place Check-In** alert after lingering at an unrecognized spot.
  - Optional **Unknown Track** alert (off by default; automatically cleared once classified).
  - Optional **Daily Unknown Items Recap** notification that deep-links directly to the target day (including previous days).
  - Optional **Dead Man's Switch** alert if background recording stops unexpectedly.
- **Hardened Background Tracking:**
  - Rehydrates today's GPX state off-main before evaluating live GPS fixes, rejects stale cached fixes, and suppresses indoor drift inside known places (circles & polygons).
  - Accumulates `CMPedometer` steps without undercounting and estimates `"Added from stationary"` departure timestamps using `CMMotionActivityManager` history.
  - Syncs `HKWorkout` activities safely while observing `UIApplication` protected-data availability so locked-screen queries never spam errors.
  - Built-in **Resource Usage** diagnostics (CPU, memory, battery) and configurable log retention (`Retention Days` & `Max Size`).

---

## On-Device File Layout & GPX Extensions

All user data lives directly inside the app's `Documents` directory (accessible via the iOS **Files** app):

```text
Documents/
├── Gpx/
│   └── 2026/
│       ├── 2026-12-29.gpx
│       └── 2026-12-30.gpx
├── Places/
│   └── places.json
├── Preferences/
│   └── settings.json
├── Backups/
│   ├── Gpx/2026-12-30/
│   │   ├── 2026-12-30-original.gpx
│   │   └── 2026-12-30-2026-12-30-14-20-00-000.gpx
│   ├── Places/
│   └── Settings/
├── Import/
│   ├── Arc/
│   └── Done/
└── Logs/
```

### GPX 1.1 Extension Structure

Standard GPX readers parse all `<wpt>`, `<trk>`, `<trkseg>`, and `<trkpt>` coordinates, elevations, and ISO-8601 UTC timestamps natively. Life2Gpx stores additional metadata in clean `<extensions>` blocks:

```xml
<gpx version="1.1" creator="Life2Gpx 1.0" xmlns="http://www.topografix.com/GPX/1/1">
  <wpt lat="47.38650" lon="8.51800">
    <ele>410.0</ele>
    <time>2026-12-30T07:22:00Z</time>
    <name>Design Studio</name>
    <extensions>
      <PlaceId>place-zh-studio</PlaceId>
      <Address>Viaduktstrasse 48, 8005 Zürich</Address>
      <Steps>1420</Steps>
      <TimezoneOffset>3600</TimezoneOffset>
      <HorizontalPrecision>12.0</HorizontalPrecision>
    </extensions>
  </wpt>

  <trk>
    <type>cycling</type>
    <extensions>
      <UserConfirmed>True</UserConfirmed>
      <GroupId>grp-midday-errands</GroupId>
      <GroupName>Midday Errands</GroupName>
    </extensions>
    <trkseg>
      <trkpt lat="47.36720" lon="8.54530">
        <ele>408.0</ele>
        <time>2026-12-30T07:05:00Z</time>
        <extensions>
          <ActivityConfidence>High</ActivityConfidence>
          <Cycling>True</Cycling>
          <WorkoutType>cycling</WorkoutType>
          <Steps>12</Steps>
          <Speed>3.8</Speed>
          <TimezoneOffset>3600</TimezoneOffset>
        </extensions>
      </trkpt>
    </trkseg>
  </trk>

  <extensions>
    <TimelineGroups>
      <Group>
        <Id>grp-midday-errands</Id>
        <Name>Midday Errands</Name>
        <Icon>fork.knife</Icon>
      </Group>
    </TimelineGroups>
  </extensions>
</gpx>
```

---

## Building from Source

### Requirements
- **iOS 17.2+** (app & Lock Screen / Home Screen Widget Extension)
- **Xcode 16+** (Swift 5 / Swift 6 concurrency compatible)
- **iOS Capabilities** (for device builds): Background Modes (`location`, `fetch`, `processing`), HealthKit, iCloud Documents, App Groups (`group.DeltaCygniLabs.Life2Gpx`), and Time-Sensitive Notifications.

### Swift Package Dependencies
Managed automatically via Swift Package Manager in `Life2Gpx.xcodeproj`:
- [CoreGPX](https://github.com/vincentneo/CoreGPX) — GPX 1.1 parsing & serialization
- [SwiftTimeZoneLookup](https://github.com/patrick-zippenfenig/SwiftTimeZoneLookup) — offline coordinate-to-timezone lookup
- [SymbolPicker](https://github.com/xnth97/SymbolPicker) — SF Symbol selection UI

### Setup & Testing
1. Clone the repository and open `Life2Gpx.xcodeproj` in Xcode.
2. Update the Signing Team & App Group / iCloud container identifiers in both the **Life2Gpx** and **Lockscreen WidgetsExtension** targets for your Apple Developer account.
3. Build and run on a device or Simulator (`⌘R`).
4. Run the automated unit test suite (`⌘U` or via CLI):
   ```bash
   xcodebuild test \
     -project Life2Gpx.xcodeproj \
     -scheme Life2Gpx \
     -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
     -only-testing:Life2GpxTests
   ```
