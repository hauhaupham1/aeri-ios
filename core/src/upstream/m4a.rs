//! YouTube's AAC comes as fragmented MP4 (DASH): the samples in many `moof` + `mdat`
//! pairs, with their sizes in each `moof` rather than in `moov`. Windows' own player
//! and Explorer can't read that (it won't play, and shows 0 kbps), so a downloaded song
//! is laid out as a plain .m4a instead: `moov` listing every sample, then one `mdat`.
//! The audio itself isn't touched.

use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use crate::video::{be32, be64, boxes, find};

/// The most samples a chunk of the plain file has: 32 of 1024 is under a second. A
/// fragment's run is 10 s (about 430), and players that read a chunk at a time
/// (some bots, car and older players) stutter at each one's edge.
const MAX_CHUNK: usize = 32;

/// A run of samples that sit together in the file: one `trun`'s.
struct Chunk {
    /// Where its first sample starts in the fragmented file.
    at: usize,
    sizes: Vec<u32>,
}

/// `data` laid out as a plain MP4, or None when it isn't fragmented, or isn't laid out
/// the way YouTube's files are (one audio track, all of it there).
pub fn unfragment(data: &[u8]) -> Option<Vec<u8>> {
    let (mut moov, mut at, mut moofs, mut mdats) = (None, 0, Vec::new(), Vec::new());
    for (kind, body) in boxes(data) {
        match kind {
            b"moov" => moov = Some(body),
            b"moof" => moofs.push((at, body)),
            b"mdat" => mdats.push(at + 8..at + 8 + body.len()),
            _ => {}
        }
        at += body.len() + 8;
    }
    // A box that runs past the end (or a 64-bit one, which YouTube's never are).
    if at != data.len() || moofs.is_empty() {
        return None;
    }
    let moov = moov?;
    // Samples in `moov` as well as in the fragments: not one of YouTube's.
    if be32(find(moov, &["trak", "mdia", "minf", "stbl", "stsz"])?, 8)? != 0 {
        return None;
    }
    let (mut chunks, mut durations) = (Vec::new(), Vec::new());
    for (at, moof) in moofs {
        fragment(at, moof, moov, &mut chunks, &mut durations)?;
    }
    // Each run's samples in one `mdat`: an offset into anything else isn't audio.
    let len = |c: &Chunk| c.sizes.iter().map(|&s| s as usize).sum::<usize>();
    if chunks.is_empty() || !chunks.iter().all(|c| mdats.iter().any(|m| m.start <= c.at && c.at + len(c) <= m.end)) {
        return None;
    }
    // Cut into short chunks; the bytes stay where they are, one after another.
    let chunks: Vec<Chunk> = chunks
        .into_iter()
        .flat_map(|c| {
            let mut at = c.at;
            c.sizes
                .chunks(MAX_CHUNK)
                .map(|sizes| {
                    let piece = Chunk { at, sizes: sizes.to_vec() };
                    at += len(&piece);
                    piece
                })
                .collect::<Vec<_>>()
        })
        .collect();
    let mdat_len: usize = chunks.iter().map(len).sum();
    let media_duration: u64 = durations.iter().map(|&d| d as u64).sum();
    let ftyp = mp4_box(b"ftyp", b"M4A \0\0\0\0M4A mp42isom");
    // Offsets in the sample table count from the file's start, after `moov`.
    let moov_len = plain_moov(moov, &chunks, &durations, media_duration, 0)?.len();
    let base = u32::try_from(ftyp.len() + moov_len + 8).ok()?;
    // Under 2 GiB, so the cover and lyrics tags, which grow `moov` and move every chunk
    // along, keep the offsets within `stco`'s 32 bits.
    if base as usize + mdat_len > i32::MAX as usize {
        return None;
    }
    let moov = plain_moov(moov, &chunks, &durations, media_duration, base)?;
    let mut out = Vec::with_capacity(ftyp.len() + moov.len() + 8 + mdat_len);
    out.extend_from_slice(&ftyp);
    out.extend_from_slice(&moov);
    out.extend_from_slice(&((mdat_len + 8) as u32).to_be_bytes());
    out.extend_from_slice(b"mdat");
    for c in &chunks {
        out.extend_from_slice(&data[c.at..c.at + len(c)]);
    }
    Some(out)
}

/// Whether the file at `path` is a fragmented MP4: has a `moof`. Reads only the boxes'
/// headers.
pub fn is_fragmented(path: &Path) -> std::io::Result<bool> {
    let mut f = std::fs::File::open(path)?;
    let len = f.metadata()?.len();
    let mut at = 0u64;
    while at.saturating_add(8) <= len {
        let mut head = [0; 16];
        f.seek(SeekFrom::Start(at))?;
        f.read_exact(&mut head[..8])?;
        if &head[4..8] == b"moof" {
            return Ok(true);
        }
        let size = match u32::from_be_bytes(head[..4].try_into().unwrap()) {
            0 => return Ok(false),
            1 => {
                f.read_exact(&mut head[8..])?;
                u64::from_be_bytes(head[8..].try_into().unwrap())
            }
            n => n as u64,
        };
        if size < 8 {
            return Ok(false);
        }
        at = at.saturating_add(size);
    }
    Ok(false)
}

/// The samples of the fragment `moof` (at `moof_at` in the file), as chunks.
fn fragment(moof_at: usize, moof: &[u8], moov: &[u8], chunks: &mut Vec<Chunk>, durations: &mut Vec<u32>) -> Option<()> {
    let trex = find(moov, &["mvex", "trex"])?;
    // One sample description, the one `stsc` names.
    if be32(trex, 8)? != 1 {
        return None;
    }
    // Starts where the fragments before it end: no gap the sample table can't keep.
    if let Some(tfdt) = find(moof, &["traf", "tfdt"]) {
        let start = if tfdt.first() == Some(&1) { be64(tfdt, 4)? } else { be32(tfdt, 4)? as u64 };
        if start != durations.iter().map(|&d| d as u64).sum::<u64>() {
            return None;
        }
    }
    let mut trafs = boxes(moof).filter(|(k, _)| *k == b"traf");
    let traf = trafs.next()?.1;
    if trafs.next().is_some() {
        return None;
    }
    let tfhd = find(traf, &["tfhd"])?;
    let flags = be32(tfhd, 0)? & 0xff_ffff;
    if be32(tfhd, 4)? != be32(trex, 4)? {
        return None;
    }
    let mut o = 8;
    let mut field = |on: bool, len: usize| -> Option<Option<u64>> {
        if !on {
            return Some(None);
        }
        let v = if len == 8 { be64(tfhd, o)? } else { be32(tfhd, o)? as u64 };
        o += len;
        Some(Some(v))
    };
    // Without a base offset, offsets count from the `moof` (as YouTube's say they do).
    let base = field(flags & 0x1 != 0, 8)?.map_or(Some(moof_at), |b| usize::try_from(b).ok())?;
    if field(flags & 0x2 != 0, 4)?.is_some_and(|d| d != 1) {
        return None;
    }
    let default_duration = field(flags & 0x8 != 0, 4)?.map_or(be32(trex, 12)?, |d| d as u32);
    let mut next = base;
    for (_, trun) in boxes(traf).filter(|(k, _)| *k == b"trun") {
        let flags = be32(trun, 0)? & 0xff_ffff;
        // Composition offsets are video's, never audio's; each sample's size is given in
        // YouTube's, so `count` is no more than there are sizes for.
        if flags & 0x800 != 0 || flags & 0x200 == 0 {
            return None;
        }
        let count = be32(trun, 4)? as usize;
        let mut o = 8;
        if flags & 0x1 != 0 {
            next = base.checked_add_signed(be32(trun, o)? as i32 as isize)?;
            o += 4;
        }
        if flags & 0x4 != 0 {
            o += 4;
        }
        let record = 4 * (flags & 0x700).count_ones() as usize;
        if o + count.checked_mul(record)? > trun.len() {
            return None;
        }
        if count == 0 {
            continue;
        }
        let mut sizes = Vec::with_capacity(count);
        for _ in 0..count {
            let mut take = |on: bool, default: u32| -> Option<u32> {
                if !on {
                    return Some(default);
                }
                o += 4;
                be32(trun, o - 4)
            };
            durations.push(take(flags & 0x100 != 0, default_duration)?);
            sizes.push(take(true, 0)?);
            take(flags & 0x400 != 0, 0)?;
        }
        let len: usize = sizes.iter().map(|&s| s as usize).sum();
        chunks.push(Chunk { at: next, sizes });
        next = next.checked_add(len)?;
    }
    Some(())
}

/// `moov` without its fragments' defaults (`mvex`), its track's sample table listing
/// every sample, their chunks starting `base` bytes into the file.
fn plain_moov(moov: &[u8], chunks: &[Chunk], durations: &[u32], media_duration: u64, base: u32) -> Option<Vec<u8>> {
    if boxes(moov).filter(|(k, _)| *k == b"trak").count() != 1 {
        return None;
    }
    let stbl = |stbl: &[u8]| {
        let stsd = find(stbl, &["stsd"])?;
        Some([mp4_box(b"stsd", stsd), stts(durations), stsc(chunks), stsz(chunks), stco(chunks, base)].concat())
    };
    let minf = |minf: &[u8]| rebuild(minf, |kind, body| Some(Some(if kind == b"stbl" { mp4_box(b"stbl", &stbl(body)?) } else { mp4_box(kind, body) })));
    let mdia = |mdia: &[u8]| {
        rebuild(mdia, |kind, body| {
            Some(Some(match kind {
                b"mdhd" => mp4_box(b"mdhd", &with_duration(body, media_duration)?),
                b"minf" => mp4_box(b"minf", &minf(body)?),
                _ => mp4_box(kind, body),
            }))
        })
    };
    // `mdia` last: its sample table is what grows, and playback looks for the edit list
    // (`edts`) in the file's first 64 KB.
    let trak = |trak: &[u8]| {
        let mut media = None;
        let mut out = rebuild(trak, |kind, body| {
            Some(match kind {
                b"mdia" => {
                    media = Some(mp4_box(b"mdia", &mdia(body)?));
                    None
                }
                _ => Some(mp4_box(kind, body)),
            })
        })?;
        out.extend_from_slice(&media?);
        Some(out)
    };
    let body = rebuild(moov, |kind, body| {
        Some(match kind {
            b"mvex" => None,
            b"trak" => Some(mp4_box(b"trak", &trak(body)?)),
            _ => Some(mp4_box(kind, body)),
        })
    })?;
    Some(mp4_box(b"moov", &body))
}

/// `body`'s boxes, each as `f` has it: `Some(None)` drops it, `None` gives up, as it
/// does on a box it can't read (one that would be lost).
fn rebuild(body: &[u8], mut f: impl FnMut(&[u8], &[u8]) -> Option<Option<Vec<u8>>>) -> Option<Vec<u8>> {
    let (mut out, mut read) = (Vec::with_capacity(body.len()), 0);
    for (kind, inner) in boxes(body) {
        read += inner.len() + 8;
        if let Some(b) = f(kind, inner)? {
            out.extend_from_slice(&b);
        }
    }
    (read == body.len()).then_some(out)
}

/// An `mdhd` that says the track lasts `duration` (in its own timescale): the samples'
/// sum, which a fragmented file's needn't be.
fn with_duration(mdhd: &[u8], duration: u64) -> Option<Vec<u8>> {
    let mut b = mdhd.to_vec();
    match b.first()? {
        // All ones is "unknown".
        0 if b.len() >= 20 && duration < u32::MAX as u64 => b[16..20].copy_from_slice(&(duration as u32).to_be_bytes()),
        1 if b.len() >= 32 => b[24..32].copy_from_slice(&duration.to_be_bytes()),
        _ => return None,
    }
    Some(b)
}

fn mp4_box(kind: &[u8], body: &[u8]) -> Vec<u8> {
    let mut b = Vec::with_capacity(body.len() + 8);
    b.extend_from_slice(&(body.len() as u32 + 8).to_be_bytes());
    b.extend_from_slice(kind);
    b.extend_from_slice(body);
    b
}

/// A full box (version 0, no flags) of `entries` 32-bit fields after `head`.
fn table(kind: &[u8], head: &[u32], entries: impl IntoIterator<Item = u32>) -> Vec<u8> {
    let body: Vec<u8> = [0].into_iter().chain(head.iter().copied()).chain(entries).flat_map(u32::to_be_bytes).collect();
    mp4_box(kind, &body)
}

/// Each sample's duration, as runs of the same.
fn stts(durations: &[u32]) -> Vec<u8> {
    let runs = runs(durations.iter().copied());
    table(b"stts", &[runs.len() as u32], runs.into_iter().flat_map(|(n, d)| [n, d]))
}

/// How many samples each chunk has, as runs of the same (`first_chunk` counts from 1).
fn stsc(chunks: &[Chunk]) -> Vec<u8> {
    let mut first = 1;
    let runs: Vec<_> = runs(chunks.iter().map(|c| c.sizes.len() as u32))
        .into_iter()
        .map(|(n, samples)| {
            let entry = [first, samples, 1];
            first += n;
            entry
        })
        .collect();
    table(b"stsc", &[runs.len() as u32], runs.into_iter().flatten())
}

fn stsz(chunks: &[Chunk]) -> Vec<u8> {
    let sizes = chunks.iter().flat_map(|c| c.sizes.iter().copied());
    table(b"stsz", &[0, sizes.clone().count() as u32], sizes)
}

/// Where each chunk starts: one after another in `mdat`, from `base`.
fn stco(chunks: &[Chunk], base: u32) -> Vec<u8> {
    let mut at = base;
    let offsets = chunks.iter().map(|c| {
        let o = at;
        at = at.wrapping_add(c.sizes.iter().sum::<u32>());
        o
    });
    table(b"stco", &[chunks.len() as u32], offsets.collect::<Vec<_>>())
}

/// `(how many in a row, value)`.
fn runs(values: impl Iterator<Item = u32>) -> Vec<(u32, u32)> {
    let mut out: Vec<(u32, u32)> = Vec::new();
    for v in values {
        match out.last_mut() {
            Some((n, last)) if *last == v => *n += 1,
            _ => out.push((1, v)),
        }
    }
    out
}

