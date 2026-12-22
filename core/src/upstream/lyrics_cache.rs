//! The lyrics kept between runs, so a replay, a restart or a song with no lyrics doesn't ask
//! Better Lyrics again. One small gzip file per song in `lyrics_cache/`; the least recently
//! used go when the folder passes `CAP`. Anything unreadable is a miss, never an error.

use std::io::{Read, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};

use serde::{Deserialize, Serialize};

use crate::lyrics::LyricsSet;

/// Bumped when what an entry holds changes, so old entries read as misses.
const VERSION: u32 = 1;
/// Custom lyrics are the user's own data, not a disposable cache: they get their own
/// version, so bumping the cache's never touches them.
const CUSTOM_VERSION: u32 = 1;

/// The folder's size, past which the least recently used entries go.
const CAP: u64 = 50 * 1024 * 1024;

/// The folder is checked for size after this many writes, and when the app starts.
const SWEEP_EVERY: u32 = 25;

#[derive(Serialize, Deserialize)]
struct Entry {
    version: u32,
    /// When it was saved (unix seconds).
    saved: u64,
    video_id: String,
    netease: bool,
    /// No sources: Better Lyrics answered and nobody had lyrics.
    set: LyricsSet,
}

#[derive(Serialize, Deserialize)]
struct CustomEntry {
    version: u32,
    video_id: String,
    set: LyricsSet,
}

pub struct DiskCache {
    dir: PathBuf,
    /// Persistent user-chosen or local-file lyrics; kept outside `dir` so `sweep` never evicts them.
    custom_dir: PathBuf,
    /// How long lyrics that were found, and "no lyrics", are believed (seconds).
    ttl_found: u64,
    ttl_none: u64,
    writes: AtomicU32,
}

/// Whether a result may be kept: only when every source answered (Better Lyrics too, which
/// isn't asked while its token is in backoff) and the song's length was known, without
/// which Better Lyrics only finds plain lyrics. Otherwise what came back is a stopgap
/// that would stay for days.
pub fn cacheable(all_ok: bool, duration: Option<u32>) -> bool {
    all_ok && duration.is_some_and(|d| d > 0)
}

impl DiskCache {
    pub fn new(dir: PathBuf, custom_dir: PathBuf, ttl_found: u64, ttl_none: u64) -> Self {
        Self { dir, custom_dir, ttl_found, ttl_none, writes: AtomicU32::new(0) }
    }

    /// Trim an oversized folder; run once at startup, off the UI thread.
    pub fn sweep_in_background(self: &std::sync::Arc<Self>) {
        let this = self.clone();
        std::thread::spawn(move || this.sweep(crate::unix_secs()));
    }

    fn safe_video_id(video_id: &str) -> bool {
        // A video id is letters, digits, `-` and `_`: anything else never names a file.
        !video_id.is_empty() && video_id.len() <= 32 && video_id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    }

    fn file(&self, video_id: &str, netease: bool) -> Option<PathBuf> {
        Self::safe_video_id(video_id).then(|| self.dir.join(format!("{video_id}-{}.json.gz", u8::from(netease))))
    }

    fn custom_file(&self, video_id: &str) -> Option<PathBuf> {
        Self::safe_video_id(video_id).then(|| self.custom_dir.join(format!("{video_id}.json.gz")))
    }

    /// Load user-saved custom lyrics for `video_id`, if any. Never expires, and a file that
    /// can't be read is left alone: it's the user's own lyrics, not a cache to throw away.
    pub fn load_custom(&self, video_id: &str) -> Option<LyricsSet> {
        let path = self.custom_file(video_id)?;
        let bytes = std::fs::read(&path).ok()?;
        match decode::<CustomEntry>(&bytes) {
            Some(e) if e.version == CUSTOM_VERSION && e.video_id == video_id => Some(e.set),
            _ => {
                log::warn!("lyrics custom: {video_id} unreadable or from another version, kept but not used");
                None
            }
        }
    }

    /// Whether `video_id` has saved custom lyrics on disk.
    pub fn has_custom(&self, video_id: &str) -> bool {
        self.custom_file(video_id).is_some_and(|p| p.is_file())
    }

    /// Atomically save user-chosen custom lyrics for `video_id` outside the TTL/LRU cache.
    pub fn save_custom(&self, video_id: &str, set: &LyricsSet) -> anyhow::Result<()> {
        let path = self.custom_file(video_id).ok_or_else(|| anyhow::anyhow!("invalid video id"))?;
        let entry = CustomEntry { version: CUSTOM_VERSION, video_id: video_id.to_owned(), set: set.clone() };
        let bytes = encode(&entry).ok_or_else(|| anyhow::anyhow!("failed to encode custom lyrics"))?;
        crate::cache::write_atomic(&path, &bytes)?;
        log::info!("lyrics custom: saved {video_id} ({} sources, {} bytes)", set.sources.len(), bytes.len());
        Ok(())
    }

    /// Remove any saved custom lyrics for `video_id`. None saved counts as removed.
    pub fn clear_custom(&self, video_id: &str) -> std::io::Result<()> {
        let Some(path) = self.custom_file(video_id) else { return Ok(()) };
        match std::fs::remove_file(&path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        }
    }

    /// The kept lyrics (`Some(empty)` for a kept "no lyrics"), unless there are none, they've
    /// expired or the file can't be read. Blocking IO: call from `spawn_blocking`.
    pub fn load(&self, video_id: &str, netease: bool, now: u64) -> Option<LyricsSet> {
        let path = self.file(video_id, netease)?;
        let bytes = std::fs::read(&path).ok()?;
        let entry = match decode::<Entry>(&bytes) {
            Some(e) if e.version == VERSION && e.video_id == video_id && e.netease == netease => e,
            // A file of another version or that doesn't read is no use to anyone.
            _ => {
                log::debug!("lyrics cache: {video_id} unreadable or old, dropped");
                let _ = std::fs::remove_file(&path);
                return None;
            }
        };
        let ttl = if entry.set.sources.is_empty() { self.ttl_none } else { self.ttl_found };
        if now.saturating_sub(entry.saved) >= ttl {
            log::debug!("lyrics cache: {video_id} expired");
            let _ = std::fs::remove_file(&path);
            return None;
        }
        // Its modified time is when it was last used, which is what the sweep trims by.
        crate::cache::touch(&path);
        Some(entry.set)
    }

    /// Keep `set` (empty for "no lyrics"). Blocking IO: call from `spawn_blocking`.
    pub fn store(&self, video_id: &str, netease: bool, set: &LyricsSet, now: u64) {
        let Some(path) = self.file(video_id, netease) else { return };
        let entry = Entry { version: VERSION, saved: now, video_id: video_id.to_owned(), netease, set: set.clone() };
        let Some(bytes) = encode(&entry) else { return };
        // A download and a play can store one song at once.
        match crate::cache::write_atomic(&path, &bytes) {
            Ok(()) => log::info!("lyrics cache: wrote {video_id} ({} sources, {} bytes)", set.sources.len(), bytes.len()),
            Err(e) => log::warn!("lyrics cache: couldn't write {video_id}: {e}"),
        }
        if self.writes.fetch_add(1, Ordering::Relaxed) % SWEEP_EVERY == SWEEP_EVERY - 1 {
            self.sweep(now);
        }
    }

    /// Delete expired and unreadable entries, then the least recently used until the folder
    /// is within `CAP`.
    pub fn sweep(&self, now: u64) {
        self.sweep_to(now, CAP);
    }

    fn sweep_to(&self, now: u64, cap: u64) {
        let (evicted, total) = crate::cache::trim(&self.dir, ".json.gz", cap, |path, _| {
            std::fs::read(path).ok().and_then(|b| decode::<Entry>(&b)).is_none_or(|en| {
                let ttl = if en.set.sources.is_empty() { self.ttl_none } else { self.ttl_found };
                en.version != VERSION || now.saturating_sub(en.saved) >= ttl
            })
        });
        if evicted > 0 {
            log::info!("lyrics cache: evicted {evicted} least recently used entries, {total} bytes left");
        }
    }
}

fn encode<T: Serialize>(e: &T) -> Option<Vec<u8>> {
    let json = serde_json::to_vec(e).ok()?;
    let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    gz.write_all(&json).ok()?;
    gz.finish().ok()
}

fn decode<T: for<'de> Deserialize<'de>>(bytes: &[u8]) -> Option<T> {
    let mut json = Vec::new();
    flate2::read::GzDecoder::new(bytes).read_to_end(&mut json).ok()?;
    serde_json::from_slice(&json).ok()
}

