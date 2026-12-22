//! Direct InnerTube `/player` call using the visionOS client.
//!
//! As of Oct 2026 this client returns plain (unciphered) stream URLs that need neither
//! signature deobfuscation nor a PO token, and googlevideo serves every byte range for
//! them; the web clients' streams need a PO token or get cut off after 1 MiB, so this
//! is the path for everyone except signed-in Premium accounts (see `webmusic.rs`).
//! Some networks get a YouTube experiment that cuts this client's file URLs off at
//! 1 MiB too (Nov 2026); its HLS segments still play there (`hls_audio`, `hls.rs`).
//! Mirrors yt-dlp's `visionos` client definition; update together if YouTube changes it.

use serde_json::{Value, json};

use crate::locale::ENGLISH;

pub const UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
pub const IOS_PRODUCER_UA: &str = "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";

/// The audio format a stream is picked in.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Want {
    /// To play: whichever sounds best, Opus or AAC.
    Play,
    /// A download saved as .m4a: AAC only.
    Aac,
    /// A download saved as .opus: Opus first, AAC where the song has none.
    Opus,
}

pub struct Stream {
    pub url: String,
    pub size: u64,
    pub duration_ms: u64,
    /// dB above YouTube's -14 LUFS loudness target (positive = louder).
    pub loudness_db: Option<f32>,
    /// Opus in WebM; otherwise AAC in MP4.
    pub opus: bool,
    pub itag: u32,
    /// What the format's metadata gives as its bitrate (bps), average first.
    pub bitrate: Option<u64>,
}

/// A format's bitrate (bps) by its metadata: the average one where it gives that.
pub fn bitrate(format: &Value) -> Option<u64> {
    format["averageBitrate"].as_u64().or(format["bitrate"].as_u64()).filter(|&b| b > 0)
}

/// A format's loudness relative to YouTube's target, falling back to the track-level
/// figure in `playerConfig.audioConfig`.
pub fn loudness(resp: &Value, format: &Value) -> Option<f32> {
    format["loudnessDb"].as_f64().map(|v| v as f32).or_else(|| {
        let a = &resp["playerConfig"]["audioConfig"];
        let track = a["trackAbsoluteLoudnessLkfs"].as_f64().or_else(|| a["perceptualLoudnessDb"].as_f64())?;
        Some((track - a["loudnessTargetLkfs"].as_f64().unwrap_or(-14.0)) as f32)
    })
}

/// The audio format with `itag`, in the video's own language. A video with dubbed audio
/// lists each itag once for every language, the dubs first (Arabic leads, alphabetically).
/// The original track says so in its `xtags`; failing that, the default one.
pub fn audio_format(formats: &[Value], itag: u64) -> Option<&Value> {
    let same = || formats.iter().filter(move |f| f["itag"] == itag);
    same().find(|f| f["xtags"].as_str().is_some_and(is_original)).or_else(|| same().find(|f| f["audioTrack"]["audioIsDefault"] == true)).or_else(|| same().next())
}

/// `xtags` (URL-safe base64 of a protobuf of key/value pairs) holds `acont=original` for a
/// video's original audio track, where a dub has `acont=dubbed` or `acont=dubbed-auto`.
fn is_original(xtags: &str) -> bool {
    use base64::Engine;
    // The pair's key and value, each after its field tag and length.
    const PAIR: &[u8] = b"\x05acont\x12\x08original";
    base64::engine::general_purpose::URL_SAFE_NO_PAD.decode(xtags.trim_end_matches('=')).is_ok_and(|b| b.windows(PAIR.len()).any(|w| w == PAIR))
}

/// The Android VR client's queue for an album's playlist (`OLAK5uy_…`). Unlike the web
/// clients, which list a track's music video when it has one, it lists the album's songs.
/// Needs no sign-in or PO token. Mirrors Morphe's "Play albums songs" patch
/// (github.com/MorpheApp/morphe-patches, `PlaylistRequest.java`); update together.
pub async fn album_queue(http: &reqwest::Client, playlist_id: &str) -> anyhow::Result<Value> {
    const VERSION: &str = "1.73.21";
    let body = json!({
        "context": {"client": {
            "clientName": "ANDROID_VR",
            "clientVersion": VERSION,
            "deviceMake": "Pico",
            "deviceModel": "A8110",
            "osName": "Android",
            "osVersion": "10",
            "androidSdkVersion": 29,
            // English whatever Settings › Song info says, so the playlist's title says
            // "Album - …" (`album_songs` reads it).
            "hl": ENGLISH.hl,
            "gl": ENGLISH.gl,
        }},
        "playlistId": playlist_id,
        "contentCheckOk": true,
        "racyCheckOk": true,
    });
    Ok(http
        .post("https://youtubei.googleapis.com/youtubei/v1/next?prettyPrint=false")
        .header("User-Agent", format!("com.google.android.apps.youtube.vr.pico/{VERSION} (Linux; U; Android 10; A8110 Build/QKQ1) gzip"))
        .header("X-YouTube-Client-Name", "28")
        .header("X-YouTube-Client-Version", VERSION)
        .timeout(std::time::Duration::from_secs(8))
        .json(&body)
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?)
}

/// Opus (itag 251, about 130-160 kbps) when the song has it and `want` takes it, else AAC.
pub async fn audio_stream(http: &reqwest::Client, video_id: &str, visitor_data: &str, want: Want) -> anyhow::Result<Stream> {
    let resp = player_with(http, video_id, visitor_data, &VISIONOS).await?;
    pick_audio(&resp, video_id, want, "visionOS")
}

/// [`audio_stream`] as iOS Producer, for a Made for Kids song (see [`IOS_PRODUCER`]).
pub async fn ios_producer_audio_stream(http: &reqwest::Client, video_id: &str, visitor_data: &str) -> anyhow::Result<Stream> {
    let resp = player_with(http, video_id, visitor_data, &IOS_PRODUCER).await?;
    pick_audio(&resp, video_id, Want::Aac, "iOS Producer")
}

fn pick_audio(resp: &Value, video_id: &str, want: Want, client_label: &str) -> anyhow::Result<Stream> {
    // Opus in WebM (251) when it's wanted; AAC-LC in MP4 (140), HE-AAC (139) as fallbacks.
    let formats = resp["streamingData"]["adaptiveFormats"].as_array().map(Vec::as_slice).unwrap_or_default();
    let itags: &[u64] = if want == Want::Aac { &[140, 139] } else { &[251, 140, 139] };
    itags
        .iter()
        .find_map(|itag| {
            let f = audio_format(formats, *itag)?;
            log::info!("{client_label}: {video_id} itag {itag} ({} kbps)", f["averageBitrate"].as_u64().or(f["bitrate"].as_u64()).unwrap_or(0) / 1000);
            Some(Stream {
                url: f["url"].as_str()?.to_owned(),
                size: f["contentLength"].as_str()?.parse().ok()?,
                duration_ms: f["approxDurationMs"].as_str().and_then(|d| d.parse().ok()).unwrap_or(0),
                loudness_db: loudness(resp, f),
                opus: *itag == 251,
                itag: *itag as u32,
                bitrate: bitrate(f),
            })
        })
        .ok_or_else(|| anyhow::anyhow!("no audio stream in {client_label} player response"))
}

/// The AAC stream as HLS segments: what plays where YouTube cuts the visionOS player's
/// progressive URLs off at 1 MiB without a PO token (see `hls.rs`).
pub struct HlsStream {
    /// Each segment's start (s) and URL.
    pub segments: Vec<(f64, String)>,
    pub duration_ms: u64,
    pub loudness_db: Option<f32>,
}

/// HLS audio: itag 234, the AAC-LC of itag 140. (233, HE-AAC, needs SBR, which
/// Symphonia's decoder doesn't do.)
pub async fn hls_audio(http: &reqwest::Client, video_id: &str, visitor_data: &str) -> anyhow::Result<HlsStream> {
    let resp = player(http, video_id, visitor_data).await?;
    let master_url = resp["streamingData"]["hlsManifestUrl"].as_str().ok_or_else(|| anyhow::anyhow!("no HLS manifest in visionOS player response"))?;
    let get = |url: String| async move {
        let r = http.get(url).header("User-Agent", UA).timeout(std::time::Duration::from_secs(8)).send().await?.error_for_status()?;
        anyhow::Ok(r.text().await?)
    };
    let formats = resp["streamingData"]["adaptiveFormats"].as_array().map(Vec::as_slice).unwrap_or_default();
    let aac = audio_format(formats, 140);
    let track = aac.and_then(|f| f["audioTrack"]["id"].as_str());
    let master = get(master_url.to_owned()).await?;
    let media_url = hls_audio_playlist(&master, "234", track).ok_or_else(|| anyhow::anyhow!("no AAC audio (234) in the HLS manifest"))?;
    let (segments, listed) = hls_segments(&get(media_url).await?);
    anyhow::ensure!(!segments.is_empty(), "empty HLS audio playlist");
    let duration_ms = aac.and_then(|f| f["approxDurationMs"].as_str()?.parse().ok()).unwrap_or((listed * 1000.0) as u64);
    log::info!("visionOS: {video_id} HLS itag 234 ({} segments)", segments.len());
    Ok(HlsStream { segments, duration_ms, loudness_db: loudness(&resp, aac.unwrap_or(&Value::Null)) })
}

/// The URI of an HLS master playlist's audio rendition in `group`: the one of `track`
/// (an `audioTrack` id, see [`audio_format`]) when the video has dubs, which the group
/// lists too, and none of them marked default.
fn hls_audio_playlist(master: &str, group: &str, track: Option<&str>) -> Option<String> {
    let group = format!("GROUP-ID=\"{group}\"");
    // A rendition without a URI plays from the video variants: of no use here.
    let renditions = || master.lines().filter(|l| l.starts_with("#EXT-X-MEDIA:") && l.contains("TYPE=AUDIO") && l.contains(&group) && l.contains("URI=\""));
    let wanted = track.map(|t| format!("YT-EXT-AUDIO-CONTENT-ID=\"{t}\""));
    let l = wanted.and_then(|w| renditions().find(|l| l.contains(&w))).or_else(|| renditions().next())?;
    let uri = &l[l.find("URI=\"")? + 5..];
    Some(uri[..uri.find('"')?].to_owned())
}

/// A media playlist's segments, each one's start (s, the `#EXTINF` durations before it)
/// and URL, and their length in all.
fn hls_segments(media: &str) -> (Vec<(f64, String)>, f64) {
    let (mut out, mut at, mut dur) = (Vec::new(), 0.0, 0.0);
    for line in media.lines().map(str::trim) {
        if let Some(d) = line.strip_prefix("#EXTINF:") {
            dur = d.split(',').next().and_then(|d| d.trim().parse().ok()).unwrap_or(0.0);
        } else if !line.is_empty() && !line.starts_with('#') {
            out.push((at, line.to_owned()));
            at += dur;
            dur = 0.0;
        }
    }
    (out, at)
}

/// A video's H.264 in fragmented MP4, the only video this app decodes.
#[derive(Clone, Debug, PartialEq)]
pub struct VideoStream {
    pub url: String,
    pub itag: u32,
    /// Bytes in the whole file, when the player says.
    pub size: Option<u64>,
    pub width: u32,
    pub height: u32,
    /// Last byte of the header.
    pub init_end: u64,
    /// First and last byte of the fragment index.
    pub index: (u64, u64),
    /// The one its URL was made for.
    pub user_agent: String,
    /// The player's HLS master playlist, where the file's URL is refused partway (see
    /// [`hls_video`]); `None` for a stream from elsewhere.
    pub hls: Option<String>,
}

/// The player plays the video, but has no H.264 of it.
#[derive(Debug)]
pub struct NoH264;

impl std::fmt::Display for NoH264 {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("no H.264 video in visionOS player response")
    }
}

impl std::error::Error for NoH264 {}

/// The best of `formats` at most `max_height` tall. Of two as tall, the lower frame rate:
/// a 60 fps video takes twice the decoding, which 720p already can't keep up with.
fn pick_video(formats: &[Value], max_height: u64) -> Option<VideoStream> {
    let range = |v: &Value| Some((v["start"].as_str()?.parse().ok()?, v["end"].as_str()?.parse().ok()?));
    formats
        .iter()
        .filter(|f| f["mimeType"].as_str().is_some_and(|m| m.starts_with("video/mp4") && m.contains("avc1")))
        .filter(|f| f["height"].as_u64().is_some_and(|h| h <= max_height))
        .max_by_key(|f| (f["height"].as_u64(), std::cmp::Reverse(f["fps"].as_u64())))
        .and_then(|f| {
            let (_, init_end) = range(&f["initRange"])?;
            Some(VideoStream { url: f["url"].as_str()?.to_owned(), itag: f["itag"].as_u64()? as u32, size: f["contentLength"].as_str().and_then(|n| n.parse().ok()), width: f["width"].as_u64()? as u32, height: f["height"].as_u64()? as u32, init_end, index: range(&f["indexRange"])?, user_agent: UA.to_owned(), hls: None })
        })
}

pub async fn video_stream(http: &reqwest::Client, video_id: &str, visitor_data: &str, max_height: u64) -> anyhow::Result<VideoStream> {
    // Its errors go to the log, which no URL of a video's does.
    let resp = player(http, video_id, visitor_data).await.map_err(|e| match e.downcast::<reqwest::Error>() {
        Ok(e) => e.without_url().into(),
        Err(e) => e,
    })?;
    let formats = resp["streamingData"]["adaptiveFormats"].as_array().map(Vec::as_slice).unwrap_or_default();
    let mut stream = pick_video(formats, max_height).ok_or(NoH264)?;
    stream.hls = resp["streamingData"]["hlsManifestUrl"].as_str().map(str::to_owned);
    Ok(stream)
}

/// The video's H.264 as HLS segments, each one's start (s) and URL: what plays where
/// YouTube refuses the file's URL past its first minute or so. The variant as tall as the
/// file (`height`), whose segments are the file's fragments, or else the tallest under it.
pub async fn hls_video(http: &reqwest::Client, master_url: &str, user_agent: &str, height: u32) -> anyhow::Result<Vec<(f64, String)>> {
    let get = |url: String| async move {
        let r = http.get(url).header("User-Agent", user_agent).timeout(std::time::Duration::from_secs(8)).send().await.and_then(reqwest::Response::error_for_status).map_err(reqwest::Error::without_url)?;
        let base = r.url().clone();
        anyhow::Ok((base, r.text().await.map_err(reqwest::Error::without_url)?))
    };
    let (base, master) = get(master_url.to_owned()).await?;
    let (uri, tall) = hls_video_variant(&master, height).ok_or_else(|| anyhow::anyhow!("no H.264 video in the HLS manifest"))?;
    let (base, media) = get(base.join(&uri)?.into()).await?;
    let playlist = crate::hls::media_playlist(&base, &media)?;
    log::info!("video: HLS {tall}p, {} segments", playlist.segments.len());
    Ok(playlist.segments)
}

/// The URI of the H.264 variant in an HLS master playlist that's `height` tall, or else the
/// tallest under it; of two as tall, the lower frame rate (as [`pick_video`]). With its height.
fn hls_video_variant(master: &str, height: u32) -> Option<(String, u32)> {
    let attr = |l: &str, name: &str| {
        let v = &l[l.find(&format!("{name}="))? + name.len() + 1..];
        Some(v.split(',').next()?.trim_matches('"').to_owned())
    };
    let mut lines = master.lines().map(str::trim);
    let mut best: Option<(u32, std::cmp::Reverse<u32>, String)> = None;
    while let Some(l) = lines.next() {
        let Some(inf) = l.strip_prefix("#EXT-X-STREAM-INF:") else { continue };
        let Some(uri) = lines.next().filter(|u| !u.is_empty() && !u.starts_with('#')) else { continue };
        // CODECS lists the audio after a comma inside its quotes.
        let codecs = inf.find("CODECS=\"").map(|at| &inf[at + 8..]).and_then(|c| c.split('"').next()).unwrap_or_default();
        if !codecs.split(',').any(|c| c.starts_with("avc1")) {
            continue;
        }
        let Some(h) = attr(inf, "RESOLUTION").and_then(|r| r.split_once('x')?.1.parse::<u32>().ok()).filter(|&h| h <= height) else { continue };
        let fps = attr(inf, "FRAME-RATE").and_then(|f| f.parse::<f64>().ok()).map_or(0, |f| f.round() as u32);
        // The file's own height first, then the tallest; of the same, the lower frame rate.
        let key = (if h == height { u32::MAX } else { h }, std::cmp::Reverse(fps));
        if best.as_ref().is_none_or(|(bh, bf, _)| key > (*bh, *bf)) {
            best = Some((key.0, key.1, uri.to_owned()));
        }
    }
    best.map(|(h, _, uri)| (uri, if h == u32::MAX { height } else { h }))
}

/// A client the player is asked as, with the profile yt-dlp uses for it
/// (`yt_dlp/extractor/youtube/_base.py`).
struct Client {
    name: &'static str,
    /// `X-YouTube-Client-Name`.
    id: &'static str,
    version: &'static str,
    ua: &'static str,
    model: &'static str,
    os: &'static str,
    os_version: &'static str,
}

const VISIONOS: Client = Client { name: "VISIONOS", id: "101", version: "1.02", ua: UA, model: "RealityDevice17,1", os: "visionOS", os_version: "26.5.23O471" };

/// What plays Made for Kids songs, which visionOS says aren't available (#497): direct
/// AAC files, with no PO token or cipher.
const IOS_PRODUCER: Client = Client { name: "IOS_PRODUCER", id: "92", version: "0.147.945", ua: IOS_PRODUCER_UA, model: "iPhone16,2", os: "iPhone", os_version: "18.3.2.22D82" };

async fn player(http: &reqwest::Client, video_id: &str, visitor_data: &str) -> anyhow::Result<Value> {
    player_with(http, video_id, visitor_data, &VISIONOS).await
}

async fn player_with(http: &reqwest::Client, video_id: &str, visitor_data: &str, client: &Client) -> anyhow::Result<Value> {
    let body = json!({
        "context": {"client": {
            "clientName": client.name,
            "clientVersion": client.version,
            "deviceMake": "Apple",
            "deviceModel": client.model,
            "userAgent": client.ua,
            "osName": client.os,
            "osVersion": client.os_version,
            // English: why a song can't play is matched as English text (`ui::responses`).
            "hl": ENGLISH.hl,
            "gl": ENGLISH.gl,
            "visitorData": visitor_data,
        }},
        "videoId": video_id,
        "contentCheckOk": true,
        "racyCheckOk": true,
    });
    let resp: Value = http
        .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        .header("User-Agent", client.ua)
        .header("X-YouTube-Client-Name", client.id)
        .header("X-YouTube-Client-Version", client.version)
        .header("X-Goog-Visitor-Id", visitor_data)
        .header("Origin", "https://www.youtube.com")
        .timeout(std::time::Duration::from_secs(8))
        .json(&body)
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;

    let status = &resp["playabilityStatus"];
    if status["status"] != "OK" {
        return Err(Refused {
            status: status["status"].as_str().unwrap_or("UNPLAYABLE").to_owned(),
            reason: status["reason"].as_str().unwrap_or("no reason given").to_owned(),
        }
        .into());
    }
    Ok(resp)
}

/// The player's `playabilityStatus` when it won't play the video: `status` is
/// LOGIN_REQUIRED, UNPLAYABLE, ERROR and so on, `reason` the words it gives.
#[derive(Debug)]
pub struct Refused {
    pub status: String,
    pub reason: String,
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.status, self.reason)
    }
}

impl std::error::Error for Refused {}


// ---- Added for the iPhone app -------------------------------------------------

/// Everything the app needs to play or save a song, from one player answer.
pub struct Playback {
    /// The AAC audio's own HLS playlist, which AVPlayer plays as it is.
    pub hls: Option<String>,
    /// The AAC file (fragmented MP4), and its size.
    pub file: Option<(String, u64)>,
    pub duration_ms: u64,
    pub loudness_db: Option<f32>,
    pub user_agent: &'static str,
}

/// A song's AAC audio, as visionOS, or as iOS Producer where that says it's unavailable.
pub async fn playback(http: &reqwest::Client, video_id: &str, visitor_data: &str) -> anyhow::Result<Playback> {
    let (resp, client) = match player_with(http, video_id, visitor_data, &VISIONOS).await {
        Ok(r) => (r, &VISIONOS),
        Err(e) if e.is::<Refused>() => match player_with(http, video_id, visitor_data, &IOS_PRODUCER).await {
            Ok(r) => (r, &IOS_PRODUCER),
            Err(_) => return Err(e),
        },
        Err(e) => return Err(e),
    };
    let formats = resp["streamingData"]["adaptiveFormats"].as_array().map(Vec::as_slice).unwrap_or_default();
    let aac = audio_format(formats, 140).or_else(|| audio_format(formats, 139));
    let file = aac.and_then(|f| Some((f["url"].as_str()?.to_owned(), f["contentLength"].as_str()?.parse().ok()?)));
    let mut hls = None;
    if let Some(master_url) = resp["streamingData"]["hlsManifestUrl"].as_str() {
        let got = async {
            let r = http.get(master_url).header("User-Agent", client.ua).timeout(std::time::Duration::from_secs(8)).send().await?.error_for_status()?;
            anyhow::Ok(r.text().await?)
        };
        match got.await {
            Ok(master) => hls = hls_audio_playlist(&master, "234", aac.and_then(|f| f["audioTrack"]["id"].as_str())),
            Err(e) if file.is_none() => return Err(e),
            Err(_) => log::warn!("{video_id}: no HLS playlist"),
        }
    }
    anyhow::ensure!(hls.is_some() || file.is_some(), "YouTube gave no audio for this song");
    let duration_ms = aac.and_then(|f| f["approxDurationMs"].as_str()?.parse().ok())
        .or_else(|| resp["videoDetails"]["lengthSeconds"].as_str()?.parse::<u64>().ok().map(|s| s * 1000))
        .unwrap_or(0);
    Ok(Playback { hls, file, duration_ms, loudness_db: loudness(&resp, aac.unwrap_or(&Value::Null)), user_agent: client.ua })
}

/// The segments' URLs of an HLS audio playlist, in order.
pub async fn hls_segment_urls(http: &reqwest::Client, playlist: &str, user_agent: &str) -> anyhow::Result<Vec<String>> {
    let text = http.get(playlist).header("User-Agent", user_agent).timeout(std::time::Duration::from_secs(8)).send().await?.error_for_status()?.text().await?;
    let urls: Vec<String> = hls_segments(&text).0.into_iter().map(|(_, url)| url).collect();
    anyhow::ensure!(!urls.is_empty(), "empty audio playlist");
    Ok(urls)
}

/// The AAC audio of a master playlist that may have it only with a picture: the audio on
/// its own (234), else the smallest video whose sound is AAC-LC.
pub fn audio_or_smallest(master: &str) -> Option<String> {
    if let Some(u) = hls_audio_playlist(master, "234", None) {
        return Some(u);
    }
    let mut lines = master.lines().map(str::trim);
    let mut best: Option<(u64, String)> = None;
    while let Some(l) = lines.next() {
        let Some(inf) = l.strip_prefix("#EXT-X-STREAM-INF:") else { continue };
        let Some(uri) = lines.next().filter(|u| !u.is_empty() && !u.starts_with('#')) else { continue };
        let bandwidth = inf.split([',', ':']).find_map(|a| a.strip_prefix("BANDWIDTH=")?.parse().ok()).unwrap_or(u64::MAX);
        if inf.contains("mp4a.40.2") && best.as_ref().is_none_or(|b| bandwidth < b.0) {
            best = Some((bandwidth, uri.to_owned()));
        }
    }
    best.map(|b| b.1)
}
