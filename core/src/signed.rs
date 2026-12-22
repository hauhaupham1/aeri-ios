//! Songs only a signed-in account may play: age-restricted ones and Premium-only ones, as
//! the account they're asked by is allowed to.

use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::innertube::{self, Playback, Refused, Want};
use crate::jsc::Solver;
use crate::webmusic::{self, Session};

pub static SOLVER: OnceLock<Solver> = OnceLock::new();

const YOUTUBE: &str = "https://www.youtube.com";
/// yt-dlp's `web_safari` client, whose streams come as HLS; update together.
const SAFARI_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)";
const SAFARI_VERSION: &str = "2.20260708.00.00";

/// Whether the account has Premium, checked now and then.
pub async fn premium(session: &Session) -> bool {
    static KNOWN: Mutex<Option<(String, bool, Instant)>> = Mutex::new(None);
    let key = session.cache_id().to_owned();
    if let Some((k, p, at)) = &*KNOWN.lock().unwrap()
        && *k == key
        && at.elapsed() < Duration::from_secs(6 * 3600)
    {
        return *p;
    }
    match session.premium(&crate::proxy::http()).await {
        Ok(p) => {
            *KNOWN.lock().unwrap() = Some((key, p.is_some(), Instant::now()));
            p.is_some()
        }
        Err(e) => {
            log::warn!("Premium check failed: {e:#}");
            false
        }
    }
}

/// The song as the signed-in account plays it.
pub async fn playback(session: &Arc<Session>, video_id: &str) -> anyhow::Result<Playback> {
    let http = crate::proxy::http();
    let solver = SOLVER.get().ok_or_else(|| anyhow::anyhow!("not set up"))?;
    let mut why = None;
    if premium(session).await {
        match session.audio_stream(&http, solver, video_id, Want::Aac).await {
            Ok(webmusic::Audio::YouTube(s)) => {
                return Ok(Playback { hls: None, file: Some((s.url, s.size)), duration_ms: s.duration_ms, loudness_db: s.loudness_db, user_agent: webmusic::UA });
            }
            Ok(webmusic::Audio::Feed(_)) => anyhow::bail!("Podcasts from other sites aren't supported yet"),
            Err(e) => why = Some(e),
        }
    }
    match safari(session, solver, video_id).await {
        Ok(p) => Ok(p),
        Err(e) => Err(why.unwrap_or(e)),
    }
}

/// The HLS stream youtube.com gives Safari.
async fn safari(session: &Session, solver: &Solver, video_id: &str) -> anyhow::Result<Playback> {
    let http = crate::proxy::http();
    let player = solver.player(&http).await?;
    let mut req = http
        .post(format!("{YOUTUBE}/youtubei/v1/player?prettyPrint=false"))
        .header("User-Agent", SAFARI_UA)
        .header("X-YouTube-Client-Name", "1")
        .header("X-YouTube-Client-Version", SAFARI_VERSION)
        .header("Origin", YOUTUBE)
        .header("X-Origin", YOUTUBE);
    if let Some(v) = &session.visitor_data {
        req = req.header("X-Goog-Visitor-Id", v);
    }
    let body = json!({
        "context": {"client": {"clientName": "WEB", "clientVersion": SAFARI_VERSION, "userAgent": SAFARI_UA, "hl": "en", "gl": "US"}},
        "videoId": video_id,
        "playbackContext": {"contentPlaybackContext": {"html5Preference": "HTML5_PREF_WANTS", "signatureTimestamp": player.sts}},
        "contentCheckOk": true,
        "racyCheckOk": true,
    });
    let resp = session.sign(req, YOUTUBE)?.timeout(Duration::from_secs(12)).json(&body).send().await?;
    session.note_replaced(resp.headers());
    let resp: Value = resp.error_for_status()?.json().await?;
    let status = &resp["playabilityStatus"];
    if status["status"] != "OK" {
        return Err(Refused { status: status["status"].as_str().unwrap_or("UNPLAYABLE").into(), reason: status["reason"].as_str().unwrap_or("YouTube won't play this song").into() }.into());
    }
    let master = resp["streamingData"]["hlsManifestUrl"].as_str().ok_or_else(|| anyhow::anyhow!("YouTube only plays this song in its own apps on this account"))?;
    // The stream's throttling challenge is a part of the address's path.
    let master = match challenge(master) {
        Some(n) => {
            let (solved, _) = solver.solve(&player, Some(n.to_owned()), None).await?;
            master.replace(&format!("/n/{n}/"), &format!("/n/{}/", solved.as_deref().unwrap_or(n)))
        }
        None => master.to_owned(),
    };
    let text = http.get(&master).header("User-Agent", SAFARI_UA).timeout(Duration::from_secs(10)).send().await?.error_for_status()?.text().await?;
    let hls = innertube::audio_or_smallest(&text).ok_or_else(|| anyhow::anyhow!("no audio this app plays in YouTube's stream"))?;
    let seconds = resp["videoDetails"]["lengthSeconds"].as_str().and_then(|s| s.parse::<u64>().ok()).unwrap_or(0);
    let loudness_db = innertube::loudness(&resp, &Value::Null);
    Ok(Playback { hls: Some(hls), file: None, duration_ms: seconds * 1000, loudness_db, user_agent: SAFARI_UA })
}

fn challenge(url: &str) -> Option<&str> {
    url.split_once("/n/")?.1.split('/').next().filter(|n| !n.is_empty())
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_challenge_is_in_the_path() {
        assert_eq!(super::challenge("https://m/api/manifest/hls_variant/id/x/n/AbC-1/file/index.m3u8"), Some("AbC-1"));
        assert_eq!(super::challenge("https://m/api/index.m3u8"), None);
    }

    #[test]
    fn the_smallest_picture_with_good_sound() {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100,CODECS=\"avc1.4D,mp4a.40.5\"\nhttps://a\n#EXT-X-STREAM-INF:BANDWIDTH=900,CODECS=\"avc1.4D,mp4a.40.2\"\nhttps://c\n#EXT-X-STREAM-INF:BANDWIDTH=300,CODECS=\"avc1.4D,mp4a.40.2\"\nhttps://b\n";
        assert_eq!(crate::innertube::audio_or_smallest(master).as_deref(), Some("https://b"));
    }

    /// YouTube's current player, prepared and solved with: `cargo test -- --ignored`.
    #[tokio::test]
    #[ignore]
    async fn the_solver_reads_todays_player() {
        let dir = std::env::temp_dir().join("aeri-solver-test");
        let s = super::Solver::new(&dir);
        let http = crate::proxy::http();
        let p = s.player(&http).await.unwrap();
        let (n, sig) = s.solve(&p, Some("abcdefghijklmnop".into()), Some("AOq0QJ8wRgIhAKtest0123456789abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789=".into())).await.unwrap();
        println!("{n:?} {sig:?}");
        assert!(n.is_some_and(|n| n != "abcdefghijklmnop") && sig.is_some());
    }
}
