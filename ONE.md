# Aux 1.0

This branch adds everything that needs a paid Apple Developer account: CarPlay, widgets, Live Activities, Siri, iCloud sync, notifications, background downloads and an Apple Watch app.

**Don't merge it into `main` yet.** A push to `main` makes a release, and this version can't run in LiveContainer.

## When the account is ready

1. **Ask Apple for CarPlay first.** It's a separate request (developer.apple.com/contact/carplay, category Audio) and a person reviews it. Until it's approved, take `com.apple.developer.carplay-audio` out of `project.yml` or the app won't sign. Everything else works without it.
2. In Certificates, Identifiers & Profiles, register these:

   | Identifier | Capabilities |
   |---|---|
   | `com.auxpod.app` | App Groups, iCloud (CloudKit), Push Notifications, Siri, CarPlay Audio |
   | `com.auxpod.app.widgets` | App Groups |
   | `com.auxpod.app.watchkitapp` | App Groups |
   | `com.auxpod.app.watchkitapp.widgets` | App Groups |

   Also the app group `group.com.auxpod.app` and the iCloud container `iCloud.com.auxpod.app`.
   If any name is taken, change it in `project.yml`, `Shared/AuxShared.swift` and `App/CloudSync.swift`.
3. Put the team ID in `DEVELOPMENT_TEAM` in `project.yml`, and switch `CODE_SIGN_STYLE` to `Automatic`.
4. Set up signing in the release workflow (an App Store Connect API key in the repo's secrets), then TestFlight.
5. Run it once from a development build with iCloud Sync on, then deploy the CloudKit schema to Production in the CloudKit Console. TestFlight builds use Production and can't create record types themselves.

## Moving from LiveContainer

1. In the old Aux: Settings > Back Up Library, and save the file to iCloud Drive.
2. In the new one: Settings > Restore or Import.
3. Add audiobooks again from Files. They pick up where they left off.
4. Turn on iCloud Sync only after the restore has finished.

## Not tested yet, because it needs real hardware or an account

- iCloud between two real devices. The merging is tested with two pretend ones.
- Siri by voice.
- Copying episodes to a watch, and playing them there.
- Background refresh and background downloads. iOS decides when they run.
- CarPlay in a car. It's checked in Apple's CarPlay simulator.

## Checks

- Push to `one-wip` for a quick build.
- Push to `one-shots` for pictures of the widgets, the watch and CarPlay (they land on `shots-one-extras`).
- Push to `one` for every test and screen.
