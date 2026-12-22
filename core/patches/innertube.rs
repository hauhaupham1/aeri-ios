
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
