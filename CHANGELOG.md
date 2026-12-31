# Changelog

## 0.14.0

A second bug pass, and a full check of moving your library to a new install, ahead of 1.0.

Playback

- Pausing in the last 20 seconds of an episode keeps your place. It used to mark the episode played and start over when you pressed play. Moving on to something else in those last seconds still counts as finishing it
- A stream that died no longer gets opened twice when you press play while Aux is already retrying
- The "Skipped an ad" note stays up its full ten seconds when two ads are skipped close together

Stats

- Your 2026 Recap stays available through January. It would have disappeared at midnight on New Year's Eve
- The Week chart shows seven days. Tuesday and Thursday were sharing a bar, and so were Saturday and Sunday. The Year chart had the same problem with months

Backups

- Backups now carry your own show artwork and book covers, stretches you marked Not an Ad, quotes in audiobooks, playlist details and which episodes were downloaded
- Episodes a show has since dropped from its feed come back too, with your progress, stars and place in Up Next
- A show whose feed is down during a restore is kept with your progress, and tried again later
- Podcast downloads come down again after a restore, following your Wi-Fi setting
- Backing up happens in the background, so a slow iCloud Drive can't freeze the app
- Tested by moving a 60-show, 7,200-episode library to a fresh install

Ads and transcripts

- Ads in the last few minutes of an episode are found when inserted ads have made it longer than the feed says
- A "page not found" from a show's server is no longer shown as its transcript
- Search shows every match in transcripts that have no times

Everything else

- For You keeps its picks when you open it with no connection
- A failed search no longer leaves the last search's results on screen
- Archiving an episode stops its download if one is running, and undoing an archive puts everything back
- Some symbols in show notes could change between launches, which made every episode look edited
- A listening goal whose date has passed says so
- A bookmark made the moment an episode opens still gets its words
- Icons in Settings always match your accent color
- The player's speed button isn't cut off at very large text sizes
- Photos picked as show artwork take up far less space
- Diagnostics no longer reports iOS putting the app to sleep as a freeze, and keeps the reason for a crash
- Behind the scenes: the player is split into focused files, and new tests tap through the app on every change

## 0.13.0

Speeds, quotes and better downloads.

- Finer speeds (#71): 0.5× to 3× in steps of 0.1, from a new speed sheet in the player with a slider, presets and a switch to keep a speed for just this show or book
- Select episodes (#72): tick as many as you like on a show page, in New or in a playlist, then mark them played, queue, download, archive, star or add them to a playlist in one go. Long-press an episode and choose Select, or use the checklist button. Select Everything Above and Below are under More
- Smart bookmarks (#73): a bookmark now saves the words being said, from the transcript. Add the line before or after, or edit it. Bookmarks in episodes without a transcript get their words when one is made
- Quote tool (#74): in a transcript, tap Quote, then the first and last line you want. Copy it with the speaker, show, episode, time and date, share it, bookmark it, or play it back to check it. You can also search inside a transcript, and episode pages open transcripts without playing the episode
- Transcripts follow along sentence by sentence
- Chapter artwork (#75): shows a chapter's own picture in the player and on the lock screen. Turn it off in Settings > Playback
- Not an Ad (#76): tap it on the note after an automatic skip to go back, or while an ad is marked. Aux leaves that stretch alone from then on
- Up Next (#77): shows can add new episodes to Up Next by themselves, at the top or bottom (Show Settings). Up Next shows how long it all runs at your speed
- Downloads (#78): three at a time, picking up where they stopped when the connection drops, with a few more tries before giving up. Unfinished ones start again when you reopen Aux. Downloaded shows what's in progress, and failed downloads can be tried again
- Visual polish (#79), from pictures of every screen in every theme:
  - The mini player is readable over dark artwork in light themes, and so is the clock over the player
  - Following fits on its button, Jump Back In stays on one line, and audiobook covers line up
  - The filter buttons in New run to the edge of the screen and keep the chosen one in view
  - Buttons that share a row stop growing at very large text sizes instead of cutting off their labels

## 0.12.0

A bug pass over the whole app, now with automatic tests behind it.

Playback

- End of Chapter in the sleep timer now stops at the end of the chapter. It used to run on, with the volume stuck near 5%
- A call or other interruption no longer starts playback afterwards if you had paused before it
- A stream that drops is picked up again from the same spot, with a few tries before Aux gives up. The player says Reconnecting while it does
- The scrubber no longer jumps back for a moment after you move it
- An episode with no playable audio says so, instead of the last one carrying on under its name
- A download whose file has gone missing plays from the web
- A sleep timer that ran out while you were paused no longer stops playback when you press play

Ads

- Mark Ads and Skip on Tap now do different things: Mark Ads only shows them, Skip on Tap adds the button
- When a show's own transcript doesn't line up with the audio (ads added later), Aux no longer uses its times to skip

Library

- Undo shows over the player and Up Next, not hidden behind them
- Removed downloads stay removed, instead of coming back at the next refresh. The same goes for episodes you take out of the archive
- Starred, bookmarked and playlisted episodes from shows you don't follow are kept
- Covers you set yourself keep showing if the app's folder moves, as it can after an update
- Refreshing: one slow feed no longer holds up the rest, Aux doesn't refresh twice at launch, and big feeds are worked out in the background
- Release dates can't get mixed up between feeds loading at the same time
- A feed that arrives cut off no longer loses the episodes that did load

Backups

- Backups now include listening stats, settings, stars, skipped chapters, and audiobook places and notes. Book places wait until you import the book again

## 0.11.0

Diagnostics, speed, undo, more shows, smarter ad matching.

- Diagnostics (#64): Settings > Diagnostics keeps Aux's own log, since a sideloaded app sends no crash reports. It records failed refreshes and downloads, streams that stall or error, transcription failures, moments the screen froze (with what you'd just done), and crashes (picked up on the next launch). Share it in one tap; it never leaves the phone otherwise
- Faster with a big library (#65):
  - Artwork is decoded straight to the size it's shown at. Podcast art is often 3000 pixels square (36 MB in memory each); lists and grids now use a small copy, and the memory used for artwork is capped, so a long scroll can't push iOS to stop playback in the background
  - Show badges no longer load every episode of every show; counts come from one background query
  - Refreshing checks eight feeds at a time instead of all at once, skips feeds that haven't changed since last time, and lets the screen breathe between big ones
  - Archiving and download cleanup run at most every 20 minutes when you come back to the app (and after each refresh), instead of every time
  - New and Unplayed show the latest 400 episodes
- Undo (#67): a bar with Undo appears after Mark as Played, Mark All as Played, removing a download, archiving, removing from Up Next, clearing Up Next and unfollowing. A removed download is only deleted once the bar goes away
- Podcast Index (#69): add a free key in Settings > Podcast Index, and Search shows extra results from that open directory, listing only the shows Apple's directory doesn't have
- Repeated ads (#70): Aux takes a sound print of downloaded episodes and marks stretches that turn up in other episodes or other shows, which catches ads the host's ad server drops in even when they never say a code. Theme music and intros that sit in the same spot every episode are left alone. Settings > Playback > Ads > Match Repeated Ads
- Ad times now stay tied to the exact copy of the audio they came from. Shows that insert ads on the fly can serve different ads in each download, so a transcript made from one copy is no longer used to skip around in another. When Aux has to fetch an episode to transcribe it, it keeps that copy as the download so the times line up

## 0.10.0

Audiobooks.

- Chapter progress (#51): Now Playing shows "Chapter 7 of 32" for books, and the scrubber can cover just the current chapter, with time left in the chapter (tap Chapter or Book above it to switch). The book page shows where you are too
- Find Book Details (#52): search Apple's audiobook catalog from a book's menu to fill in the cover, title, author, narrator and description. Choose to replace everything or only fill what's missing
- Series (#53): books pick up a series from their title ("The Expanse, Book 2", "Dune #2", "(Mistborn, Book 1)") or you set it in Edit Details. The book page lists the rest of the series, and when a book ends Aux offers the next unfinished one, in Now Playing, the Audiobooks tab and the book page
- Shelves (#54): Listening, Not Started and Finished, plus sorting by recently played, title, author (by surname) or series, with series grouped together
- Book speed (#55): books keep their own default speed, apart from podcasts. Settings > Audiobooks. A book can still have its own
- The sleep timer offers End of Chapter first while a book plays, and "End of book" instead of "End of episode"
- Longer rewind (#56): after a break, books back up further than podcasts (up to a minute after a day away). Smart Resume now also remembers how long you've been away after the app is closed
- Quotes and notes (#57): add or edit a note on any bookmark, and export a book's notes as text, in order, with chapter names
- Finish-by goals (#58): set a date and the book page shows how much to listen each day, and how much you've done today
- Fixed the book page redrawing twice a second while its book played, the same slowdown Now Playing had
- Books no longer get ad handling

## 0.9.1

Fixes.

- Play and pause respond right away. The button changes the moment you tap it instead of waiting for the player to report back, and pausing no longer writes to the database on the spot (it saves a couple of seconds later)
- Fixed the play/pause button flickering. Two causes: a late status update could flip it back, and the whole row of controls bounced on every tap
- Fixed a rare case where pausing during a trimmed silence could restart playback a moment later
- Fixed stutter in Now Playing: the whole screen was redrawing twice a second to keep the chapter name current, and the artwork's shadow was being redrawn on every frame of the pause animation. The mini player had the same twice-a-second redraw
- Playing no longer reactivates the audio session every time, which was a slow call on each tap
- If an episode can't start (a broken stream, say), the button goes back to Play instead of sitting on Pause
- Better ad finding: each read is traced back from its web address or code to where the brand is first named, so a read whose only giveaway is "mintmobile.com/burr" at the end is caught in full. Back-to-back reads are joined into one break. Transcripts you already have are checked again the next time you play them
- Transcribing the episode you're playing (when it isn't downloaded) now waits for Wi-Fi, and tapping Transcribe twice no longer queues it twice

## 0.9.0

Transcripts, ads and stats.

- On-device transcripts (#46): any episode without a transcript can be transcribed on your iPhone, from the Transcript button or the episode's menu. Aux uses iOS 26's speech model; nothing leaves the phone. Shows that ship their own transcript still use theirs
- Transcribe automatically: unplayed downloads get transcribed in the background while Aux is open or playing (Settings > Playback > Transcripts). By default only for shows that mark or skip ads; it can do every download, only while charging, or nothing. It pauses in Low Power Mode
- Search what was said (#47): the Search tab now looks inside every saved transcript. Tap a line to play from that moment
- Generated chapters (#12): episodes with no chapters get them from the transcript, split where the subject changes and named from what's discussed
- Ad handling (#50): ad reads are found from ad-labeled chapters and from transcript cues (promo codes, "brought to you by", sponsor sites). Each show can Keep Ads, Mark them on the scrubber, Skip on Tap (a Skip Ad button in Now Playing and the mini player) or Skip Automatically. The app default is Skip on Tap; 0.7's Skip Ad Chapters switch carries over as Skip Automatically
- Listening Stats (#41): Settings > Listening Stats shows time listened by week, month, year or all time, top shows, episodes finished, time saved by speed, Trim Silence and skipped ads, and when in the day you listen
- Year in review (#42): a full-screen recap of your year with your top show, top five, biggest month and time saved, plus a card to share
- Listening from before this update is estimated from the episodes you'd finished
- Backups now include each show's ad setting

## 0.8.1

- Fixed the pause when opening Browse. For You was reading your whole library on the main thread every time; that now happens in the background, and at most every couple of minutes. Show pages load More Like This the same way

## 0.8.0

For You.

- For You (#45): a row at the top of Browse, built from the shows you follow and like, how much of each you actually finish, and what you've listened to lately. Shows you've disliked pull similar picks down. Each pick says why it's there: "Because you listen to…", "More from…", "Features…" for a guest who keeps turning up in your shows, or "Popular in…"
- Recommended by Your Shows: many feeds list the shows their hosts recommend (a podroll). Aux now reads those, and they get their own row
- Episodes for You: recent episodes from shows you don't follow, picked to sound like what you finish. Play one straight from Browse
- More Like This on every show page: its podroll, other shows by the same people, and similar shows in its category
- Long-press any pick to Follow it or mark it Not Interested. Pull down on Browse to rebuild For You
- Settings > For You turns the episode row and More Like This on or off, and resets hidden shows
- All of it is worked out on the phone. The first launch rereads your feeds once to pick up podrolls

## 0.7.0

Better sound.

- Trim Silence (#1): Mild, Medium or Maximum. Aux speeds through pauses as they come, on streams and downloads alike, and keeps a running total of time saved. "Trimming pause" shows on the artwork while it works
- Volume Boost (#2): lifts quiet voices and holds back loud ones, without clipping
- Effects per show: give any show its own trim and boost in Show Settings, or change them on the spot from Now Playing's ••• menu (or add an Effects button to the player)
- Skip chapters (#7): in the chapter list, tap a chapter's circle to skip it. Settings > Playback can also skip chapters a show labels as an ad, sponsor or promo
- Sleep timer extras (#6): end of chapter, a 30-second fade out, and shake to add five minutes
- Headphone buttons (#9): choose what double and triple presses do: skip, next or previous chapter, next in Up Next, or restart
- Autoplay (#10): when Up Next runs out, play the same show's next episode, the newest unplayed episode, or stop
- Video podcasts (#11): video plays in Now Playing with a full-screen view, and switches to audio when you lock the phone or leave Aux
- Settings has a new Playback page with all of the above plus skip lengths and Smart Resume

## 0.6.0

Library.

- Playlists (#15, #16): make one with the + chip in the New tab. Smart playlists fill themselves from rules (shows, unplayed or in progress, downloaded, starred, how recent, length, order, limit). Manual playlists take episodes from any episode's Add to Playlist menu and can be reordered
- Play All and smart Shuffle (#25) on every playlist. Shuffle skips played episodes and plays each once
- Archive (#17): archive any episode from its menu or a swipe. Settings > Library sets when played and unplayed episodes archive on their own; each show can set its own rules and keep only its latest few. Starred, queued and half-played episodes are never archived
- Auto-download (#18): turn it on per show in Show Settings. Choose how many of the newest episodes, Wi-Fi only, and whether to download Up Next
- Download cleanup (#19): delete played downloads after a set time, and cap total storage
- Bookmarks (#21): save a moment with a note from Now Playing (••• menu, or add a Bookmark button). They show on the episode or book page and under New > Bookmarks
- Library search (#23): the Search tab now finds episodes in your library by title or show notes
- Archive and Bookmark are new swipe action and player button options
- Backups now include playlists, bookmarks, archived episodes and each show's download and archive settings

## 0.5.1

- Like and dislike shows: thumbs up and down on every show page and in a show's long-press menu. Following a show likes it; unfollowing removes the like without turning it into a dislike. Shows you've followed already count as liked. Ratings are saved in backups and will feed For You
- Category tiles on Browse now show artwork from each category's top shows, refreshed daily
- Audiobooks tab: add books from Files as one file, a folder, or several files that make up one book. MP3, M4B, M4A, AAC, FLAC, WAV and AIFF work; copy-protected books from Audible, Apple Books or library apps get a clear message instead. Books split into several files play as one book with a chapter per file. M4B chapters show up too
- Book pages with cover, author, progress, chapters, and Book Settings for speed and look
- Hide or move the Audiobooks tab in Settings > Appearance > Tabs

## 0.5.0

Make it yours. Everything lives in Settings > Appearance.

- Themes (#26): Dark, True Black, Light, Indigo, Forest, Ocean, Rose and Sand. Every screen follows the theme
- Accent color (#27): the theme's own, any color you pick, or Match Artwork, which takes it from whatever is playing
- Now Playing backgrounds (#28): artwork tint, blurred artwork, an animated gradient from the artwork's colors, or black
- Shows layout (#29): large grid, small grid or list, sorted by latest episode, name, date followed or your own order. The button left of + on Shows switches these on the spot
- Badges (#30): new episodes, unplayed this month, a dot, or nothing
- Player buttons (#31): pick up to five buttons under the player and their order. New options: chapters, star and share
- Swipe actions (#32): choose what swiping right and left does on episodes. Show pages now support swiping too
- List density (#33): compact, standard or roomy, and descriptions on or off
- Font (#34): default, rounded or serif across the app
- Per-show look (#36): your own name, artwork and header color for any show, from its Show Settings
- App icons (#37): five icons. LiveContainer may not allow switching, so this one is a test
- Tabs (#35): reorder or hide Shows, New and Browse, and choose which one Aux opens on
- Mini player (#38): skip button, progress line, and show name or current chapter on the second line
- Backups now include custom show names, colors and your show order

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
