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
