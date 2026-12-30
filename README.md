<p align="center">
  <img src="screenshots/app-icon.png" width="112" height="112" alt="Life2Gpx App Icon" />
</p>

<h1 align="center">Life2Gpx</h1>

<p align="center">
  <strong>An automatic, privacy-first personal life tracker for iOS — stored as open, standard GPX files you truly own.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-17.2%2B-007AFF?style=flat-square&logo=apple" alt="iOS 17.2+" />
  <img src="https://img.shields.io/badge/Format-GPX%201.1-34C759?style=flat-square" alt="GPX 1.1" />
  <img src="https://img.shields.io/badge/Storage-Local--First-5856D6?style=flat-square" alt="Local-First" />
  <img src="https://img.shields.io/badge/Version-1.0-orange?style=flat-square" alt="Version 1.0" />
</p>

---

Life2Gpx quietly turns your everyday movements and visits into a rich, searchable daily diary. It runs continuously in the background with low battery impact, matches your favorite places, classifies how you traveled (walking, running, cycling, driving, transit, and custom activities), tracks steps and workouts, and saves every day directly as a standard `.gpx` file on your device.

No accounts, no subscriptions, no proprietary cloud databases. Your entire location history stays in the Files app on your iPhone — with optional backups to your own iCloud Drive — ready to browse, edit, or export anytime.

> *All screenshots below were captured on iPhone 16 Pro using synthetic demo data in Zurich.*

<p align="center">
  <img src="screenshots/01-timeline-map.png" width="260" alt="Daily Timeline and Map" />
  &nbsp;&nbsp;
  <img src="screenshots/07-osm-outlines.png" width="260" alt="Place Polygons and OpenStreetMap Outlines" />
  &nbsp;&nbsp;
  <img src="screenshots/10-share-popover.png" width="260" alt="GPX and PDF Export with Anonymization" />
</p>

---

## Table of Contents

- [Why Life2Gpx?](#why-life2gpx)
- [Features](#features)
  - [1. Daily Timeline, Map & Calendar](#1-daily-timeline-map--calendar)
  - [2. Full Timeline Editing & Saved Groups](#2-full-timeline-editing--saved-groups)
  - [3. Places, Custom Polygons & OpenStreetMap Outlines](#3-places-custom-polygons--openstreetmap-outlines)
  - [4. Custom Track Types & Activity Rules](#4-custom-track-types--activity-rules)
  - [5. Sharing, PDF Reports & Privacy Anonymizer](#5-sharing-pdf-reports--privacy-anonymizer)
  - [6. Backups, Arc Importer & Archive Tools](#6-backups-arc-importer--archive-tools)
  - [7. Widgets & Smart Notifications](#7-widgets--smart-notifications)
- [File Layout & GPX Format](#file-layout--gpx-format)
- [Building from Source](#building-from-source)

---

## Why Life2Gpx?

- **You own your data:** Every day is saved as a plain GPX 1.1 file (`Gpx/YYYY/YYYY-MM-DD.gpx`) that works with any mapping, GIS, or archival tool.
- **Privacy by design:** Everything stays on your device. Optional place-search API keys are stored in Apple Keychain, optional backups use your personal iCloud Drive, and exports include one-tap anonymization.
- **Built for all-day recording:** Automatically adapts GPS accuracy between stationary stays and active travel to keep battery usage low, while syncing steps and Apple Health workouts automatically.

---

## Features

### 1. Daily Timeline, Map & Calendar

<p align="center">
  <img src="screenshots/01-timeline-map.png" width="260" alt="Daily Timeline and Interactive Map" />
  &nbsp;&nbsp;
  <img src="screenshots/02-group-map.png" width="260" alt="Saved Group Highlighted on Map" />
  &nbsp;&nbsp;
  <img src="screenshots/03-calendar-picker.png" width="260" alt="Calendar Picker with Recorded Days" />
</p>

- **Interactive Split View:** Drag the divider to expand the map or collapse it for full-screen timeline reading. Tap any visit, route, or group to focus and highlight it on the map.
- **Rich Daily Cards:** See arrival times, durations, distances, average speeds, step counts, custom place icons, and optional inline photos taken during each visit or trip.
- **Saved Timeline Groups:** Bundle related visits and trips under a custom name and SF Symbol or Emoji icon (such as *Midday Errands*). Groups are stored right inside the GPX file so they stay organized everywhere, alongside a quick slider for temporary grouping.
- **Effortless Day Navigation:** Swipe between days or jump straight to any recorded date in the calendar picker, where days without data are automatically grayed out.

---

### 2. Full Timeline Editing & Saved Groups

<p align="center">
  <img src="screenshots/04-edit-mode.png" width="260" alt="Edit Mode with Live Map Selection" />
  &nbsp;&nbsp;
  <img src="screenshots/05-edit-track.png" width="260" alt="Track and Trackpoint Editor" />
</p>

- **Visual Edit Mode:** Select visits, tracks, or groups to highlight and frame them live on the map, then **Merge**, **Group**, **Ungroup**, **Split**, or **Delete** with a tap.
- **Create Visits & Tracks:** Add new visits or tracks directly from Edit Mode, or draw routes by tapping points straight onto the map.
- **Detailed Track & Visit Editors:** Reclassify track types, lock confirmed tracks so automatic rules never overwrite them, inspect or adjust individual GPS points, change visit times and places, or turn any one-time stop into a saved Place.
- **Smart Auto-Merge:** Optionally merges adjacent tracks of the same type after edits or deletions and combines consecutive visits at the same place automatically.

---

### 3. Places, Custom Polygons & OpenStreetMap Outlines

<p align="center">
  <img src="screenshots/06-manage-places.png" width="260" alt="Manage Places Map and List" />
  &nbsp;&nbsp;
  <img src="screenshots/07-osm-outlines.png" width="260" alt="Edit Place Polygon with OpenStreetMap Outlines" />
</p>

- **Places Library:** Browse all your saved places on an interactive map and searchable list with custom icons, favorites, street addresses, and circular or polygon boundaries.
- **Custom Polygons & OpenStreetMap Outlines:** Draw your own place boundary, move vertices, or fetch real building footprints and park outlines directly from OpenStreetMap — no API key required — then pick a shape with a tap and simplify its vertex count.
- **Multi-Provider Place Search:** Look up venues across **Apple Maps**, **OpenStreetMap**, **Google Places**, **Foursquare**, **Mapbox**, **Yelp**, **HERE**, and **Gaode** in your preferred priority order, including Romanized search that matches non-Latin place names.
- **Duplicates & Overlaps:** Built-in place organizer to review nearby duplicates or overlapping boundaries side-by-side on a map and merge them cleanly while keeping visit history intact.

---

### 4. Custom Track Types & Activity Rules

<p align="center">
  <img src="screenshots/08-track-types.png" width="260" alt="Built-in and Custom Track Types" />
  &nbsp;&nbsp;
  <img src="screenshots/09-activity-rules.png" width="260" alt="Activity Splitting and Categorization Rules" />
</p>

- **Custom Track Types & Category Icons:** Personalize colors and SF Symbol/Emoji icons for built-in modes (Walking, Running, Cycling, Scooter, Motorcycle, Automotive, Train, Plane, Boat, plus Apple Health workouts) or create your own custom transport and activity types.
- **Customizable Activity Rules:** Fine-tune how raw movement gets split into separate segments and classified based on motion data, workouts, speed, distance, duration, steps, and elevation — with one-tap **Reset to Defaults** whenever you want a fresh start.

---

### 5. Sharing, PDF Reports & Privacy Anonymizer

<p align="center">
  <img src="screenshots/10-share-popover.png" width="260" alt="Share Timeline Popover with GPX, PDF, and Anonymize Options" />
</p>

- **GPX & PDF Reports:** Share a single day or any date range as individual GPX files, a single combined GPX file, or a clean **PDF Report** with fitted daily maps and timelines.
- **Share Places & Settings:** Export all saved places or just a selected place from Manage Places, and export or import your full app settings (track types, rules, icons, and optional API keys) as portable JSON.
- **One-Tap Anonymizer:** Before sharing any timeline, PDF, or place export, toggle **Anonymize data** to strip place and group names, shift timestamps to UTC, and offset all coordinates randomly so your real identity and locations stay private.

---

### 6. Backups, Arc Importer & Archive Tools

<p align="center">
  <img src="screenshots/11-backup-browser.png" width="260" alt="Side-by-Side Backup Browser" />
</p>

- **Time-Machine Backup Browser:** Automatic versioned backups are saved whenever you edit a day (locally and optionally to iCloud Drive). Open the Backup Browser to compare any snapshot side-by-side against your current timeline, see exact differences, and restore safely in one tap.
- **Arc App Backup Importer:** Bring over years of **Places** and **Timeline** history directly from Arc backups (via `Import/Arc` or the Files app) with a **Dry Run** preview and conservative choices for existing days (Skip, Merge non-overlapping, or Replace).
- **GPX & Places Import:** Drop existing `.gpx` files or `places.json` exports into the app folder to organize and import them automatically.
- **Historical Data Cleanup:** Optional archive scanner to spot and tidy up overlapping tracks, missing gaps, implausible speeds, or visits outside a place's radius across any date range.

---

### 7. Widgets & Smart Notifications

- **Home Screen & Lock Screen Widgets:** Glanceable widgets in inline, circular, rectangular, small, and medium sizes showing your current or last place, moving/stationary state, daily step count, and top 3 activities.
- **Optional Notifications:** Get gentle prompts to name unknown places you linger at, receive a daily recap of unclassified items, or enable a Dead Man's Switch alert if background recording ever pauses unexpectedly.

---

## File Layout & GPX Format

All your files live inside the app's `Documents` folder, visible anytime in the iOS **Files** app:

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
│   ├── Gpx/
│   ├── Places/
│   └── Settings/
└── Import/
    ├── Arc/
    └── Done/
```

Visits are stored as standard `<wpt>` waypoints and movements as `<trk>` tracks with clean `<extensions>` for place IDs, addresses, steps, motion activity, workouts, locked track types (`<UserConfirmed>`), and saved timeline groups (`<TimelineGroups>`). Any standard GPX viewer can open Life2Gpx files directly.

---

## Building from Source

### Requirements
- **iOS 17.2+**
- **Xcode 16+**
- **Dependencies** (resolved automatically via Swift Package Manager): [CoreGPX](https://github.com/vincentneo/CoreGPX), [SwiftTimeZoneLookup](https://github.com/patrick-zippenfenig/SwiftTimeZoneLookup), and [SymbolPicker](https://github.com/xnth97/SymbolPicker).

### Steps
1. Clone the repository and open `Life2Gpx.xcodeproj` in Xcode.
2. Select your Apple Developer signing team and update the App Group (`group.DeltaCygniLabs.Life2Gpx`) and iCloud container identifiers in both the **Life2Gpx** and **Lockscreen WidgetsExtension** targets.
3. Build and run (`⌘R`), or run the test suite (`⌘U`).
