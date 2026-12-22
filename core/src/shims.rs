//! What the shared modules use of the desktop app, in the small form a phone needs:
//! no proxy settings, no translations, no sign-in store, no JavaScript solver.

pub mod egui {
    #[derive(Clone, Copy, Debug, PartialEq)]
    pub struct Pos2 {
        pub x: f32,
        pub y: f32,
    }
    #[derive(Clone, Copy, Debug, PartialEq)]
    pub struct Rect {
        pub min: Pos2,
        pub max: Pos2,
    }
    pub fn pos2(x: f32, y: f32) -> Pos2 {
        Pos2 { x, y }
    }
    impl Rect {
        pub fn from_min_max(min: Pos2, max: Pos2) -> Self {
            Self { min, max }
        }
    }
}

pub mod localzone {
    /// The app passes the phone's time zone in (`init`).
    pub fn get_local_zone() -> Option<String> {
        crate::TIME_ZONE.get().cloned()
    }
}

pub mod i18n {
    pub fn text(id: &'static str) -> &'static str {
        match id {
            "backend-region" | "backend-proxy-region" => "YouTube Music isn't available in this country",
            "backend-signed-out" => "Your YouTube sign-in has expired. Sign in again",
            "backend-cookie-no-sapisid" => "Google's sign-in didn't finish. Try again",
            "player-lyrics-original-retimed" => "LRCLib (retimed)",
            "lyrics-source-local-file" => "File",
            "backend-bot-check" => "YouTube wants to check this connection isn't a bot. Try another network, or again later",
            "nav-from-library" => "From your library",
            other => other,
        }
    }
    pub fn format(id: &'static str, args: &[(&str, String)]) -> String {
        let arg = |name: &str| args.iter().find(|a| a.0 == name).map_or("", |a| a.1.as_str());
        match id {
            "backend-http-status" => format!("YouTube Music answered with error {}", arg("status")),
            "backend-http-status-message" => format!("YouTube Music answered with error {}: {}", arg("status"), arg("message")),
            other => other.to_owned(),
        }
    }
    pub fn arg(v: impl ToString) -> String {
        v.to_string()
    }
    pub fn content_language_name(code: &str) -> String {
        code.to_owned()
    }
}

#[macro_export]
macro_rules! tr {
    ($id:literal) => { $crate::i18n::text($id) };
    ($id:literal, $($name:ident = $value:expr),+ $(,)?) => {
        $crate::i18n::format($id, &[$((stringify!($name), $crate::i18n::arg($value))),+])
    };
}

pub mod proxy {
    use std::sync::OnceLock;
    use std::time::Duration;

    pub const CONNECT: Duration = Duration::from_secs(15);

    pub struct Setting;
    impl Setting {
        pub fn resolve(&self) -> Option<()> {
            None
        }
    }
    pub fn active() -> &'static Setting {
        &Setting
    }
    pub fn can_switch_exit() -> bool {
        false
    }
    pub async fn new_circuit(_: impl AsyncFn(&reqwest::Client) -> bool) -> bool {
        false
    }

    pub fn http() -> reqwest::Client {
        static HTTP: OnceLock<reqwest::Client> = OnceLock::new();
        HTTP.get_or_init(|| {
            reqwest::Client::builder()
                .connect_timeout(CONNECT)
                .pool_idle_timeout(Duration::from_secs(30))
                .read_timeout(Duration::from_secs(30))
                .redirect(reqwest::redirect::Policy::custom(|a| {
                    let u = a.url();
                    let sorry = u.host_str().is_some_and(|h| h.ends_with("google.com")) && u.path().starts_with("/sorry");
                    if sorry { a.error(BotCheck) } else { reqwest::redirect::Policy::default().redirect(a) }
                }))
                .build()
                .expect("HTTP client")
        })
        .clone()
    }

    /// Google sent its bot check instead of an answer.
    #[derive(Debug)]
    pub struct BotCheck;
    impl std::fmt::Display for BotCheck {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str(crate::tr!("backend-bot-check"))
        }
    }
    impl std::error::Error for BotCheck {}
    pub fn hit_bot_check(e: &(dyn std::error::Error + 'static)) -> bool {
        std::iter::successors(Some(e), |e| e.source()).any(|e| e.is::<BotCheck>())
    }
}

/// The Google session, which the app keeps in the Keychain: it's handed in at `init`, and
/// each change goes back through the callback.
pub mod vault {
    use std::path::Path;
    use std::sync::{Mutex, OnceLock};
    static SLOT: Mutex<Option<Vec<u8>>> = Mutex::new(None);
    pub static SAVE: OnceLock<Box<dyn Fn(Option<&[u8]>) + Send + Sync>> = OnceLock::new();

    pub fn start(session: Option<Vec<u8>>) {
        *SLOT.lock().unwrap() = session;
    }
    pub fn get(_: &str, _: &Path) -> Option<Vec<u8>> {
        SLOT.lock().unwrap().clone()
    }
    pub fn set(_: &str, _: &Path, secret: &[u8]) -> anyhow::Result<()> {
        *SLOT.lock().unwrap() = Some(secret.to_vec());
        if let Some(save) = SAVE.get() {
            save(Some(secret));
        }
        Ok(())
    }
    pub fn delete(_: &str, _: &Path) {
        *SLOT.lock().unwrap() = None;
        if let Some(save) = SAVE.get() {
            save(None);
        }
    }
}

/// The lyrics proxy needs no check; Better Lyrics' own API, which does, isn't asked.
pub mod turnstile {
    pub fn obtain(_: std::path::PathBuf) -> anyhow::Result<String> {
        anyhow::bail!("not available here")
    }
}

/// From Aeri's `cache.rs`.
pub mod cache {
    use std::path::Path;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{Duration, SystemTime};

    const STALE_TMP_AGE: Duration = Duration::from_secs(3600);
    /// Write `bytes` to `path` whole: beside it first, then moved in, so a crash leaves no half
    /// a file. The spare is named for this write alone, since two tasks can write one file at once.
    /// If the write or the move fails, the spare goes.
    pub fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
        static WRITES: AtomicU64 = AtomicU64::new(0);
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = path.with_extension(format!("{}.{}.tmp", std::process::id(), WRITES.fetch_add(1, Ordering::Relaxed)));
        std::fs::write(&tmp, bytes).and_then(|()| std::fs::rename(&tmp, path)).inspect_err(|_| {
            let _ = std::fs::remove_file(&tmp);
        })
    }

    /// Mark `path` as just used: its modified time is what `trim` evicts by.
    pub fn touch(path: &Path) {
        if let Ok(f) = std::fs::File::options().write(true).open(path) {
            let _ = f.set_modified(SystemTime::now());
        }
    }

    /// Keep a cache folder in bounds: leftovers of unfinished writes go (once older than
    /// `STALE_TMP_AGE`, so a write under way is left alone), then entries (files
    /// ending in `ext`) that `stale` says are no use, then the least recently used until the
    /// entries take at most `cap` bytes. Returns how many were evicted for room, and the bytes left.
    pub fn trim(dir: &Path, ext: &str, cap: u64, stale: impl Fn(&Path, &std::fs::Metadata) -> bool) -> (usize, u64) {
        let Ok(rd) = std::fs::read_dir(dir) else { return (0, 0) };
        let mut kept = Vec::new();
        for e in rd.flatten() {
            let path = e.path();
            let Ok(meta) = e.metadata() else { continue };
            if !meta.is_file() {
                continue;
            }
            let name = e.file_name();
            let name = name.to_string_lossy();
            if !name.ends_with(ext) {
                let old = meta.modified().ok().and_then(|m| m.elapsed().ok()).is_some_and(|age| age > STALE_TMP_AGE);
                if name.ends_with(".tmp") && old {
                    let _ = std::fs::remove_file(&path);
                }
                continue;
            }
            if stale(&path, &meta) {
                let _ = std::fs::remove_file(&path);
                continue;
            }
            kept.push((meta.modified().unwrap_or(SystemTime::UNIX_EPOCH), meta.len(), path));
        }
        let mut total: u64 = kept.iter().map(|k| k.1).sum();
        let mut evicted = 0;
        if total > cap {
            kept.sort_by_key(|k| k.0);
            for (_, len, path) in kept {
                if total <= cap {
                    break;
                }
                if std::fs::remove_file(&path).is_ok() {
                    total -= len;
                    evicted += 1;
                }
            }
        }
        (evicted, total)
    }
}

pub mod link {
    use crate::model::Target;
    /// The page of a browse id.
    pub fn page(id: &str) -> Option<Target> {
        let owned = id.to_owned();
        match id {
            _ if id.starts_with("MPRE") => Some(Target::Album(owned)),
            _ if id.starts_with("UC") => Some(Target::Artist(owned)),
            _ => id.strip_prefix("VL").map(|list| Target::Playlist(list.to_owned())),
        }
    }
}

/// The MP4 box reader, from Aeri's `video.rs`.
pub mod video {
    pub fn be32(b: &[u8], at: usize) -> Option<u32> {
        Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?))
    }
    pub fn be64(b: &[u8], at: usize) -> Option<u64> {
        Some(u64::from_be_bytes(b.get(at..at + 8)?.try_into().ok()?))
    }
    pub fn boxes(b: &[u8]) -> impl Iterator<Item = (&[u8], &[u8])> {
        let mut at = 0;
        std::iter::from_fn(move || {
            let size = be32(b, at)? as usize;
            let body = b.get(at + 8..at + size).filter(|_| size >= 8)?;
            let kind = &b[at + 4..at + 8];
            at += size;
            Some((kind, body))
        })
    }
    pub fn find<'a>(b: &'a [u8], path: &[&str]) -> Option<&'a [u8]> {
        let (head, rest) = path.split_first()?;
        let body = boxes(b).find(|(kind, _)| *kind == head.as_bytes())?.1;
        if rest.is_empty() { Some(body) } else { find(body, rest) }
    }
}

/// The page types, from Aeri's `backend.rs`.
pub mod backend {
    use crate::model::{Card, Link, Thumb, Track};

    pub const LIKE_GAP: std::time::Duration = std::time::Duration::from_millis(400);

    #[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
    pub struct ArtistReleaseSource {
        pub browse_id: String,
        pub params: String,
        pub continuation: Option<String>,
        pub single: bool,
    }
    pub type ArtistReleasePage = (Vec<Card>, Option<String>);
    pub enum ArtistReleaseLoad {
        Ready(ArtistReleaseSource),
        Exhausted,
    }
    pub struct ArtistReleaseShelf {
        pub title: String,
        pub cards: Vec<Card>,
        pub load: ArtistReleaseLoad,
    }
    pub struct ArtistPage {
        pub id: String,
        pub name: String,
        pub banner: Vec<Thumb>,
        pub subscribers: Option<u64>,
        pub monthly_audience: Option<u64>,
        pub subscribed: bool,
        pub channel_id: Option<String>,
        pub mix: Option<String>,
        pub asked: std::time::Instant,
        pub description: Option<String>,
        pub top: Vec<Track>,
        pub top_playlist: Option<String>,
        pub releases: Vec<ArtistReleaseShelf>,
        pub videos: Vec<Card>,
        pub library: Vec<Card>,
        pub library_list: Option<String>,
        pub playlists: Vec<Card>,
        pub similar: Vec<Card>,
    }
    pub struct PlaylistSort {
        pub name: String,
        pub on: bool,
        pub manual: bool,
        pub actions: serde_json::Value,
    }
    pub struct Collection {
        pub id: String,
        pub is_album: bool,
        pub save_id: Option<String>,
        pub mix: Option<String>,
        pub title: String,
        pub subtitle: String,
        pub artists: Vec<Link>,
        pub description: Option<String>,
        pub thumbs: Vec<Thumb>,
        pub tracks: Vec<Track>,
        pub album_credit_videos: Vec<Option<String>>,
        pub set_ids: Vec<Option<String>>,
        pub count: Option<u64>,
        pub owned: bool,
        pub sorts: Vec<PlaylistSort>,
        pub suggestions_token: Option<String>,
    }
}
