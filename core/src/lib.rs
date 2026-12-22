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

mod download;
mod dto;
#[allow(dead_code)]
mod shims;
use shims::{backend, egui, hls, i18n, jsc, link, localzone, proxy, vault, video};

use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Arc, LazyLock, Mutex, OnceLock};

use serde::Deserialize;
use serde_json::{Value, json};

static TIME_ZONE: OnceLock<String> = OnceLock::new();
static API: OnceLock<ytmapi::Api> = OnceLock::new();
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
}

pub type Progress = Arc<dyn Fn(f64) + Send + Sync>;

/// Set up once, before the first call: where to keep its small cache, and the phone's
/// time zone, language and country.
pub fn init(data_dir: &Path, time_zone: &str, language: &str, country: &str) {
    let _ = TIME_ZONE.set(time_zone.to_owned());
    let api = API.get_or_init(|| ytmapi::Api::new(data_dir));
    api.set_locale(locale::Locale::from_codes(Some(language), Some(country)));
}

async fn playback(api: &ytmapi::Api, id: &str) -> anyhow::Result<innertube::Playback> {
    let http = proxy::http();
    match innertube::playback(&http, id, &api.visitor_data(false).await?).await {
        // YouTube can turn against a visitor ID: once more with a new one.
        Err(_) => innertube::playback(&http, id, &api.visitor_data(true).await?).await,
        ok => ok,
    }
}

async fn answer(req: Request, progress: Progress) -> anyhow::Result<Value> {
    let api = API.get().ok_or_else(|| anyhow::anyhow!("not set up"))?;
    let home = |h: ytm::HomePage| json!({ "chips": h.chips, "shelves": h.shelves.iter().map(dto::shelf).collect::<Vec<_>>(), "next": h.continuation });
    Ok(match req {
        Request::Home { params } => home(ytm::home(api, params.as_deref(), false, false).await?),
        Request::HomeMore { token } => home(ytm::home_more(api, &token, false, false).await?),
        Request::Search { query } => {
            use ytm::Filter;
            let (lead, songs, albums, artists, playlists) = tokio::join!(
                ytm::search_lead(api, &query, false),
                ytm::search_songs_page(api, &query, false),
                ytm::search_cards(api, &query, Filter::Albums, false),
                ytm::search_cards(api, &query, Filter::Artists, false),
                ytm::search_cards(api, &query, Filter::Community, false),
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
            let p = ytm::search_more(api, &token, false).await?;
            json!({ "tracks": dto::tracks(&p.tracks), "next": p.continuation })
        }
        Request::Suggestions { input } => {
            let (words, hits) = ytm::suggestions(api, &input, false).await?;
            json!({ "words": words.into_iter().map(|s| s.text).collect::<Vec<_>>(), "hits": dto::cards(&hits) })
        }
        Request::Album { id } => dto::collection(&ytm::album(api, &id).await?, None),
        Request::Playlist { id } => {
            let (c, next, _) = ytm::playlist_start(api, &id, false, None).await?;
            dto::collection(&c, next)
        }
        Request::PlaylistMore { token } => {
            let (t, _, next) = ytm::playlist_more(api, &token, false).await?;
            json!({ "tracks": dto::tracks(&t), "next": next })
        }
        Request::Artist { id } => {
            let mut page = ytm::artist(api, &id, false).await?;
            // Now and then YouTube answers with a cut-down page: ask once more.
            if page.top.is_empty() && page.releases.len() < 2 && let Ok(again) = ytm::artist(api, &id, false).await {
                page = again;
            }
            dto::artist(&page)
        }
        Request::Releases { source } => {
            let (cards, next) = ytm::artist_releases(api, &source, false).await?;
            json!({ "cards": dto::cards(&cards), "more": next.map(|t| backend::ArtistReleaseSource { continuation: Some(t), ..source }) })
        }
        Request::Charts => {
            let c = ytm::charts(api).await?;
            json!({ "tracks": dto::tracks(&c.top), "playlists": dto::cards(&c.playlists) })
        }
        Request::NewAlbums => json!({ "cards": dto::cards(&ytm::new_albums(api, false).await?) }),
        Request::Moods => {
            let groups = ytm::moods(api, false).await?;
            json!(groups.iter().map(|g| json!({ "title": g.title, "moods": g.moods.iter().map(|m| json!({ "title": m.title, "params": m.params, "color": m.color })).collect::<Vec<_>>() })).collect::<Vec<_>>())
        }
        Request::Mood { params } => {
            let m = ytm::mood(api, &params, false).await?;
            json!({ "title": m.title, "shelves": m.shelves.iter().map(dto::shelf).collect::<Vec<_>>() })
        }
        Request::Radio { id, mix } => json!({ "tracks": dto::tracks(&ytm::radio(api, &id, mix.as_deref(), false, 50).await?) }),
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
    })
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
/// Each argument is a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aeri_init(data_dir: *const c_char, time_zone: *const c_char, language: *const c_char, country: *const c_char) {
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
