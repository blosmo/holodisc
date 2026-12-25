//! Times single-sector reads for disc setup. The shared TypeScript in
//! `src/bd/discTiming.ts` picks every sector; this file never writes.

use std::time::{Duration, Instant};

use serde::Serialize;

use crate::mmc::{self, Opcode};
use crate::transport::{MmcTransport, TransferDirection};

const MAX_READS: usize = 256;
/// A healthy step takes a few seconds. Without a limit, 49 reads could wait 15 s each.
const STEP_LIMIT: Duration = Duration::from_secs(30);

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FinishedDisc {
    /// `cdr700`, `dvdr` or `bdr`.
    pub format: &'static str,
    /// `CD-R`, `CD-RW`, `DVD-R`, `DVD+R`, `BD-R`, …
    pub kind: &'static str,
    pub media_id: Option<String>,
    /// Sectors that can be read back.
    pub readable: u32,
    /// Sectors of the blank disc.
    pub capacity: u32,
    pub drive: String,
}

fn kind(profile: u16) -> Option<(&'static str, &'static str)> {
    Some(match profile {
        0x0009 => ("cdr700", "CD-R"),
        0x000A => ("cdr700", "CD-RW"),
        0x0011 => ("dvdr", "DVD-R"),
        0x0013 | 0x0014 => ("dvdr", "DVD-RW"),
        0x001A => ("dvdr", "DVD+RW"),
        0x001B => ("dvdr", "DVD+R"),
        0x0041 | 0x0042 => ("bdr", "BD-R"),
        _ => return None,
    })
}

fn query(t: &mut dyn MmcTransport, cdb: &[u8], length: usize) -> Option<Vec<u8>> {
    let mut data = vec![0; length];
    for _ in 0..3 {
        let r = t.execute(cdb, TransferDirection::Read, Some(&mut data), 10_000);
        if r.ok {
            data.truncate(r.bytes_transferred.min(length));
            return Some(data);
        }
        // A fresh disc answers "becoming ready" or reports the change once.
        if !r.sense.is_some_and(|s| s.is_becoming_ready() || s.is_unit_attention()) {
            return None;
        }
        std::thread::sleep(std::time::Duration::from_millis(700));
    }
    None
}

/// The manufacturer code pressed into a recordable disc.
pub fn media_code(t: &mut dyn MmcTransport, kind: &str) -> Option<String> {
    match kind {
        "CD-R" | "CD-RW" => mmc::parse_atip_code(&query(t, &mmc::read_atip(32), 32)?),
        "BD-R" => mmc::parse_bd_disc_media_id(&query(t, &mmc::read_bd_disc_information(256), 256)?),
        "DVD-R" | "DVD-RW" => mmc::parse_dvd_minus_code(&query(t, &mmc::read_dvd_structure(0x0E, 44), 44)?),
        _ => mmc::parse_dvd_plus_code(&query(t, &mmc::read_dvd_structure(0x11, 260), 260)?),
    }
}

pub fn inspect(t: &mut dyn MmcTransport) -> Result<FinishedDisc, String> {
    let _ = query(t, &mmc::test_unit_ready(), 0);
    let config = query(t, &mmc::get_configuration(0x02, 0, 8), 8).unwrap_or_default();
    let mut profile = mmc::current_profile(&config);
    let atip = matches!(profile, 0x0008..=0x000A)
        .then(|| query(t, &mmc::read_atip(32), 32).and_then(|d| mmc::parse_atip(&d))).flatten();
    if let Some((recordable, _)) = atip {
        profile = recordable;
    }
    // A finished DVD-R answers as DVD-ROM, and a finished BD-R can answer as BD-ROM. Only a
    // recordable disc has the maker's code, so a pressed film is still refused.
    if profile == 0x0010 {
        profile = if media_code(t, "DVD-R").is_some() { 0x0011 } else if media_code(t, "DVD+R").is_some() { 0x001B } else { 0 };
    } else if profile == 0x0040 {
        let info = query(t, &mmc::read_bd_disc_information(256), 256).unwrap_or_default();
        profile = if mmc::parse_bd_polarity(&info).is_some() { 0x0041 } else { 0 };
    }
    let (format, kind) = kind(profile)
        .ok_or("Put in a finished CD-R, DVD-R, DVD+R or BD-R from the pack you want to set up.")?;
    let info = query(t, &mmc::read_disc_information(34), 34).unwrap_or_default();
    if info.len() < 3 || info[2] & 3 == 0 {
        return Err("This disc is blank. Put in a finished disc from the same pack.".into());
    }
    let size = query(t, &mmc::read_capacity(), 8).filter(|d| d.len() == 8)
        .ok_or("The drive could not read this disc.")?;
    let readable = mmc::be32(&size, 0).saturating_add(1);
    let capacity = match (format, atip) {
        ("cdr700", Some((_, sectors))) => sectors,
        ("cdr700", None) => return Err("The drive could not read this disc's code.".into()),
        ("bdr", _) => 12_219_392,
        (_, _) if kind.starts_with("DVD-") => 2_297_888,
        _ => 2_295_104,
    };
    let inquiry = mmc::parse_inquiry(&query(t, &mmc::inquiry(96), 96).unwrap_or_else(|| vec![0; 96]));
    Ok(FinishedDisc {
        format, kind, media_id: media_code(t, kind), readable: readable.min(capacity), capacity,
        drive: format!("{} {}", inquiry.vendor.trim(), inquiry.product.trim()).trim().into(),
    })
}

/// The drive may refuse or round the speed. The timing itself decides if it is usable.
pub fn set_read_speed(t: &mut dyn MmcTransport, kbps: u16) {
    let mut cdb = vec![0; 12];
    cdb[0] = Opcode::SetCdSpeed as u8;
    cdb[2..4].copy_from_slice(&kbps.to_be_bytes());
    cdb[4..6].copy_from_slice(&u16::MAX.to_be_bytes());
    let _ = t.execute(&cdb, TransferDirection::None, None, 10_000);
}

/// Completion time of each read in ms, or `None` when the read failed or the step ran out of time.
pub fn timed_reads(t: &mut dyn MmcTransport, lbas: &[u32], origin: Instant) -> Result<Vec<Option<f64>>, String> {
    timed_reads_within(t, lbas, origin, STEP_LIMIT)
}

fn timed_reads_within(
    t: &mut dyn MmcTransport, lbas: &[u32], origin: Instant, limit: Duration,
) -> Result<Vec<Option<f64>>, String> {
    if lbas.len() > MAX_READS {
        return Err("Too many reads in one step.".into());
    }
    let mut sector = vec![0u8; mmc::BYTES_PER_SECTOR];
    let mut times = Vec::with_capacity(lbas.len());
    let started = Instant::now();
    for &lba in lbas {
        if started.elapsed() >= limit {
            break;
        }
        let r = t.execute(&mmc::read12_uncached(lba), TransferDirection::Read, Some(&mut sector), 15_000);
        let done = origin.elapsed().as_secs_f64() * 1000.0;
        if let Some(error) = r.transport_error {
            return Err(format!("The drive disconnected. {error}"));
        }
        times.push(r.ok.then_some(done));
    }
    times.resize(lbas.len(), None);
    Ok(times)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::transport::ScsiResult;

    #[derive(Default)]
    struct Recorder { log: Vec<Vec<u8>>, blank: bool, dvd_rom: bool, pressed: bool }

    impl MmcTransport for Recorder {
        fn execute(&mut self, cdb: &[u8], _: TransferDirection, buffer: Option<&mut [u8]>, _: u32) -> ScsiResult {
            self.log.push(cdb.to_vec());
            let reply: Vec<u8> = match cdb[0] {
                0x46 => vec![0, 0, 0, 4, 0, 0, 0, if self.dvd_rom { 0x10 } else { 0x09 }],
                0xAD if self.dvd_rom && !self.pressed && cdb[7] == 0x0E => {
                    let mut d = vec![0; 44];
                    d[4 + 16] = 3; d[4 + 17..4 + 23].copy_from_slice(b"CMC MA");
                    d[4 + 24] = 4; d[4 + 25..4 + 31].copy_from_slice(b"G. AM3");
                    d
                }
                0xAD => return ScsiResult { ok: false, ..ScsiResult::success(0) },
                0x51 => vec![0, 32, if self.blank { 0 } else { 0x0E }],
                0x25 => [351_999u32.to_be_bytes(), 2048u32.to_be_bytes()].concat(),
                0x43 => { let mut d = vec![0; 28]; d[1] = 26; d[6] = 0x80; d[8..11].copy_from_slice(&[97, 26, 66]); d[12..15].copy_from_slice(&[79, 59, 69]); d }
                0x12 => { let mut d = vec![b' '; 96]; d[8..16].copy_from_slice(b"HL-DT-ST"); d[16..31].copy_from_slice(b"BD-RE BP71N    "); d }
                0xA8 if cdb[5] == 9 => return ScsiResult { ok: false, ..ScsiResult::success(0) },
                _ => vec![0; 2048],
            };
            let n = buffer.map_or(0, |b| { let n = reply.len().min(b.len()); b[..n].copy_from_slice(&reply[..n]); n });
            ScsiResult::success(n)
        }
    }

    #[test]
    fn inspects_and_times_a_disc_with_read_commands_only() {
        let mut t = Recorder::default();
        let disc = inspect(&mut t).unwrap();
        assert_eq!((disc.kind, disc.media_id.as_deref(), disc.readable, disc.capacity),
            ("CD-R", Some("97:26.66"), 352_000, 359_844));
        set_read_speed(&mut t, 2822);
        let times = timed_reads(&mut t, &[1, 9, 300_000], Instant::now()).unwrap();
        assert!(times[0].is_some() && times[1].is_none() && times[2] >= times[0]);
        assert_eq!(t.log.last().unwrap()[..6], [0xA8, 0x08, 0, 4, 0x93, 0xE0]);
        for cdb in &t.log {
            assert!(matches!(cdb[0], 0x00 | 0x12 | 0x25 | 0x43 | 0x46 | 0x51 | 0xA8 | 0xBB), "{cdb:02x?}");
        }
        assert!(timed_reads(&mut t, &[0; 257], Instant::now()).is_err());
    }

    #[test]
    fn a_slow_drive_cannot_hold_one_step_forever() {
        let mut t = Recorder::default();
        let times = timed_reads_within(&mut t, &[1, 2, 3], Instant::now(), Duration::ZERO).unwrap();
        assert_eq!(times, [None; 3]);
        assert!(t.log.is_empty());
    }

    #[test]
    fn measures_a_finished_dvd_that_answers_as_dvd_rom() {
        let disc = inspect(&mut Recorder { dvd_rom: true, ..Default::default() }).unwrap();
        assert_eq!((disc.format, disc.kind, disc.media_id.as_deref(), disc.capacity), ("dvdr", "DVD-R", Some("CMC MAG. AM3"), 2_297_888));
        assert!(inspect(&mut Recorder { dvd_rom: true, pressed: true, ..Default::default() }).is_err());
    }

    #[test]
    fn refuses_a_blank_disc() {
        assert!(inspect(&mut Recorder { blank: true, ..Default::default() }).unwrap_err().contains("blank"));
    }
}
