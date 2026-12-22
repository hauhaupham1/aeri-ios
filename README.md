# Aeri for iPhone

An unofficial iPhone version of [Aeri](https://github.com/grapedjuice/ytm-rs) (ytm-rs), the native YouTube Music client. It uses Aeri's own Rust code to talk to YouTube Music, under a SwiftUI interface made for the phone.

**It has:** Google sign-in with your playlists, likes, albums, artists, history and home feed; search, moods and genres; queue, shuffle, repeat, radio and autoplay; karaoke lyrics from every Better Lyrics source; Aeri's 30 themes, fitted to the phone; background and lock-screen playback, AirPlay, a sleep timer and loudness evening; and offline downloads with their lyrics.

**It doesn't have yet:** the equalizer, crossfade and speed; comments; Listen together; Spotify transfer; Last.fm, ListenBrainz and SponsorBlock; your own sources; Sing; uploads and podcasts.

Age-restricted and Premium-only songs play through your own signed-in account. Without Premium, YouTube may still refuse some of them.

Your sign-in happens on Google's own page. The app never sees your password; the session it leaves is kept in this iPhone's Keychain and sent only to Google and YouTube. Lyrics are asked for by song title from the same services Aeri uses.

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
