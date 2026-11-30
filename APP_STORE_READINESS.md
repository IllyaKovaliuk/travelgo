# App Store readiness — manual checklist

Run `./scripts/appstore_check.sh` before every submission; it catches what can be
grepped. This list is what it **can't** catch — people, devices and the field.
Tick every box for the build you're about to submit.

## Reviewer's first minutes
- [ ] Nav map without GPS shows the track / region, not a black screen (the reviewer tests without GPS)
- [ ] App Review Notes: test account + a **working** invite code into a ready crew with a trip + 2–3 lines of walkthrough (otherwise the reviewer never sees the private feature → reject)

## Account & privacy
- [ ] Account deletion done **live** on a test account that owns a crew: the crew was handed over, the `auth.users` row is gone, the app didn't crash
- [ ] Privacy Labels in App Store Connect = precise location + user content + identifiers
- [ ] EULA with zero tolerance for objectionable content + 24 h response to reports, linked from inside the app

## Devices
- [ ] iPad Air 11": crews, a trip, join, and the Pro paywall (Restore + EULA + Privacy reachable and scrollable)

## Field
- [ ] Safety field test: offline with zero signal, SOS, track recording

## Polish
- [ ] `accessibilityLabel` on icon-only tabs and Settings; localization complete
