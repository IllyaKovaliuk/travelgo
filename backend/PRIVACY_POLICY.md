# Nomad Privacy Policy

**Last updated:** December 7, 2026

This policy describes what Nomad ("the app", "we") collects, why, who else receives it, and how you control it. It is written to match what the app actually does.

## Using Nomad without an account

You can browse the feed, search, open routes and view maps without an account. As a guest we don't create an account or a user ID for you and we don't record analytics events. Your device still sends map and weather requests (see **Who else receives data**). An account is needed only for things that are yours: publishing, likes, saves, comments, follows, crews and trips, points and subscriptions.

## What we collect

**Account information.** When you create an account we collect your email address and a username and display name you choose. Sign-in is handled by our backend provider, Supabase; we never see or store your password. If you sign in with Google or Apple, that provider shares your name and email with us (Apple may give you a private relay address instead of your real email) for that purpose only.

**Location data.** Location is core to what Nomad does:
- **While recording a route**, we collect a live stream of GPS coordinates (latitude, longitude, altitude) to compute distance, elevation gain and the path you travelled. Recording keeps working while the phone is locked or the app is in the background, and only while a recording is active. The recorded path is stored as part of the route you choose to publish.
- **While navigating a route or using the map**, your live position is read to show it on the map and compute progress and hazard proximity. This is used on your device and is not stored.
- **Live location with your crew.** During a trip you can choose to share your live location with the members of that trip. While sharing is on, the app sends your current position (and, if available, altitude, accuracy, speed, heading and battery level) to our server, including while the phone is locked or the app is in the background. Only the latest position is kept, never a history, and it is visible only to the members of that trip. It is deleted when you stop sharing, when the sharing period you chose ends, when you leave the trip or when the trip ends. You can stop sharing at any time.
- **Trip alerts.** While you share live location on a trip, the app may create short alerts for your crew from your position, for example that you have stopped away from the plan, fallen behind or seem stuck. These are visible to the trip's members and are deleted with the trip.
- **When you report a trail hazard**, the report is stored with the coordinates where you are. To confirm or dispute someone else's hazard report, your device's position is checked against the hazard (within about 300 m) on our server; that position is used for the check and not kept.
- **If you use SOS**, your last known position is placed in the message prepared for your emergency contacts.
- **Passive visit detection is optional and off by default.** If you enable it in Settings, the app uses iOS's Visits API to log places you have stopped at to your private Journal. You can turn it off at any time.
- The recorded path of a route you publish is visible to whoever can see that route (public, followers-only or private, per your choice).

**Photos.** Photos you choose or take (route covers, route photos, hazard photos, crew and trip covers, your avatar) are uploaded and stored so they can be shown to you and, depending on the visibility you set, to other users. Camera access is requested only when you photograph a hazard.

**Hazard reports.** A hazard report (type, optional note and photo, location, time) and other users' confirmations or dismissals of it are visible to other users near that location. Reports expire automatically after 14 days.

**Crews and trips.** If you create or join a crew, we store the crew, its members and their roles, invites, trips (expeditions) with their dates, stops, routes and readiness checklists, and the polls and votes inside them. This is visible only to the members of that crew or trip.

**Emergency contacts.** If you add emergency contacts we store the name, phone number and/or email you enter for each. This is other people's contact information provided by you. It is used only to pre-fill the message SOS opens in your own Messages app, is visible only to your account, and we never contact those people ourselves.

**Content you create.** Routes, segments, requirements, points of interest, photos, comments, likes, saves, follows and routes you mark as completed are stored to power those features. Text you post is automatically checked against a list of offensive words before it is saved; the check runs on our server and nothing is kept from it.

**NomadPoints.** We keep a ledger of the points you earn (for example when others like or save your routes, or when you publish a route or report a hazard) and spend (badges or a few days of Pro), so your balance is accurate.

**Blocking and reports.** If you block a user, we store that choice so their content stays hidden from you. They are not notified. If you report content, we store the report to review it.

**Usage analytics.** For signed-in users we record a small set of in-app events tied to your account (for example that you signed up, published a route, created a crew or triggered SOS) to understand how the app is used and to fix problems. These are event names and timestamps, not content. They are not shared or sold. When you delete your account they are unlinked from you and kept only as anonymous counts.

**Purchases.** Subscriptions (Nomad Pro and Crews Pro) are processed entirely by Apple through StoreKit. We receive the transaction details Apple provides (product, purchase and expiry dates, trial status and a transaction ID) to unlock Pro on your account across your devices. We never receive your payment details.

**Device storage.** Routes you open are cached on your device, and you may download offline map regions. This stays on your device.

## Who else receives data

We don't run ads or use third-party advertising or tracking SDKs, and we don't sell your data. The services below process data only to provide the features named here:

- **Supabase** (database, authentication, file storage), hosted in the EU. Processes account data, routes, photos, hazard reports, crews and trips, live location, points and the other data described above.
- **Mapbox** provides the maps. To draw maps and download offline regions the app sends map requests that include the area being viewed, and Mapbox may receive limited device and usage telemetry under its own privacy policy.
- **Apple Weather (WeatherKit)** (weather forecasts). The Meteo feature and trip weather send a handful of coordinates along the route or trip you are viewing and no account information. To show ground elevation next to the forecast, the same coordinates are also sent to Mapbox.
- **Apple and Google**, if you choose Sign in with Apple or Google, and Apple for subscriptions.

## What we don't do

- We don't collect background location except during an active recording, while you share live location with a trip, or, if you turned it on, Passive visit detection.
- SOS does not dispatch any emergency service or notify anyone automatically. It opens a pre-filled message in your own Messages app that you choose to send.

## Retention and your controls

- **Route visibility**: public, followers-only or private, chosen per route.
- **Live location**: start and stop sharing at any time on the trip screen; only your latest position is kept and it is deleted when sharing ends.
- **Block users**: from their profile or a comment's menu; manage the list in Settings → Blocked users.
- **Passive visit detection**: toggle in Settings at any time.
- **Emergency contacts**: add or remove at any time in Settings.
- **Location and camera permissions**: controlled in iOS Settings → Nomad. Denying location disables recording, live navigation, live location sharing and SOS position sharing; the rest of the app still works.
- **Reporting content**: report a route, photo or comment; content with enough reports is hidden pending review and moderators can remove it.
- **Account deletion**: Settings → Delete account. This permanently removes your profile, routes, comments, likes, saves, follows, crews you own (or hands them to another member), trip data, live location, emergency contacts, points, referrals, badges, hazard reports and block list (analytics events are kept only as anonymous counts), and deletes the files you uploaded. It takes effect immediately and cannot be undone. An App Store subscription is not cancelled by deleting your account: cancel it in Settings → your name → Subscriptions. Anonymous backups at our provider may persist for a short period before being overwritten.

## Your rights (EU/UK and US)

You can ask us for a copy of your data, to correct it or to delete it, and you can object to or restrict how we process it. Most of this you can do yourself in the app; for anything else email us. We process your data to provide the service you asked for (contract) and, for analytics and safety features, on our legitimate interest in keeping the app working and safe. If you are in the EU or UK you can also complain to your local data protection authority. We don't sell or share personal information for cross-context behavioural advertising.

## Children

Nomad is not directed at children under 13 and we don't knowingly collect data from them.

## Changes to this policy

If what we collect changes in a material way, we will update this page and the "Last updated" date.

## Contact

Questions about this policy or a data request: **illyakovaliuk@gmail.com**
