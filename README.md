# Super Music App

Open-source, offline-capable, ad-free music player for Windows and iPhone. No account needed.

## Run

```
flutter pub get
flutter run -d windows
```

On Windows, turn on Developer Mode first (`start ms-settings:developers`): Flutter needs it to link plugins.

## Layout

| Folder | Contents |
| --- | --- |
| `lib/core` | Models, SQLite storage, app state |
| `lib/audio` | Player, OS media controls, equalizer |
| `lib/providers` | `MusicProvider` interface, registry, local files, SoundCloud, Audius, Piped/Invidious |
| `lib/lyrics` | Lyrics from LRCLIB, then NetEase Cloud Music (its website's unofficial API), then lyrics.ovh; parsers |
| `lib/theme`, `themes/` | Theme engine and built-in themes |
| `lib/ui` | Adaptive shell and pages |
| `packages/just_audio_media_kit` | Vendored audio bridge with a small equalizer patch |

## Online sources

Switch each one on or off in Settings. Songs are searched and matched in this order, after your own files.

Studio versions win: a match from YouTube Music or a verified artist's upload is taken before anybody else's upload,
which is only used if it has the album's length. Remixes, mashups, slowed, sped up, covers, karaoke, podcasts and
speeches are left out unless you ask for them by name. Clips are never played: iTunes and Deezer only give covers and
artist pictures, and a stream under a minute is refused for a song over a minute and a half.

To check that songs really resolve to their full length, ask the real services:
`flutter test test/live_playback_test.dart --dart-define=LIVE=true`.

| Source | Needs | Notes |
| --- | --- | --- |
| SoundCloud | Nothing | Uses the website's own API, which its terms do not allow and which can change. Many official releases are previews or encrypted there and are left out |
| Audius | Nothing | Music uploaded by its artists |
| YouTube Music | Nothing, or your own Piped / Invidious server | Searches YouTube Music's songs through its website's own API, which can change. The sound comes from volunteer servers, many of which refuse. YouTube's terms do not allow it |

Songs you play or download are kept for offline use, up to the limit in Settings (2 GB at first).
Past it, the least recently played are removed.

**YouTube's own player.** If the volunteer servers refuse and no other source has the song, the Windows app and the web
version show the video in YouTube's own player, which may show ads. The Windows app uses Edge's WebView2 for it, which
Windows comes with. YouTube does not allow playing in the background, so the video pauses while the window is minimized,
and a queue that reaches such a song then goes on to the next one. The volume slider and the equalizer do not reach the
video; it has its own volume button.

**Leaving YouTube.** If you switch YouTube Music off, songs saved from it are moved to SoundCloud or Audius when the app
starts, if one of them has the same recording at the album's length. The rest keep playing from YouTube; Settings has
a button to look for them again.

**Covers** come from Deezer's and Apple's public catalogues, which get the title and artist of the songs on screen.
Pictures of SoundCloud uploaders are never shown.

**Artist pages.** Click an artist's name anywhere for their photo, top tracks, albums and **Play Artist Mix**. They come
from Deezer; for an artist it does not know, the page lists what the sources have.

**Now Playing** scrolls from the player to the lyrics, the artist, the credits and more songs by the artist. The audience
number, the biography and the writers and producers come from YouTube Music's pages, for the songs that it lists. Artists
you follow are kept on that device only.

**Data Saver** (Settings) picks light streams, 96 kbps AAC on SoundCloud and up to about 128 kbps on YouTube.
It loads only the next song ahead and never fetches a song twice; a song you pick by hand is not saved.

## Identify a song

The soundwave button in the search field, or **What song is this?** on Home, listens for up to 12 seconds. It sends the
recording, a small 16 kHz WAV file, to `api/recognize.js` after 1.5, 3, 5.5, 8 and 12 seconds and stops at the first match.

Without keys, that function asks Shazam, and [AudD](https://audd.io)'s trial at the end:

- Shazam's address is not a public service. It needs about 2.5 seconds of sound, refuses many requests in a short time,
  and may stop working one day.
- AudD's trial allows about 10 songs a day.

For services of your own, set these in Vercel (Settings, Environment Variables) and deploy again. They are asked first,
each time, so one song can count as up to five requests on your plan:

- [ACRCloud](https://www.acrcloud.com): `ACRCLOUD_HOST` (such as `identify-eu-west-1.acrcloud.com`),
  `ACRCLOUD_ACCESS_KEY` and `ACRCLOUD_ACCESS_SECRET` of an Audio & Video Recognition project.
- AudD: `AUDD_TOKEN`.

On the web version and Windows, **Identify from Video / Audio** takes a file instead of the microphone, such as a video from the Photos
of an iPhone. The app reads its sound and sends only 6 seconds: the loudest, and if that is not known, the middle. If
a browser cannot read it, a file of up to 4 MB is sent whole.

Chrome and Edge also turn what they hear into text with their maker's service. If the sound matches nothing, the app
shows songs with those words. Safari and the Windows app cannot do this; type some of the lyrics instead. The Windows app
and the iPhone app use the function on the web version's server. Its address is in `lib/providers/recognizer.dart`.

"Recently found" is part of cloud sync.

## Import a playlist

Playlists tab, **Import playlist**: paste the link of a public playlist or album from Spotify, YouTube (Music) or
Apple Music (no login), or pick an Exportify CSV, a Spotify data export (JSON) or an M3U. Each song is matched by title, artist and length
on the sources you have switched on.

Many YouTube playlists hold music videos, which can be longer than the song. The import looks up the length of the
official release first, so that it finds the studio recording.

A Spotify playlist comes in full, however long it is. `api/proxy.js` reads it the way Spotify's own web player does for
visitors without an account, so it can stop working when Spotify changes that; a file still works then. The Windows app
asks the web version's server too (`webServer` in `lib/providers/music_provider.dart`). `node test/live_spotify.mjs`
checks it against Spotify itself.

Songs that no source has stay with the playlist. Open it and choose **Retry Missing Tracks** to look for
all of them again, or **Find them** to search for a match by hand.

## Cloud sync

Settings, **Sign in or create account**: use the same email and password on each device. Playlists, liked songs, the
last 200 plays, the last 50 songs you identified, "Don't recommend" and where each song streams from are kept in your row of a Supabase table. The app
syncs when it opens, a few seconds after a change and when you pull down a page. What you remove on one device goes
from the others too.

- The session is stored unencrypted in the app's database on that device, never in the synced copy or a backup.
- There is no password reset in the app.
- Music files are not sent. A song that is a file on one device is a "not found yet" song on the others.

**Export Backup** and **Import Backup** do the same with a file. An import only adds.

To use a project of your own, put its address and publishable key in `lib/core/cloud_sync.dart`, turn off
**Confirm email**, and run this in its SQL editor. The key is public, so these rules are what keeps libraries private:

```sql
create table public.user_libraries (
  user_id uuid primary key references auth.users on delete cascade,
  data jsonb not null,
  updated_at timestamptz not null
);
alter table public.user_libraries enable row level security;
create policy "own library" on public.user_libraries for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
grant select, insert, update on public.user_libraries to authenticated;
```

## Home

**⋮ on a song** also starts a station of similar songs, and "Don't recommend" keeps the song or its artist out of
My Wave, the daily mixes and stations; the same menu takes that back.

**My Wave** is an endless queue from your playlists, liked songs and similar artists. The five daily mixes
change every day and group your own artists; with a small library, moods from Audius fill the rest.
**Your top mixes** has one mix per artist: up to 20 of your own songs, at once, then similar ones up to 30. The artists
with the most songs that you played come first. Album names and artist photos are looked up at Deezer and kept.
Top albums and Trending come from Audius and the other sources you have switched on.

## Add a music source

Implement `MusicProvider` (`search` and `resolve`) and register it in `lib/main.dart`.
Also implement `DiscoveryProvider`, `CollectionProvider` or `ConfigurableProvider` for popular tracks,
albums and artists, or a setting; `RadioProvider` for similar songs in My Wave; `BandwidthProvider` for Data Saver; `ChartsProvider` for the
top albums and moods on Home.

## Make a theme

Settings has eight themes and an accent color that replaces the theme's own. Both are part of cloud sync.

Import a JSON file in Settings. Any variable you leave out keeps its default, and
values can point to each other with `var(--name)`. See `themes/` for examples and
`AppTheme.defaults` for every variable.

```json
{
  "name": "My theme",
  "vars": { "--primary": "#ff5c8a", "--sidebar": "var(--surface)", "--radius": "16px" }
}
```

## Web version (Vercel)

Import this repository once at Vercel ("Add New > Project"). `vercel.json` and `vercel-build.sh` hold all settings, so
change none there. From then on every push to `main` is built and published. On an iPhone, open the address in Safari and
choose Share > "Add to Home Screen" to get a full-screen app with its own icon.

A browser allows less than the apps do:

- SoundCloud and Audius songs play. SoundCloud, YouTube Music, Apple Music's pages and Deezer refuse requests from other websites,
  so they go through `api/proxy.js`, which Vercel runs. Anyone who knows the address can use it, and what it passes on counts towards your Vercel limits.
- Songs from YouTube play through the public Piped and Invidious servers, which often refuse. The app asks them for the
  next song while the current one plays. Your own server can be set in Settings; it needs HTTPS and has to allow other
  websites. Without an answer, the app looks for the song on SoundCloud and Audius and keeps what it finds;
  **Retry Missing Tracks** in the playlist does that for all of them. If all of that fails, the video opens in YouTube's
  own player and the playlist goes on after it. It has to stay visible and may show ads. On a locked phone, where videos
  do not play, the song is skipped.
- There are no own files, offline songs or equalizer.
- The first 15 songs of an open list are looked up ahead, so that a tap does not wait for a search. What was found is
  kept in the browser. The next song loads while the current one plays, in a second player, because an iPhone in the
  pocket lets a website fetch nothing between two songs (`web/decks.js`). In Safari, SoundCloud's songs come straight
  from its servers and only the list of their pieces through `api/proxy.js`.
- The lock screen shows the song, its cover and position. An iPhone has room for previous and next or for 10 seconds back
  and forward, not both; the app asks for the first pair. Which app opens when you tap the card is up to iOS, so open the
  app from its Home Screen icon. If iOS closes it, the song and position are still there and Play goes on.
- Chrome and Edge can share links and text with the installed app. Safari cannot.
- Safari may delete what a website saved if you do not open it for a week. Sign in, so that your library is in the cloud.

To try it here: `flutter run -d chrome` (without SoundCloud, which needs `vercel dev`). The tests of `api/` are
`npm ci && npm test`. After an update of `sqflite_common_ffi_web`, run
`dart run sqflite_common_ffi_web:setup --force` to renew the two database files in `web/`. Use the same Flutter version in
`vercel-build.sh` and `.github/workflows/ios-build.yml`.

## iPhone

Every push builds an unsigned `.ipa` (Actions tab, artifact `SuperMusicApp-unsigned-ipa`).
Sign and install it with a sideloading tool such as AltStore or Sideloadly.
