# Nomad Terminal — Crews + Expeditions + Live Map: design handoff

Source of truth: the HTML mockups in `screens/` (390×844 phone). Open any file in a browser to view it
(each needs no build; ignore the `support.js` line and `{{…}}`/`<x-dc>` wrappers — they are canvas tooling).
Implement in **SwiftUI**, dark theme first. Copy, spacing and states should match the mockups.

## Tokens (exact)

```swift
enum NT {
  // Surfaces
  static let ground    = Color(hex: 0x0A0A0A)
  static let card      = Color(hex: 0x1A1A1A)
  static let elevated  = Color(hex: 0x262626) // sheets, modals, lifted rows
  static let shadow    = Color(hex: 0x050505)
  static let hairline  = Color(hex: 0x2E2E2E)
  // Text
  static let milk      = Color(hex: 0xF5F5F5)
  static let secondary = Color(hex: 0x8C8C8C) // use for ALL small secondary text (5.9:1)
  static let muted     = Color(hex: 0xF5F5F5).opacity(0.38) // decoration / large only
  // Accent — pointer, never a fill
  static let accent        = Color(hex: 0xE8743B)
  static let accentPressed = Color(hex: 0xC2551F)
  static let onAccent      = Color(hex: 0x231007) // text on accent, NOT white
  // Status (same in both themes)
  static let success = Color(hex: 0x16D97A) // foot / live
  static let water   = Color(hex: 0x0AAEFF) // kayak / road
  static let climb   = Color(hex: 0xA855F7) // extreme
  static let warn    = Color(hex: 0xFFB020) // moderate / POI / stale location
  static let danger  = Color(hex: 0xFF3B30) // hard / SOS / destructive
}
// Light (milk) theme = inversion: ground #FFFFFF, card #F5F5F5, text #0A0A0A; accent + status unchanged.
```

Type: headings = SF (`.system(design: .default)`, semibold/bold/heavy, tracking ≈ -2.5%);
body = Public Sans (Light/Regular/Medium/SemiBold); numbers, codes, coordinates, labels = IBM Plex Mono, UPPERCASE.

Shape: card radius 18, 1pt hairline border. Sheets radius 28–32 on `elevated`.
Primary button: capsule, accent, onAccent text, shadow accent @ .55, blur 18, y 10; pressed → accentPressed, scale .98, shadow collapses.
Secondary: capsule milk, #0A0A0A text. Segments: track `card` + hairline; active = milk capsule, dark text; inactive = secondary text.
Logo: compass rhombus, left half milk, right half accent.
Touch targets ≥ 44pt; every icon-only button has an accessibility label.

## Screens (file → purpose)

CREWS
- `Main` — Crews list: header + "+", crew cards (topo-contour cover, PRIVATE chip, avatar stack, next trip w/ date tile), tab bar.
- `CrewsEmpty` — empty state, CTA "Create crew", link "Join a crew".
- `CreateCrew` — name (32 max) + cover presets / photo; Create shown PRESSED.
- `CrewDetail` — cover header, PRIVATE, avatars → members, segment Upcoming/Past, expedition cards, bottom bar "New expedition" + "Invite".
- `CrewPast` — Past tab selected, empty.
- `CrewMenu` — "…" sheet: copy code, mute, members, **Report crew**, **Leave crew**.
- `MemberActions` — member sheet: view profile, **Report**, **Block** + explanation (App Review 1.2).
- `InviteSheet` — code in cells (WKND-7Q4X), Copy, Share (ShareLink), expiry 24h / 7d / Never, warning, Reset code.
- `JoinCrew` — preview by code (viral moment): inviter, crew name, stats, avatars, next trip, "Join".
- `JoinMember` — same, already a member → "Open crew".

EXPEDITIONS
- `Itinerary` — header (crew, dates, km, ↑, offline), tabs Overview / **Itinerary** / Members; days (DAY N) with route rows (type icon, name, km/↑/time, difficulty chip) and stop rows (accommodation/food/activity/poi); drag handles; shows a row mid-drag + drop slot; "Start Day 1" record CTA.
- `ItineraryEmpty` — days pre-created from dates, Day 1 empty card with Route/Stop.
- `CreateExpedition` — name, type (road trip/hiking/camping/city/ski), dates, optional cover.
- `AddRoute` — search, filters, multi-select list; route already in trip disabled; "Add 2 routes to Day 2".
- `AddStop` — type, name, note (280), insert position; map location = "SOON".
- `Members` — roster with roles OWNER / ORGANIZER / MEMBER, invited (Nudge), "…" → MemberActions.

LIVE MAP
- `LiveMap` — map with member pins, REC timer, SOS, map controls, sheet "Crew on map" (distance + bearing + freshness), "Set regroup point", stop sharing.
- `LiveMember` — member lost signal: last fix coords, altitude, bearing, battery, "Navigate to last fix", "Ping".
- `LiveConsent` — opt-in: only people going see you; until trip ends / only while recording; low-power mode.

Location freshness (must implement): LIVE = green solid ring; stale (> 2 min) = amber dashed ring + "N MIN" + last track;
offline (> 60 min) = grey. Never render a stale fix as live. Queue fixes offline, upload on reconnect.

ADAPTIVE (later) — `CrewWide`: sidebar 280 + content column maxWidth 880. Not 3-pane.
`Foundations` — token sheet.

## Data model hints
Crew(id, name, cover, inviteCode, codeExpiry, members[Membership(role)])
Expedition(id, crewId, name, type, startDate, endDate, cover, days[Day(items[ItineraryItem])])
ItineraryItem = .route(routeId) | .stop(kind: accommodation|food|activity|poi, name, note, coordinate?) with sortIndex
LocationShare(expeditionId, userId, until, lowPower, lastFix(coord, alt, accuracy, battery, timestamp))
Moderation: Report(targetType: crew|user|content, reason), Block(userId).

DECISIONS (polls)
- `PollWhere` — crew poll "where next": options with cover, votes bar (leader = milk, others grey), voter avatars, your vote = accent ring + check; "Suggest another place"; bottom: who hasn't voted + Nudge + "Plan winner" (opens New expedition prefilled).
- `PollRoute` — poll card embedded in an itinerary day (elevated #262626): "How do we get down?" two route options with Vote; next item dimmed until decided.
- `CreatePoll` — type Where / Route / When / Other, question, 2–6 options (reorder/remove), deadline, "Anyone can add options", "Close when everyone voted".
Rules: any member can create a poll and add options; one vote each, changeable until close; organizer can close early and breaks ties; winner auto-applies (route → inserted into the day).
Model: Poll(id, scope: crew|expedition(dayId), kind, question, options[PollOption(payload: place|routeId|dateRange|text, addedBy)], closesAt, allowMemberOptions, closeWhenAllVoted, status) + Vote(pollId, userId, optionId) unique (pollId,userId).

TRIP DAY — START + CONVOY
- `CrewTripDay` — Crew detail on trip day: accent-outlined "Starts today" card with ready count + "Start expedition".
- `StartLobby` — ready check before start: first leg Convoy / On foot, drive summary (cars, km, ETA), per-member readiness (offline maps, GPS, battery), "Start expedition" → push to all, live map on, recording starts.
- `ConvoyMap` — road map, cars as numbered pins in convoy order, your driven track in accent, alert banner "Car 2 stopped · 4 min · 8.4 km behind" with "Turn back · 11 min" + "Call", convoy sheet (order, speed, gap, next planned stop).
- `ConvoyStatus` — the stopped driver's view: one-tap reason (Flat tire / Fuel / Short break / Lost the convoy), red "Need help", ETA back on road, "Car 1 should: keep going / wait at fuel stop", "Send to convoy".
Rules: Expedition.status = planned → live → finished; start sets live for everyone. Convoy: car = group of members sharing one device as driver; order by distance along route polyline.
Auto-stop: speed < 5 km/h for ≥ 2 min and > 300 m from any planned itinerary stop → ConvoyEvent(stopped) → banner + push to other cars; stopped driver is prompted for status. "Need help" = high-priority push + turn-back route.
Model: Car(id, expeditionId, driverId, passengerIds), ConvoyEvent(carId, kind: stopped|resumed|status, status?, etaMin?, askOthers: keepGoing|wait, at, coord).

CREW AWARENESS — THE CORE (read this first when building live features)
One awareness engine, three views of the same data:
- Road (`ConvoyMap`): order along route, speed, gap km/min, unplanned stops.
- Trail (`LiveMap`): pins + freshness, distance + bearing, lost signal → last fix.
- Ascent (`AscentProfile`): crew placed on the elevation profile of the current route — vertical gap, pace drop, turnaround time vs weather. Bottom switch Map / Profile / List.
`CrewAlerts`: per-expedition rules with thresholds per mode (Road / Trail / Ascent) + Lead and Sweep roles.
Events (same everywhere): stopped_off_plan, falling_behind (distance from lead along route), group_spread, off_route, low_battery, no_signal, turnaround.
Default thresholds: Road stop 2 min / behind 5 km; Trail stop 5 min / behind 300 m / spread 1 km / off route 100 m; Ascent vertical gap 150 m / pace drop 40%. Battery < 20%, no signal 30 min.
Compute on device from received fixes (works when the server is unreachable for some members); server fans out pushes.
Model: AlertRule(expeditionId, kind, mode, threshold, enabled), CrewRole(expeditionId, userId, role: lead|sweep), AwarenessEvent(expeditionId, userId, kind, value, at, coord).
