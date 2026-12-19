# Changelog

## 0.4.0

Settings and safety.

- Automatic backups (#43): pick a folder in Files once. Aux saves a backup there when you open it, at most once an hour, and keeps the latest 10. Settings > Automatic Backups
- Episode pages (#44): tap any episode for its full show notes. Links work, and timestamps like 12:34 jump straight to that spot
- Per-show settings (#3, #4): from a show's ••• menu, give it its own speed and skip its intro and outro
- Custom skip lengths (#5): choose back and forward jumps from 5 to 90 seconds; the lock screen follows
- Smart resume (#8): rewinds 3 to 20 seconds when you come back after a pause, depending on how long you were gone
- Show sorting (#24): oldest first and hide played, from the episode list header or show settings
- Starred episodes (#14): star from any episode's menu or page; they collect under New > Starred
- Listening history (#20): New > History lists everything you've played, grouped by when
- Backups now include starred episodes and per-show settings. Older backups still restore
- Show notes for existing episodes fill in on first launch

## 0.3.0

- Import podcasts from an OPML file from Pocket Casts, Overcast, Apple Podcasts or any other app: Shows > + > Import OPML File, or Settings > Restore or Import
- Imports load six feeds at a time instead of one by one, and list any feeds that failed
- Messy OPML files with unescaped characters in their links still import
- Back Up Library in Settings saves shows, listening progress, played episodes, Up next and speed to a file
- Restore or Import works out whether you picked a backup or an OPML file. A restore keeps whichever progress is newer, so it won't undo listening done since the backup
- Export Subscriptions (OPML) moved to an Other Apps section

## 0.2.0

The first full build of Aux.

- Shows tab opens on your subscriptions, with a Pick up where you left off card and new-episode counts
- Show pages with a Latest button, Follow toggle, description and every episode newest first
- New tab with New, Unplayed, Downloaded and Up next filters, grouped by Today, This Week and Earlier
- Browse the store: a featured show, Top Shows and 19 categories, using Apple's free charts
- Search in the tab bar; paste an RSS link there or with the + button to add any feed
- Now Playing with artwork-tinted background, chapters, speed, sleep timer, transcripts, AirPlay and volume
- Mini player above the tab bar on every screen
- Resume position per episode, Up next queue, downloads for offline listening
- OPML export and import in Settings
- New episodes load when you open the app (at most every 15 minutes) or when you pull to refresh

## 0.1.0

Background audio test. One screen that loads an RSS feed, plays an episode, and checks whether audio survives locking the phone and switching apps inside LiveContainer.

- Plays any RSS episode with back 15, forward 30, scrubbing and speed (1×, 1.2×, 1.5×, 2×)
- Lock screen and Control Center player with artwork, skip buttons and scrubbing
- Measures how much audio played while you were away and shows a pass or fail
- Checklist for lock screen controls, an event log, and a Copy report button
