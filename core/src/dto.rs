//! What the app is told, as JSON. `App/Core/Models.swift` has the same types.

use serde::Serialize;
use serde_json::{Value, json};

use crate::backend::{ArtistPage, ArtistReleaseLoad, Collection};
use crate::model::{Card, Link, Shelf, ShelfKind, Target, Thumb, Track, pick, sized};

/// Pixels a full-width cover is asked for in; rows ask the image host for less themselves.
const ART: u32 = 720;

fn art(thumbs: &[Thumb]) -> Option<String> {
    pick(thumbs, ART).map(|u| sized(u, ART))
}

#[derive(Serialize)]
pub struct TrackOut {
    id: String,
    title: String,
    artists: Vec<Link>,
    album: Option<Link>,
    duration: Option<u32>,
    art: Option<String>,
    explicit: bool,
    video: bool,
}

pub fn track(t: &Track) -> TrackOut {
    TrackOut { id: t.id.clone(), title: t.title.clone(), artists: t.artists.clone(), album: t.album.clone(), duration: t.duration, art: art(&t.thumbs), explicit: t.explicit, video: t.has_video() }
}

/// A list's songs. An album's rows have no cover or album of their own: they get the page's.
fn tracks_of(c: &Collection) -> Vec<TrackOut> {
    let cover = art(&c.thumbs);
    c.tracks
        .iter()
        .map(|t| {
            let mut t = track(t);
            t.art = t.art.or_else(|| cover.clone());
            if c.is_album && t.album.is_none() {
                t.album = Some(Link { name: c.title.clone(), id: Some(c.id.clone()) });
            }
            if t.artists.is_empty() {
                t.artists = c.artists.clone();
            }
            t
        })
        .collect()
}

pub fn tracks(t: &[Track]) -> Vec<TrackOut> {
    t.iter().map(track).collect()
}

pub fn card(c: &Card) -> Value {
    let (kind, id, song) = match &c.target {
        Target::Song(t) => ("song", t.id.as_str(), Some(track(t))),
        Target::Album(id) => ("album", id.as_str(), None),
        Target::Playlist(id) => ("playlist", id.as_str(), None),
        Target::Artist(id) => ("artist", id.as_str(), None),
    };
    json!({ "kind": kind, "id": id, "title": c.title, "subtitle": c.subtitle, "art": art(&c.thumbs), "round": c.round, "track": song })
}

pub fn cards(c: &[Card]) -> Vec<Value> {
    c.iter().map(card).collect()
}

pub fn shelf(s: &Shelf) -> Value {
    let (cs, ts) = match &s.kind {
        ShelfKind::Cards(c) => (cards(c), vec![]),
        ShelfKind::Songs { tracks: t, .. } => (vec![], tracks(t)),
    };
    json!({ "title": s.title, "strapline": s.strapline, "cards": cs, "tracks": ts })
}

pub fn collection(c: &Collection, next: Option<String>) -> Value {
    json!({
        "id": c.id, "is_album": c.is_album, "title": c.title, "subtitle": c.subtitle, "artists": c.artists,
        "description": c.description, "art": art(&c.thumbs), "tracks": tracks_of(c), "mix": c.mix, "count": c.count, "next": next,
        "owned": c.owned, "save_id": c.save_id, "set_ids": c.set_ids,
    })
}

pub fn artist(a: &ArtistPage) -> Value {
    let mut shelves: Vec<Value> = Vec::new();
    for r in &a.releases {
        let more = match &r.load {
            ArtistReleaseLoad::Ready(s) => Some(s),
            ArtistReleaseLoad::Exhausted => None,
        };
        shelves.push(json!({ "title": r.title, "cards": cards(&r.cards), "tracks": [], "more": more }));
    }
    for (title, list) in [("Videos", &a.videos), ("Playlists", &a.playlists), ("Fans might also like", &a.similar)] {
        if !list.is_empty() {
            shelves.push(json!({ "title": title, "cards": cards(list), "tracks": [] }));
        }
    }
    json!({
        "id": a.id, "name": a.name, "art": pick(&a.banner, 1080), "monthly_audience": a.monthly_audience, "mix": a.mix,
        "description": a.description, "top": tracks(&a.top), "top_playlist": a.top_playlist, "subscribed": a.subscribed, "channel_id": a.channel_id, "shelves": shelves,
    })
}

/// Every source's lyrics, best first.
pub fn lyrics(set: &crate::lyrics::LyricsSet) -> Value {
    use crate::lyrics::{Sync, usable};
    json!({ "sources": set.sources.iter().filter(|l| usable(l)).map(|l| json!({
        "provider": l.provider.name(),
        "key": l.provider.key(),
        "sync": match l.sync { Sync::None => "none", Sync::Line => "line", Sync::Word => "word" },
        "songwriters": l.songwriters,
        "link": l.unison.as_ref().map(|u| u.song_url()),
        "lines": l.lines.iter().map(|x| json!({
            "start": x.start, "dur": x.dur, "text": x.text, "instrumental": x.instrumental, "agent": x.agent,
            "parts": x.parts, "romanization": x.romanization, "translation": x.translations.first().map(|t| &t.1),
        })).collect::<Vec<_>>(),
    })).collect::<Vec<_>>() })
}
