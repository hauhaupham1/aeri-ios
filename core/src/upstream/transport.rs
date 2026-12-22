//! Extract the ADTS audio track, or the H.264 video track, from a complete MPEG-TS HLS
//! segment.

use bytes::Bytes;
use mpeg2ts_reader::StreamType;
use mpeg2ts_reader::demultiplex::{self, Demultiplex, FilterChangeset, FilterRequest, NullPacketFilter, PatPacketFilter, PmtPacketFilter};
use mpeg2ts_reader::packet::{Packet, Pid};
use mpeg2ts_reader::pes::{ElementaryStreamConsumer, PesContents, PesHeader, PesPacketFilter, PtsDts};

mpeg2ts_reader::packet_filter_switch! {
    Filter<AudioContext> {
        Pat: PatPacketFilter<AudioContext>,
        Pmt: PmtPacketFilter<AudioContext>,
        Audio: PesPacketFilter<AudioContext, AudioConsumer>,
        Ignore: NullPacketFilter<AudioContext>,
    }
}

#[derive(Default)]
pub struct AudioContext {
    changes: FilterChangeset<Filter>,
    audio_pid: Option<Pid>,
    audio: Vec<u8>,
    damaged: bool,
}

impl demultiplex::DemuxContext for AudioContext {
    type F = Filter;

    fn filter_changeset(&mut self) -> &mut FilterChangeset<Filter> {
        &mut self.changes
    }

    fn construct(&mut self, request: FilterRequest<'_, '_>) -> Filter {
        match request {
            FilterRequest::ByPid(Pid::PAT) => Filter::Pat(PatPacketFilter::default()),
            FilterRequest::Pmt { pid, program_number } => Filter::Pmt(PmtPacketFilter::new(pid, program_number)),
            FilterRequest::ByStream { stream_type: StreamType::ADTS, stream_info, .. }
                if *self.audio_pid.get_or_insert(stream_info.elementary_pid()) == stream_info.elementary_pid() =>
            {
                Filter::Audio(PesPacketFilter::new(AudioConsumer))
            }
            _ => Filter::Ignore(NullPacketFilter::default()),
        }
    }
}

pub struct AudioConsumer;

impl ElementaryStreamConsumer<AudioContext> for AudioConsumer {
    fn start_stream(&mut self, _: &mut AudioContext) {}

    fn begin_packet(&mut self, ctx: &mut AudioContext, header: PesHeader<'_>) {
        match header.contents() {
            PesContents::Parsed(Some(packet)) => ctx.audio.extend_from_slice(packet.payload()),
            _ => ctx.damaged = true,
        }
    }

    fn continue_packet(&mut self, ctx: &mut AudioContext, data: &[u8]) {
        ctx.audio.extend_from_slice(data);
    }

    fn end_packet(&mut self, _: &mut AudioContext) {}

    fn continuity_error(&mut self, ctx: &mut AudioContext) {
        ctx.damaged = true;
    }
}

pub(crate) fn unpack_audio(segment: &[u8]) -> anyhow::Result<Bytes> {
    let (packets, remainder) = segment.as_chunks::<{ Packet::SIZE }>();
    anyhow::ensure!(!packets.is_empty() && remainder.is_empty()
        && packets.iter().all(|packet| packet[0] == 0x47), "invalid MPEG-TS segment");
    let mut ctx = AudioContext::default();
    Demultiplex::new(&mut ctx).push(&mut ctx, segment);
    anyhow::ensure!(!ctx.damaged, "damaged MPEG-TS audio track");
    anyhow::ensure!(!ctx.audio.is_empty(), "no AAC frames in MPEG-TS segment");
    let mut offset = 0;
    while offset < ctx.audio.len() {
        let frame = super::adts_at(&ctx.audio, offset)
            .ok_or_else(|| anyhow::anyhow!("incomplete or invalid AAC frame in MPEG-TS segment"))?;
        offset = frame.next;
    }
    Ok(ctx.audio.into())
}

mpeg2ts_reader::packet_filter_switch! {
    VideoFilter<VideoContext> {
        Pat: PatPacketFilter<VideoContext>,
        Pmt: PmtPacketFilter<VideoContext>,
        Video: PesPacketFilter<VideoContext, VideoConsumer>,
        Ignore: NullPacketFilter<VideoContext>,
    }
}

/// One picture's NAL units in a segment, with start codes, and its times (s).
#[derive(Debug, PartialEq)]
pub(crate) struct AccessUnit {
    pub pts: f64,
    /// When it's decoded: its `pts` when the stream doesn't say.
    pub dts: f64,
    pub data: Vec<u8>,
}

#[derive(Default)]
pub struct VideoContext {
    changes: FilterChangeset<VideoFilter>,
    video_pid: Option<Pid>,
    units: Vec<AccessUnit>,
    damaged: bool,
}

impl demultiplex::DemuxContext for VideoContext {
    type F = VideoFilter;

    fn filter_changeset(&mut self) -> &mut FilterChangeset<VideoFilter> {
        &mut self.changes
    }

    fn construct(&mut self, request: FilterRequest<'_, '_>) -> VideoFilter {
        match request {
            FilterRequest::ByPid(Pid::PAT) => VideoFilter::Pat(PatPacketFilter::default()),
            FilterRequest::Pmt { pid, program_number } => VideoFilter::Pmt(PmtPacketFilter::new(pid, program_number)),
            FilterRequest::ByStream { stream_type: StreamType::H264, stream_info, .. }
                if *self.video_pid.get_or_insert(stream_info.elementary_pid()) == stream_info.elementary_pid() =>
            {
                VideoFilter::Video(PesPacketFilter::new(VideoConsumer))
            }
            _ => VideoFilter::Ignore(NullPacketFilter::default()),
        }
    }
}

/// Each PES packet is one picture, as YouTube's segments have it.
pub struct VideoConsumer;

/// A 90 kHz timestamp in seconds.
fn secs(t: Result<mpeg2ts_reader::pes::Timestamp, mpeg2ts_reader::pes::TimestampError>) -> Option<f64> {
    t.ok().map(|t| t.value() as f64 / 90_000.0)
}

impl ElementaryStreamConsumer<VideoContext> for VideoConsumer {
    fn start_stream(&mut self, _: &mut VideoContext) {}

    fn begin_packet(&mut self, ctx: &mut VideoContext, header: PesHeader<'_>) {
        let PesContents::Parsed(Some(packet)) = header.contents() else {
            ctx.damaged = true;
            return;
        };
        let times = match packet.pts_dts() {
            Ok(PtsDts::PtsOnly(pts)) => secs(pts).map(|pts| (pts, pts)),
            Ok(PtsDts::Both { pts, dts }) => secs(pts).zip(secs(dts)),
            _ => None,
        };
        let Some((pts, dts)) = times else {
            ctx.damaged = true;
            return;
        };
        ctx.units.push(AccessUnit { pts, dts, data: packet.payload().to_vec() });
    }

    fn continue_packet(&mut self, ctx: &mut VideoContext, data: &[u8]) {
        if let Some(unit) = ctx.units.last_mut() {
            unit.data.extend_from_slice(data);
        }
    }

    fn end_packet(&mut self, _: &mut VideoContext) {}

    fn continuity_error(&mut self, ctx: &mut VideoContext) {
        ctx.damaged = true;
    }
}

/// The H.264 pictures of a segment, in decode order.
pub(crate) fn unpack_video(segment: &[u8]) -> anyhow::Result<Vec<AccessUnit>> {
    let (packets, remainder) = segment.as_chunks::<{ Packet::SIZE }>();
    anyhow::ensure!(!packets.is_empty() && remainder.is_empty()
        && packets.iter().all(|packet| packet[0] == 0x47), "invalid MPEG-TS segment");
    // Without the packets whose adaptation field fills them, flagged as carrying data all
    // the same (YouTube's segments have a few): the demultiplexer warns of each, and
    // they hold no picture data. Their continuity counts come off every packet of their
    // stream after them, a packet without data (which repeats the count before it) too.
    let mut carrying = Vec::with_capacity(segment.len());
    let mut dropped = std::collections::HashMap::<u16, u8>::new();
    for packet in packets {
        let pid = u16::from_be_bytes([packet[1] & 0x1f, packet[2]]);
        let payload = packet[3] & 0x10 != 0;
        if payload && packet[3] & 0x20 != 0 && 5 + packet[4] as usize >= Packet::SIZE {
            let n = dropped.entry(pid).or_default();
            *n = n.wrapping_add(1);
            continue;
        }
        let mut packet = *packet;
        if let Some(&n) = dropped.get(&pid) {
            packet[3] = packet[3] & 0xf0 | (packet[3] & 0x0f).wrapping_sub(n) & 0x0f;
        }
        carrying.extend_from_slice(&packet);
    }
    let mut ctx = VideoContext::default();
    Demultiplex::new(&mut ctx).push(&mut ctx, &carrying);
    anyhow::ensure!(!ctx.damaged, "damaged MPEG-TS video track");
    anyhow::ensure!(!ctx.units.is_empty(), "no H.264 pictures in MPEG-TS segment");
    Ok(ctx.units)
}

