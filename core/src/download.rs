//! Saving a song to a file the phone plays offline.
//!
//! The AAC file comes in ranges. Where YouTube cuts that off (some networks, after the
//! first MiB), the same audio's HLS segments are joined into an .aac file instead.

use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::time::Duration;

use futures_util::{StreamExt, TryStreamExt, stream};

use crate::innertube::{self, Playback};

const PART: u64 = 512 * 1024;
const AT_ONCE: usize = 4;

pub struct Saved {
    pub ext: &'static str,
    pub bytes: u64,
}

async fn get(http: &reqwest::Client, url: &str, ua: &str, len: Option<u64>) -> anyhow::Result<Vec<u8>> {
    let mut last = anyhow::anyhow!("not tried");
    for wait in [0, 700, 2_000] {
        tokio::time::sleep(Duration::from_millis(wait)).await;
        let got = async {
            let r = http.get(url).header("User-Agent", ua).timeout(Duration::from_secs(60)).send().await.and_then(reqwest::Response::error_for_status).map_err(reqwest::Error::without_url)?;
            let b = r.bytes().await.map_err(reqwest::Error::without_url)?;
            if let Some(len) = len {
                anyhow::ensure!(b.len() as u64 == len, "the song's audio came incomplete");
            }
            anyhow::Ok(b.to_vec())
        };
        match got.await {
            Ok(b) => return Ok(b),
            // Refused: the same URL won't be taken a moment later.
            Err(e) if e.downcast_ref::<reqwest::Error>().and_then(|e| e.status()).is_some_and(|s| s.is_client_error()) => return Err(e),
            Err(e) => last = e,
        }
    }
    Err(last)
}

/// Fetch every URL in order, a few at once, telling `progress` how far it is (0 to 1).
async fn all(http: &reqwest::Client, parts: Vec<(String, Option<u64>)>, ua: &str, cancel: &AtomicBool, progress: &(dyn Fn(f64) + Send + Sync)) -> anyhow::Result<Vec<Vec<u8>>> {
    let total = parts.len().max(1);
    let mut out = Vec::with_capacity(total);
    let mut got = stream::iter(parts).map(|(url, len)| async move { get(http, &url, ua, len).await }).buffered(AT_ONCE);
    while let Some(part) = got.try_next().await? {
        anyhow::ensure!(!cancel.load(Relaxed), "cancelled");
        out.push(part);
        progress(out.len() as f64 / total as f64);
    }
    Ok(out)
}

/// An HLS audio segment without the ID3 timestamp it starts with: plain ADTS frames.
fn past_id3(b: &[u8]) -> &[u8] {
    if b.len() < 10 || &b[..3] != b"ID3" {
        return b;
    }
    let size = b[6..10].iter().fold(0usize, |n, &x| n << 7 | (x & 0x7f) as usize);
    b.get(10 + size..).unwrap_or_default()
}

/// Save the song of `p` as `<stem>.m4a` or `<stem>.aac`.
pub async fn save(http: &reqwest::Client, p: &Playback, stem: &Path, cancel: &AtomicBool, progress: &(dyn Fn(f64) + Send + Sync)) -> anyhow::Result<Saved> {
    let mut why = None;
    if let Some((url, size)) = &p.file {
        let parts = (0..size.div_ceil(PART)).map(|i| {
            let (a, b) = (i * PART, ((i + 1) * PART).min(*size) - 1);
            (format!("{url}&range={a}-{b}"), Some(b - a + 1))
        });
        match all(http, parts.collect(), p.user_agent, cancel, progress).await {
            Ok(parts) => {
                let data = parts.concat();
                // YouTube's fragmented layout shows twice its length in AVPlayer.
                let data = crate::m4a::unfragment(&data).unwrap_or(data);
                return write(stem, "m4a", &data).await;
            }
            Err(e) if cancel.load(Relaxed) => return Err(e),
            Err(e) => why = Some(e),
        }
    }
    let Some(playlist) = &p.hls else {
        return Err(why.unwrap_or_else(|| anyhow::anyhow!("YouTube gave no audio for this song")));
    };
    let urls = innertube::hls_segment_urls(http, playlist, p.user_agent).await?;
    let parts = all(http, urls.into_iter().map(|u| (u, None)).collect(), p.user_agent, cancel, progress).await?;
    let mut data = Vec::new();
    for s in &parts {
        // With a picture beside it (a signed-in stream), or the audio alone.
        if s.first() == Some(&0x47) { data.extend_from_slice(&crate::hls::unpack_audio(s)?) } else { data.extend_from_slice(past_id3(s)) }
    }
    anyhow::ensure!(data.len() > 2 && data[0] == 0xff && data[1] & 0xf0 == 0xf0, "the song's audio isn't in a form this app knows");
    write(stem, "aac", &data).await
}

/// Written beside its place first, so a file that's there is always whole.
async fn write(stem: &Path, ext: &'static str, data: &[u8]) -> anyhow::Result<Saved> {
    let to = stem.with_extension(ext);
    let part = stem.with_extension("part");
    tokio::fs::write(&part, data).await?;
    tokio::fs::rename(&part, &to).await?;
    Ok(Saved { ext, bytes: data.len() as u64 })
}

#[cfg(test)]
mod tests {
    use super::past_id3;

    #[test]
    fn a_segments_timestamp_is_dropped() {
        let mut seg = b"ID3\x04\0\0\0\0\x01\x02".to_vec();
        seg.extend([0; 130]);
        seg.extend([0xff, 0xf1, 7]);
        assert_eq!(past_id3(&seg), [0xff, 0xf1, 7]);
        assert_eq!(past_id3(&[0xff, 0xf1]), [0xff, 0xf1]);
        assert_eq!(past_id3(b"ID3\x04\0\0\0\0\x7f\x7f"), b"");
    }

    /// Against YouTube itself: `cargo test -- --ignored`. Both ways a song can come.
    #[tokio::test]
    #[ignore]
    async fn a_song_is_saved_from_the_file_and_from_hls() {
        let dir = std::env::temp_dir().join("aeri-core-test");
        std::fs::create_dir_all(&dir).unwrap();
        crate::init(&dir, "UTC", "en", "US");
        let p = crate::playback(crate::API.get().unwrap(), "w59ghjATu20").await.unwrap();
        let http = crate::proxy::http();
        let go = std::sync::atomic::AtomicBool::new(false);
        let segments = super::Playback { file: None, hls: p.hls.clone(), ..p };
        let a = super::save(&http, &segments, &dir.join("hls"), &go, &|_| ()).await.unwrap();
        assert_eq!(a.ext, "aac");
        // A file that's refused falls back to the segments.
        let refused = super::Playback { file: Some(("https://music.youtube.com/nothing-here?a=1".into(), 100)), hls: p.hls.clone(), ..p };
        assert_eq!(super::save(&http, &refused, &dir.join("refused"), &go, &|_| ()).await.unwrap().ext, "aac");
    }
}
