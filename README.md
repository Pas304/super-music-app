# Super Music App

Open-source, offline-capable, ad-free music player for Windows and iPhone. No account needed, no server.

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
| `lib/lyrics` | LRCLIB client and lyric parsers |
| `lib/theme`, `themes/` | Theme engine and built-in themes |
| `lib/ui` | Adaptive shell and pages |
| `packages/just_audio_media_kit` | Vendored audio bridge with a small equalizer patch |

## Online sources

Switch each one on or off in Settings. Songs are searched and matched in this order, after your own files.

| Source | Needs | Notes |
| --- | --- | --- |
| SoundCloud | Nothing | Uses the website's own API, which its terms do not allow and which can change. Many official releases are previews or encrypted there and are left out |
| Audius | Nothing | Music uploaded by its artists |
| YouTube (Piped / Invidious) | Nothing, or your own server | Off at first. Depends on volunteer servers, many of which refuse audio. YouTube's terms do not allow it |

Songs you play or download are kept for offline use, up to the limit in Settings (2 GB at first).
Past it, the least recently played are removed.

**Leaving YouTube.** While YouTube is off, songs saved from it are moved to SoundCloud or Audius when the app
starts, if one of them has the same recording at the album's length. The rest keep playing from YouTube; Settings has
a button to look for them again.

**Covers** come from Deezer's and Apple's public catalogues, which get the title and artist of the songs on screen.

**Data Saver** (Settings) picks light streams, 96 kbps AAC on SoundCloud and up to about 128 kbps on YouTube.
It loads only the next song ahead and never fetches a song twice; a song you pick by hand is not saved.

## Import a playlist

Playlists tab, **Import playlist**: paste a public Spotify playlist or album link (no login), or pick an
Exportify CSV, a Spotify data export (JSON) or an M3U. Each song is matched by title, artist and length
on the sources you have switched on.

Spotify's public page lists at most 100 songs. For a longer playlist the import window shows what to do:
open it in the Spotify desktop app, click a song, press Ctrl+A and Ctrl+C, then choose **Add copied songs**.
An Exportify CSV also has every song.

Songs that no source has stay with the playlist. Open it and choose **Retry All Unmatched** to look for
all of them again, or **Find them** to search for a match by hand.

## Cloud sync

Settings, **Connect GitHub**: paste a GitHub token that has only the `gist` permission, once on each device.
Playlists, liked songs, the last 200 plays, "Don't recommend" and where each song streams from are kept in
`super-music-app-sync.json`, a secret gist in your account. The app syncs when it opens, a few seconds after a change
and when you pull down a page. What you remove on one device goes from the others too.

- A secret gist is not listed, but anyone who has its address can read it. GitHub keeps its older versions.
- The token is stored unencrypted in the app's database on that device, never in the gist or a backup.
- Music files are not sent. A song that is a file on one device is a "not found yet" song on the others.

**Export Backup** and **Import Backup** do the same with a file. An import only adds.

## Home

**⋮ on a song** also starts a station of similar songs, and "Don't recommend" keeps the song or its artist out of
My Wave, the daily mixes and stations; the same menu takes that back.

**My Wave** is an endless queue from your playlists, liked songs and similar artists. The five daily mixes
change every day and group your own artists; with a small library, moods from Audius fill the rest.
Top albums and Trending come from Audius and the other sources you have switched on.

## Add a music source

Implement `MusicProvider` (`search` and `resolve`) and register it in `lib/main.dart`.
Also implement `DiscoveryProvider`, `CollectionProvider` or `ConfigurableProvider` for popular tracks,
albums and artists, or a setting; `RadioProvider` for similar songs in My Wave; `BandwidthProvider` for Data Saver; `ChartsProvider` for the
top albums and moods on Home.

## Make a theme

Import a JSON file in Settings. Any variable you leave out keeps its default, and
values can point to each other with `var(--name)`. See `themes/` for examples and
`AppTheme.defaults` for every variable.

```json
{
  "name": "My theme",
  "vars": { "--primary": "#ff5c8a", "--sidebar": "var(--surface)", "--radius": "16px" }
}
```

## iPhone

Every push builds an unsigned `.ipa` (Actions tab, artifact `SuperMusicApp-unsigned-ipa`).
Sign and install it with a sideloading tool such as AltStore or Sideloadly.
