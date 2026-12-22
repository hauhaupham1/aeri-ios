//! Aeri's YouTube Music client for the iPhone app: one call in, JSON out.
//!
//! `aeri_call` takes a request like `{"op":"search","query":"…"}` and answers through a
//! callback, on a background thread: any number of `{"progress":0.5}`, then once, with
//! `last` set, `{"ok":…}` or `{"error":"…"}`.

#[path = "upstream/innertube.rs"]
#[allow(dead_code)]
mod innertube;
#[path = "upstream/locale.rs"]
#[allow(dead_code)]
mod locale;
#[path = "upstream/m4a.rs"]
#[allow(dead_code)]
mod m4a;
#[path = "upstream/model.rs"]
#[allow(dead_code)]
mod model;
#[path = "upstream/webmusic.rs"]
#[allow(dead_code)]
mod webmusic;
#[path = "upstream/ytm.rs"]
#[allow(dead_code)]
mod ytm;
#[path = "upstream/ytmapi.rs"]
#[allow(dead_code)]
mod ytmapi;

#[path = "upstream/jsc.rs"]
#[allow(dead_code)]
mod jsc;
#[path = "upstream/lyrics.rs"]
#[allow(dead_code)]
mod lyrics;
#[path = "upstream/lyrics_cache.rs"]
#[allow(dead_code)]
mod lyrics_cache;

mod download;
mod dto;
#[allow(dead_code)]
mod hls;
#[allow(dead_code)]
mod shims;
mod signed;
use shims::{backend, cache, egui, i18n, link, localzone, proxy, turnstile, vault, video};

use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Arc, LazyLock, Mutex, OnceLock};

use serde::Deserialize;
use serde_json::{Value, json};

static TIME_ZONE: OnceLock<String> = OnceLock::new();
static API: OnceLock<ytmapi::Api> = OnceLock::new();
static LYRICS: OnceLock<lyrics::Client> = OnceLock::new();
static RUNTIME: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().expect("tokio runtime"));
/// The downloads going on, by the song's id: what stops each.
static DOWNLOADS: LazyLock<Mutex<HashMap<String, Arc<AtomicBool>>>> = LazyLock::new(Default::default);

pub fn unix_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

pub fn unix_secs() -> u64 {
    unix_ms() / 1000
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Request {
    Home { params: Option<String> },
    HomeMore { token: String },
    Search { query: String },
    SearchMore { token: String },
    Suggestions { input: String },
    Album { id: String },
    Playlist { id: String },
    PlaylistMore { token: String },
    Artist { id: String },
    Releases { source: backend::ArtistReleaseSource },
    Charts,
    NewAlbums,
    Moods,
    Mood { params: String },
    /// A song's radio, or with `mix` a list's own.
    Radio { id: String, mix: Option<String> },
    /// Where to play a song from.
    Stream { id: String },
    /// Save a song as `<stem>.<ext>`.
    Download { id: String, stem: String },
    CancelDownload { id: String },
    /// Every source's lyrics for a song.
    Lyrics { id: String, title: String, artist: String, album: Option<String>, duration: Option<u32> },
    /// Sign in with the cookies Google's own sign-in page left for youtube.com.
    SignIn { cookie: String },
    SignOut,
    /// Who's signed in; null when no one is.
    Account,
    SwitchChannel { page_id: Option<String> },
    /// Keep the session alive, as an open YouTube tab does; says if Google ended it.
    Refresh,
    Library,
    History,
    Rating { id: String },
    Like { id: String, on: bool },
    /// Save an album or playlist to the library, by its playlist's id.
    SaveList { id: String, on: bool },
    Subscribe { channel: String, on: bool },
    AddToPlaylist { playlist: String, ids: Vec<String> },
    CreatePlaylist { title: String, ids: Vec<String> },
    /// `items`: each song's id, and its place's own (`set_ids`).
    RemoveFromPlaylist { playlist: String, items: Vec<(String, String)> },
    DeletePlaylist { playlist: String },
    /// A song was listened to: into YouTube's history.
    Played { id: String },
}

pub type Progress = Arc<dyn Fn(f64) + Send + Sync>;

/// Set up once, before the first call: where to keep its small cache, and the phone's
/// time zone, language and country.
pub fn init(data_dir: &Path, time_zone: &str, language: &str, country: &str) {
    let _ = TIME_ZONE.set(time_zone.to_owned());
    let _ = signed::SOLVER.set(jsc::Solver::new(&data_dir.join("solver")));
    let _ = LYRICS.set(lyrics::Client::new(proxy::http(), data_dir));
    let api = API.get_or_init(|| ytmapi::Api::new(data_dir));
    api.set_locale(locale::Locale::from_codes(Some(language), Some(country)));
}

async fn playback(api: &ytmapi::Api, id: &str) -> anyhow::Result<innertube::Playback> {
    let http = proxy::http();
    match innertube::playback(&http, id, &api.visitor_data(false).await?).await {
        // YouTube can turn against a visitor ID: once more with a new one.
        Err(first) => {
            // Restricted to signed-in listeners, or this network is: as the account.
            if let Some(session) = api.account() {
                match signed::playback(&session, id).await {
                    Ok(p) => return Ok(p),
                    Err(e) => log::warn!("{id} signed in: {e:#}"),
                }
                let again = signed::playback(&session, id).await;
                if first.is::<innertube::Refused>() {
                    return again;
                }
            } else if let Some(r) = first.downcast_ref::<innertube::Refused>()
                && r.reason.to_lowercase().contains("age")
            {
                anyhow::bail!("This song is age-restricted. Sign in with Google in Settings to play it");
            }
            innertube::playback(&http, id, &api.visitor_data(true).await?).await
        }
        ok => ok,
    }
}

async fn answer(req: Request, progress: Progress) -> anyhow::Result<Value> {
    let api = API.get().ok_or_else(|| anyhow::anyhow!("not set up"))?;
    let home = |h: ytm::HomePage| json!({ "chips": h.chips, "shelves": h.shelves.iter().map(dto::shelf).collect::<Vec<_>>(), "next": h.continuation });
    Ok(match req {
        Request::Home { params } => home(ytm::home(api, params.as_deref(), true, false).await?),
        Request::HomeMore { token } => home(ytm::home_more(api, &token, true, false).await?),
        Request::Search { query } => {
            use ytm::Filter;
            let (lead, songs, albums, artists, playlists) = tokio::join!(
                ytm::search_lead(api, &query, true),
                ytm::search_songs_page(api, &query, true),
                ytm::search_cards(api, &query, Filter::Albums, true),
                ytm::search_cards(api, &query, Filter::Artists, true),
                ytm::search_cards(api, &query, Filter::Community, true),
            );
            // The songs are what most searches are for; the rest may be missing.
            let songs = songs?;
            let lead = lead.unwrap_or_default();
            let spelling = lead.spelling.map(|s| match s {
                ytm::Spelling::ShowingFor(q) => json!({ "query": q, "used": true }),
                ytm::Spelling::DidYouMean(q) => json!({ "query": q, "used": false }),
            });
            let [albums, artists, playlists] = [albums, artists, playlists].map(|c| dto::cards(&c.unwrap_or_default()));
            json!({
                "top": lead.top.as_ref().map(dto::card), "spelling": spelling, "tracks": dto::tracks(&songs.tracks), "next": songs.continuation,
                "albums": albums, "artists": artists, "playlists": playlists,
            })
        }
        Request::SearchMore { token } => {
            let p = ytm::search_more(api, &token, true).await?;
            json!({ "tracks": dto::tracks(&p.tracks), "next": p.continuation })
        }
        Request::Suggestions { input } => {
            let (words, hits) = ytm::suggestions(api, &input, true).await?;
            json!({ "words": words.into_iter().map(|s| s.text).collect::<Vec<_>>(), "hits": dto::cards(&hits) })
        }
        Request::Album { id } => dto::collection(&ytm::album(api, &id).await?, None),
        Request::Playlist { id } => {
            let (c, next, _) = ytm::playlist_start(api, &id, true, None).await?;
            dto::collection(&c, next)
        }
        Request::PlaylistMore { token } => {
            let (t, ids, next) = ytm::playlist_more(api, &token, true).await?;
            json!({ "tracks": dto::tracks(&t), "next": next, "set_ids": ids })
        }
        Request::Artist { id } => {
            let mut page = ytm::artist(api, &id, true).await?;
            // Now and then YouTube answers with a cut-down page: ask once more.
            if page.top.is_empty() && page.releases.len() < 2 && let Ok(again) = ytm::artist(api, &id, true).await {
                page = again;
            }
            dto::artist(&page)
        }
        Request::Releases { source } => {
            let (cards, next) = ytm::artist_releases(api, &source, true).await?;
            json!({ "cards": dto::cards(&cards), "more": next.map(|t| backend::ArtistReleaseSource { continuation: Some(t), ..source }) })
        }
        Request::Charts => {
            let c = ytm::charts(api).await?;
            json!({ "tracks": dto::tracks(&c.top), "playlists": dto::cards(&c.playlists) })
        }
        Request::NewAlbums => json!({ "cards": dto::cards(&ytm::new_albums(api, true).await?) }),
        Request::Moods => {
            let groups = ytm::moods(api, true).await?;
            json!(groups.iter().map(|g| json!({ "title": g.title, "moods": g.moods.iter().map(|m| json!({ "title": m.title, "params": m.params, "color": m.color })).collect::<Vec<_>>() })).collect::<Vec<_>>())
        }
        Request::Mood { params } => {
            let m = ytm::mood(api, &params, true).await?;
            json!({ "title": m.title, "shelves": m.shelves.iter().map(dto::shelf).collect::<Vec<_>>() })
        }
        Request::Radio { id, mix } => json!({ "tracks": dto::tracks(&ytm::radio(api, &id, mix.as_deref(), true, 50).await?) }),
        Request::Stream { id } => {
            let p = playback(api, &id).await?;
            json!({ "hls": p.hls, "file": p.file.map(|f| f.0), "duration_ms": p.duration_ms, "loudness_db": p.loudness_db, "user_agent": p.user_agent })
        }
        Request::Download { id, stem } => {
            let cancel = Arc::new(AtomicBool::new(false));
            anyhow::ensure!(DOWNLOADS.lock().unwrap().insert(id.clone(), cancel.clone()).is_none(), "already downloading");
            let saved = async {
                let p = playback(api, &id).await?;
                let stem = PathBuf::from(stem);
                let s = download::save(&proxy::http(), &p, &stem, &cancel, &*progress).await?;
                anyhow::Ok(json!({ "ext": s.ext, "bytes": s.bytes, "duration_ms": p.duration_ms, "loudness_db": p.loudness_db }))
            }
            .await;
            DOWNLOADS.lock().unwrap().remove(&id);
            saved?
        }
        Request::CancelDownload { id } => {
            if let Some(c) = DOWNLOADS.lock().unwrap().get(&id) {
                c.store(true, Relaxed);
            }
            Value::Null
        }
        Request::Lyrics { id, title, artist, album, duration } => {
            let client = LYRICS.get().ok_or_else(|| anyhow::anyhow!("not set up"))?;
            let t = model::Track { id: id.clone(), title: title.clone(), artists: artist.split(", ").map(|a| model::Link { name: a.to_owned(), id: None }).collect(), ..Default::default() };
            let (bare_song, main_artist) = ytm::lyrics_names(&t);
            let q = lyrics::Query { video_id: &id, song: &title, artist: &artist, album: album.as_deref(), duration, bare_song: &bare_song, main_artist: &main_artist };
            dto::lyrics(&client.fetch(&q, ytm::lyrics(api, &id)).await?)
        }
        Request::SignIn { cookie } => {
            let session = api.session_from_cookie(&cookie).await?;
            api.sign_in(session);
            who(api).await?
        }
        Request::SignOut => {
            api.sign_out();
            Value::Null
        }
        Request::Account => who(api).await?,
        Request::SwitchChannel { page_id } => {
            api.switch_channel(page_id, api.epoch())?;
            who(api).await?
        }
        Request::Refresh => {
            let ended = match api.rotate().await {
                Err(e) if e.is::<webmusic::Revoked>() => true,
                // An answer came back signed out: is it so, or was it a passing refusal?
                _ if api.take_signed_out() => match api.account() {
                    Some(a) => api.session_from_cookie(&a.cookie).await.is_err_and(|e| e.is::<ytmapi::NotSignedIn>()),
                    None => false,
                },
                _ => false,
            };
            if ended {
                api.sign_out();
            }
            json!({ "ended": ended })
        }
        Request::Library => {
            let (p, a, s) = tokio::join!(ytm::saved_playlists(api), ytm::saved_albums(api), ytm::subscribed_artists(api));
            json!({ "playlists": dto::cards(&p?), "albums": dto::cards(&a.unwrap_or_default()), "artists": dto::cards(&s.unwrap_or_default()) })
        }
        Request::History => json!({ "tracks": dto::tracks(&ytm::history(api).await?) }),
        Request::Rating { id } => json!({ "liked": ytm::song_rating(api, &id).await?.map(|r| matches!(r, ytm::SongRating::Like)) }),
        Request::Like { id, on } => done(ytm::set_like(api, &id, on).await?),
        Request::SaveList { id, on } => done(ytm::save_collection(api, &id, on).await?),
        Request::Subscribe { channel, on } => done(ytm::set_subscribed(api, &channel, on).await?),
        Request::AddToPlaylist { playlist, ids } => json!({ "added": ytm::add_videos(api, &playlist, &ids, ytm::Duplicates::Skip).await? }),
        Request::CreatePlaylist { title, ids } => json!({ "id": ytm::create_playlist_with(api, &title, &ids).await? }),
        Request::RemoveFromPlaylist { playlist, items } => done(ytm::remove_videos(api, &playlist, &items).await?),
        Request::DeletePlaylist { playlist } => done(ytm::delete_playlist(api, &playlist).await?),
        Request::Played { id } => {
            ytm::report_play(api, &id, None).await?;
            Value::Null
        }
    })
}

fn done(_: ()) -> Value {
    json!({})
}

/// The signed-in account, and the channels it can act as.
async fn who(api: &ytmapi::Api) -> anyhow::Result<Value> {
    let Some(session) = api.account() else { return Ok(json!({ "signed_in": false })) };
    let (account, channels, premium) = tokio::join!(ytm::account(api), ytm::channels(api), signed::premium(&session));
    let (name, photo) = account.unwrap_or_default();
    let channels: Vec<Value> = channels.unwrap_or_default().into_iter().map(|c| json!({ "name": c.name, "handle": c.handle, "page_id": c.page_id })).collect();
    Ok(json!({ "signed_in": true, "name": name, "photo": photo, "premium": premium, "channels": channels, "channel": session.channel() }))
}

/// Answer a request (JSON) as `{"ok":…}` or `{"error":"…"}`.
pub async fn call(request: &str, progress: Progress) -> Value {
    let req = match serde_json::from_str::<Request>(request) {
        Ok(r) => r,
        Err(e) => return json!({ "error": format!("bad request: {e}") }),
    };
    // On its own task: a panic in a parser fails this call, not the app.
    match RUNTIME.spawn(answer(req, progress)).await {
        Ok(Ok(v)) => json!({ "ok": v }),
        Ok(Err(e)) => json!({ "error": explain(&e) }),
        Err(_) => json!({ "error": "Something went wrong reading YouTube Music's answer" }),
    }
}

/// An error in words for the listener.
fn explain(e: &anyhow::Error) -> String {
    if let Some(e) = e.downcast_ref::<reqwest::Error>() {
        if e.is_timeout() {
            return "YouTube Music took too long to answer".into();
        }
        if e.is_connect() || e.is_request() {
            return "Can't reach YouTube Music. Check your connection".into();
        }
    }
    if let Some(r) = e.downcast_ref::<innertube::Refused>() {
        return r.reason.clone();
    }
    format!("{e:#}")
}

// ----------------------------------------------------------------------------- C

type Done = extern "C" fn(ctx: *mut c_void, json: *const c_char, last: bool);

/// The caller's own pointer, only ever handed back to it.
#[derive(Clone, Copy)]
struct Ctx(*mut c_void);
unsafe impl Send for Ctx {}
unsafe impl Sync for Ctx {}

impl Ctx {
    fn tell(self, done: Done, v: &Value, last: bool) {
        // JSON escapes a NUL, so the text never holds one.
        let s = CString::new(v.to_string()).unwrap_or_default();
        done(self.0, s.as_ptr(), last);
    }
}

unsafe fn text<'a>(p: *const c_char) -> &'a str {
    if p.is_null() { "" } else { unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("") }
}

/// # Safety
/// Each string is NUL-terminated. `session` is what `save_session` was last given, or empty;
/// `save_session` is given each new one, or null at signing out, on any thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aeri_init(data_dir: *const c_char, time_zone: *const c_char, language: *const c_char, country: *const c_char, session: *const c_char, save_session: extern "C" fn(*const c_char)) {
    let kept = unsafe { text(session) };
    vault::start((!kept.is_empty()).then(|| kept.as_bytes().to_vec()));
    let _ = vault::SAVE.set(Box::new(move |s| match s.and_then(|s| CString::new(s).ok()) {
        Some(s) => save_session(s.as_ptr()),
        None => save_session(std::ptr::null()),
    }));
    unsafe { init(Path::new(text(data_dir)), text(time_zone), text(language), text(country)) }
}

/// # Safety
/// `request` is a NUL-terminated string. `ctx` must stay good until `done` is told `last`;
/// `json` is only good during the call to `done`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aeri_call(request: *const c_char, ctx: *mut c_void, done: Done) {
    let request = unsafe { text(request) }.to_owned();
    let ctx = Ctx(ctx);
    let progress: Progress = Arc::new(move |p| ctx.tell(done, &json!({ "progress": p }), false));
    RUNTIME.spawn(async move {
        let v = call(&request, progress).await;
        ctx.tell(done, &v, true);
    });
}
