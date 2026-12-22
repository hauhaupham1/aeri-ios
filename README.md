# Aeri for iPhone

An unofficial iPhone version of [Aeri](https://github.com/grapedjuice/ytm-rs) (ytm-rs), the native YouTube Music client. It uses Aeri's own Rust code to talk to YouTube Music, under a SwiftUI interface made for the phone.

**It has:** Home with mood filters, search, albums, playlists, artists, moods and genres, queue, shuffle, repeat, song and artist radio, autoplay, background and lock-screen playback, AirPlay, a sleep timer, loudness evening, liked songs kept on the phone, and offline downloads of songs, albums and playlists.

**It doesn't have yet:** Google sign-in (so no YouTube library, and no Premium-only or age-restricted songs), lyrics, themes, the equalizer, Listen together, or Spotify transfer.

## Install

You need iOS 17 or later and a free Apple ID.

1. Install [SideStore](https://sidestore.io) or [AltStore Classic](https://altstore.io) on the iPhone, following its own guide. This is the only step that needs a computer.
2. On the iPhone, open this repository's **Releases** page and download `Aeri.ipa` from the newest one.
3. In SideStore or AltStore, open **My Apps**, tap **+** and pick `Aeri.ipa`.

With a free Apple ID, Apple lets an app installed this way run for 7 days. Refresh it in SideStore or AltStore before then; your downloads and liked songs stay. Don't delete the app, as that deletes them.

To update, install the newer `Aeri.ipa` over the old one.

## Build

Every push to `main` builds `Aeri.ipa` on GitHub and publishes it as a release. On a Mac with Xcode, [Rust](https://rustup.rs) and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
xcodegen
open Aeri.xcodeproj   # pick your team under Signing, then Run
```

- `core/` is the Rust library. `core/src/upstream` is copied from Aeri by `core/sync-upstream.sh`; when YouTube changes something and Aeri fixes it, run that against a fresh checkout and push.
- `App/` is the SwiftUI app.
- Try the core without a phone: `cd core && cargo run --example ask -- '{"op":"search","query":"hozier"}'`

## Notes

This isn't made or endorsed by YouTube, or by Aeri's developers. YouTube's terms don't allow playing or downloading outside its own apps; use it for yourself, at your own risk.

Licensed under [GPL-3.0](LICENSE), as Aeri is.
