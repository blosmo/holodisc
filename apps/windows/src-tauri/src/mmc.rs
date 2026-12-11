//! Pure-Rust MMC-5 Command Descriptor Block (CDB) builders and response parsers.
//!
//! Bit-exact parity with Swift `HoloDiscCore/MMCCDB.swift` for BD-R SRM (`0x0041`),
//! DVD-R Sequential (`0x0011`), and DVD+R (`0x001B`) optical drives.

use serde::{Deserialize, Serialize};

pub const BYTES_PER_SECTOR: usize = 2048;
pub const SECTORS_PER_CLUSTER: usize = 32;
pub const PAYLOAD_BYTES_PER_CLUSTER: usize = BYTES_PER_SECTOR * SECTORS_PER_CLUSTER; // 65,536 B

pub const PROFILE_DVD_R_SEQ: u16 = 0x0011;
pub const PROFILE_DVD_RW_RO: u16 = 0x0013;
pub const PROFILE_DVD_RW_SEQ: u16 = 0x0014;
pub const PROFILE_DVD_PLUS_RW: u16 = 0x001A;
pub const PROFILE_DVD_PLUS_R: u16 = 0x001B;
pub const PROFILE_BD_R_SRM: u16 = 0x0041;
pub const PROFILE_BD_R_RRM: u16 = 0x0042;
pub const PROFILE_BD_RE: u16 = 0x0043;

pub const FEATURE_REAL_TIME_STREAMING: u16 = 0x0107;

pub const BD_ONE_X_KBS: u32 = 4_495;
pub const DVD_ONE_X_KBS: u32 = 1_385;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DiscFormat {
    Bdr,
    Dvdr,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum Opcode {
    TestUnitReady = 0x00,
    RequestSense = 0x03,
    Inquiry = 0x12,
    StartStopUnit = 0x1B,
    PreventAllowMediumRemoval = 0x1E,
    ReadFormatCapacities = 0x23,
    Write10 = 0x2A,
    SynchronizeCache = 0x35,
    GetConfiguration = 0x46,
    ReadDiscInformation = 0x51,
    ReadTrackInformation = 0x52,
    SendOpcInformation = 0x54,
    CloseTrackSession = 0x5B,
    Write12 = 0xAA,
    GetPerformance = 0xAC,
    SetStreaming = 0xB6,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum CloseFunction {
    CloseTrack = 0x01,
    CloseSession = 0x02,
    Finalize = 0x06,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BurnSpeed {
    X2,
    X4,
    X6,
    X8,
    Max,
}

impl BurnSpeed {
    pub fn kilobytes_per_second(self, format: DiscFormat) -> u32 {
        let one_x = match format {
            DiscFormat::Bdr => BD_ONE_X_KBS,
            DiscFormat::Dvdr => DVD_ONE_X_KBS,
        };
        match self {
            BurnSpeed::X2 => one_x * 2,
            BurnSpeed::X4 => one_x * 4,
            BurnSpeed::X6 => one_x * 6,
            BurnSpeed::X8 => one_x * 8,
            BurnSpeed::Max => 0xFFFF_FFFF,
        }
    }
}

#[inline]
fn put16(buf: &mut [u8], off: usize, val: u16) {
    buf[off] = (val >> 8) as u8;
    buf[off + 1] = (val & 0xFF) as u8;
}

#[inline]
fn put32(buf: &mut [u8], off: usize, val: u32) {
    buf[off] = (val >> 24) as u8;
    buf[off + 1] = ((val >> 16) & 0xFF) as u8;
    buf[off + 2] = ((val >> 8) & 0xFF) as u8;
    buf[off + 3] = (val & 0xFF) as u8;
}

#[inline]
pub fn be16(buf: &[u8], off: usize) -> u16 {
    if off + 1 < buf.len() {
        ((buf[off] as u16) << 8) | (buf[off + 1] as u16)
    } else {
        0
    }
}

#[inline]
pub fn be32(buf: &[u8], off: usize) -> u32 {
    if off + 3 < buf.len() {
        ((buf[off] as u32) << 24)
            | ((buf[off + 1] as u32) << 16)
            | ((buf[off + 2] as u32) << 8)
            | (buf[off + 3] as u32)
    } else {
        0
    }
}

pub fn test_unit_ready() -> Vec<u8> {
    vec![0u8; 6]
}

pub fn request_sense(allocation: u8) -> Vec<u8> {
    vec![Opcode::RequestSense as u8, 0, 0, 0, allocation, 0]
}

pub fn inquiry(allocation: u8) -> Vec<u8> {
    vec![Opcode::Inquiry as u8, 0, 0, 0, allocation, 0]
}

pub fn get_configuration(request_type: u8, starting_feature: u16, allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::GetConfiguration as u8;
    c[1] = request_type & 0x03;
    put16(&mut c, 2, starting_feature);
    put16(&mut c, 7, allocation);
    c
}

pub fn read_disc_information(allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::ReadDiscInformation as u8;
    put16(&mut c, 7, allocation);
    c
}

pub fn read_track_information(track: u32, allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::ReadTrackInformation as u8;
    c[1] = 0x01;
    put32(&mut c, 2, track);
    put16(&mut c, 7, allocation);
    c
}

pub fn read_format_capacities(allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::ReadFormatCapacities as u8;
    put16(&mut c, 7, allocation);
    c
}

pub fn get_performance_write_speeds(max_descriptors: u16) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::GetPerformance as u8;
    put16(&mut c, 8, max_descriptors);
    c[10] = 0x03;
    c
}

pub fn set_streaming(parameter_length: u16) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::SetStreaming as u8;
    put16(&mut c, 9, parameter_length);
    c
}

pub fn performance_descriptor(
    start_lba: u32,
    end_lba: u32,
    read_kbs: u32,
    write_kbs: u32,
    restore_defaults: bool,
) -> Vec<u8> {
    let mut d = vec![0u8; 28];
    // Exact = 0 lets the drive settle on the nearest supported write speed instead of failing with 5/26.
    d[0] = if restore_defaults { 0x04 } else { 0x00 };
    put32(&mut d, 4, start_lba);
    put32(&mut d, 8, end_lba);
    put32(&mut d, 12, read_kbs);
    put32(&mut d, 16, 1000);
    put32(&mut d, 20, write_kbs);
    put32(&mut d, 24, 1000);
    d
}

pub fn prevent_allow_medium_removal(prevent: bool) -> Vec<u8> {
    vec![
        Opcode::PreventAllowMediumRemoval as u8,
        0,
        0,
        0,
        if prevent { 1 } else { 0 },
        0,
    ]
}

pub fn start_stop_unit(eject: bool, load: bool, immediate: bool) -> Vec<u8> {
    let lo_ej_start: u8 = if eject {
        0x02
    } else if load {
        0x03
    } else {
        0x00
    };
    vec![
        Opcode::StartStopUnit as u8,
        if immediate { 0x01 } else { 0x00 },
        0,
        0,
        lo_ej_start,
        0,
    ]
}

pub fn send_opc_information(do_opc: bool) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::SendOpcInformation as u8;
    c[1] = if do_opc { 0x01 } else { 0x00 };
    c
}

pub fn write12(lba: u32, blocks: u32, streaming: bool) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::Write12 as u8;
    put32(&mut c, 2, lba);
    put32(&mut c, 6, blocks);
    c[10] = if streaming { 0x80 } else { 0x00 };
    c
}

pub fn write10(lba: u32, blocks: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::Write10 as u8;
    put32(&mut c, 2, lba);
    put16(&mut c, 7, blocks);
    c
}

pub fn synchronize_cache(immediate: bool) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::SynchronizeCache as u8;
    c[1] = if immediate { 0x02 } else { 0x00 };
    c
}

pub fn close_track_session(func: CloseFunction, track: u16, immediate: bool) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::CloseTrackSession as u8;
    c[1] = if immediate { 0x01 } else { 0x00 };
    c[2] = (func as u8) & 0x07;
    put16(&mut c, 4, track);
    c
}

// MARK: Parsers

pub fn current_profile(response: &[u8]) -> u16 {
    be16(response, 6)
}

pub fn profile_name(profile: u16) -> &'static str {
    match profile {
        0x0000 => "No Disc",
        0x0008 => "CD-ROM",
        0x0009 => "CD-R",
        0x000A => "CD-RW",
        0x0010 => "DVD-ROM",
        PROFILE_DVD_R_SEQ => "DVD-R Sequential",
        PROFILE_DVD_RW_RO => "DVD-RW Restricted Overwrite",
        PROFILE_DVD_RW_SEQ => "DVD-RW Sequential",
        PROFILE_DVD_PLUS_RW => "DVD+RW",
        PROFILE_DVD_PLUS_R => "DVD+R",
        0x0040 => "BD-ROM",
        PROFILE_BD_R_SRM => "BD-R SRM",
        PROFILE_BD_R_RRM => "BD-R RRM",
        PROFILE_BD_RE => "BD-RE",
        _ => "Unknown Optical Profile",
    }
}

pub fn is_dvdr_profile(profile: u16) -> bool {
    profile == PROFILE_DVD_R_SEQ || profile == PROFILE_DVD_PLUS_R
}

pub fn is_bdr_srm_profile(profile: u16) -> bool {
    profile == PROFILE_BD_R_SRM
}

pub fn detected_format_for_profile(profile: u16) -> Option<DiscFormat> {
    if is_bdr_srm_profile(profile) {
        Some(DiscFormat::Bdr)
    } else if is_dvdr_profile(profile) {
        Some(DiscFormat::Dvdr)
    } else {
        None
    }
}

pub fn has_real_time_streaming_feature(config_response: &[u8]) -> bool {
    if config_response.len() < 16 || be16(config_response, 8) != FEATURE_REAL_TIME_STREAMING {
        return false;
    }
    let current = (config_response[10] & 0x01) != 0;
    let stream_writing = (config_response[12] & 0x01) != 0;
    current && stream_writing
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InquiryInfo {
    pub vendor: String,
    pub product: String,
    pub revision: String,
}

pub fn parse_inquiry(response: &[u8]) -> InquiryInfo {
    let slice = |start: usize, end: usize| -> String {
        if response.len() >= end {
            String::from_utf8_lossy(&response[start..end])
                .trim()
                .to_string()
        } else {
            String::new()
        }
    };
    InquiryInfo {
        vendor: slice(8, 16),
        product: slice(16, 32),
        revision: slice(32, 36),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DiscInfo {
    /// 0 = empty, 1 = incomplete, 2 = finalized/complete, 3 = random access
    pub disc_status: u8,
    pub erasable: bool,
    pub last_session_status: u8,
}

pub fn parse_disc_information(response: &[u8]) -> DiscInfo {
    if response.len() < 3 {
        return DiscInfo {
            disc_status: 0xFF,
            erasable: false,
            last_session_status: 0xFF,
        };
    }
    let flags = response[2];
    DiscInfo {
        disc_status: flags & 0x03,
        last_session_status: (flags >> 2) & 0x03,
        erasable: (flags & 0x10) != 0,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FormatCapacity {
    pub blocks: u32,
    pub descriptor_type: u8,
}

impl FormatCapacity {
    pub fn is_unformatted(self) -> bool {
        self.descriptor_type == 0x01
    }
    pub fn is_formatted(self) -> bool {
        self.descriptor_type == 0x02
    }
}

pub fn parse_format_capacities(response: &[u8]) -> Option<FormatCapacity> {
    if response.len() < 12 || response[3] < 8 {
        return None;
    }
    let blocks = be32(response, 4);
    let descriptor_type = response[8] & 0x03;
    Some(FormatCapacity {
        blocks,
        descriptor_type,
    })
}

pub fn parse_max_write_speed_kbs(response: &[u8]) -> Option<u32> {
    if response.len() < 24 {
        return None;
    }
    let data_len = be32(response, 0) as usize;
    let total_bytes = (data_len + 4).min(response.len());
    let mut best: u32 = 0;
    let mut off = 8;
    while off + 16 <= total_bytes {
        let write_kbs = be32(response, off + 12);
        if write_kbs > best {
            best = write_kbs;
        }
        off += 16;
    }
    if best > 0 {
        Some(best)
    } else {
        None
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SenseCode {
    pub key: u8,
    pub asc: u8,
    pub ascq: u8,
}

impl SenseCode {
    pub fn from_sense_buffer(sense: &[u8]) -> Option<Self> {
        if sense.len() < 14 {
            return None;
        }
        let code = sense[0] & 0x7F;
        if code == 0x70 || code == 0x71 {
            let key = sense[2] & 0x0F;
            let asc = sense[12];
            let ascq = sense[13];
            if key == 0 && asc == 0 && ascq == 0 {
                return None;
            }
            Some(Self { key, asc, ascq })
        } else if code == 0x72 || code == 0x73 {
            let key = sense[1] & 0x0F;
            let asc = sense[2];
            let ascq = sense[3];
            if key == 0 && asc == 0 && ascq == 0 {
                return None;
            }
            Some(Self { key, asc, ascq })
        } else {
            None
        }
    }

    pub fn is_becoming_ready(self) -> bool {
        self.key == 0x02 && self.asc == 0x04 && matches!(self.ascq, 0x01 | 0x07 | 0x08)
    }

    pub fn is_unit_attention(self) -> bool {
        self.key == 0x06
    }

    pub fn is_no_medium(self) -> bool {
        self.key == 0x02 && self.asc == 0x3A
    }

    pub fn message(self) -> String {
        match (self.key, self.asc, self.ascq) {
            (0x02, 0x3A, _) => "No disc in drive".to_string(),
            (0x02, 0x04, 0x01) => "Drive is becoming ready".to_string(),
            (0x02, 0x04, 0x08) => "Long write operation in progress".to_string(),
            (0x03, 0x73, 0x03) => "Power calibration area error".to_string(),
            (0x05, 0x21, 0x02) => "Invalid address for write".to_string(),
            (0x05, 0x24, 0x00) => "Invalid field in CDB".to_string(),
            (0x05, 0x30, 0x05) => "Cannot write medium — incompatible format".to_string(),
            (0x06, 0x28, 0x00) => "Medium changed (Unit Attention)".to_string(),
            _ => format!(
                "SCSI sense {:X}/{:02X}/{:02X}",
                self.key, self.asc, self.ascq
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cdb_layouts_match_mmc5_and_swift_core() {
        assert_eq!(test_unit_ready(), vec![0, 0, 0, 0, 0, 0]);
        assert_eq!(inquiry(96), vec![0x12, 0, 0, 0, 96, 0]);
        assert_eq!(
            get_configuration(2, 0x0041, 8),
            vec![0x46, 0x02, 0x00, 0x41, 0, 0, 0, 0x00, 0x08, 0]
        );
        assert_eq!(
            read_disc_information(34),
            vec![0x51, 0, 0, 0, 0, 0, 0, 0x00, 0x22, 0]
        );
        assert_eq!(
            read_track_information(1, 48),
            vec![0x52, 0x01, 0, 0, 0, 1, 0, 0x00, 0x30, 0]
        );
        assert_eq!(
            read_format_capacities(252),
            vec![0x23, 0, 0, 0, 0, 0, 0, 0x00, 0xFC, 0]
        );
        assert_eq!(
            set_streaming(28),
            vec![0xB6, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x00, 0x1C, 0]
        );
        assert_eq!(
            send_opc_information(true),
            vec![0x54, 0x01, 0, 0, 0, 0, 0, 0, 0, 0]
        );
        assert_eq!(
            write12(0x0001_0020, 32, true),
            vec![0xAA, 0, 0x00, 0x01, 0x00, 0x20, 0, 0, 0, 0x20, 0x80, 0]
        );
        assert_eq!(write12(5, 32, false)[10], 0);
        assert_eq!(
            write10(0x1234_5678, 32),
            vec![0x2A, 0, 0x12, 0x34, 0x56, 0x78, 0, 0x00, 0x20, 0]
        );
        assert_eq!(
            synchronize_cache(false),
            vec![0x35, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        );
        assert_eq!(synchronize_cache(true)[1], 0x02);
        assert_eq!(
            close_track_session(CloseFunction::CloseTrack, 1, false),
            vec![0x5B, 0, 0x01, 0, 0x00, 0x01, 0, 0, 0, 0]
        );
        assert_eq!(
            close_track_session(CloseFunction::Finalize, 0, false),
            vec![0x5B, 0, 0x06, 0, 0, 0, 0, 0, 0, 0]
        );
        assert_eq!(
            start_stop_unit(true, false, false),
            vec![0x1B, 0, 0, 0, 0x02, 0]
        );
        assert_eq!(
            prevent_allow_medium_removal(false),
            vec![0x1E, 0, 0, 0, 0, 0]
        );
        let perf = performance_descriptor(0, 2047, 8990, 8990, false);
        assert_eq!(perf.len(), 28);
        assert_eq!(perf[0], 0x00);
        assert_eq!(&perf[8..12], &[0, 0, 0x07, 0xFF]);
        assert_eq!(&perf[20..24], &[0, 0, 0x23, 0x1E]);
    }

    #[test]
    fn profile_and_speed_parsers() {
        assert_eq!(profile_name(PROFILE_BD_R_SRM), "BD-R SRM");
        assert_eq!(profile_name(PROFILE_DVD_R_SEQ), "DVD-R Sequential");
        assert_eq!(profile_name(PROFILE_DVD_PLUS_R), "DVD+R");
        assert_eq!(
            detected_format_for_profile(PROFILE_BD_R_SRM),
            Some(DiscFormat::Bdr)
        );
        assert_eq!(
            detected_format_for_profile(PROFILE_DVD_R_SEQ),
            Some(DiscFormat::Dvdr)
        );
        assert_eq!(
            detected_format_for_profile(PROFILE_DVD_PLUS_R),
            Some(DiscFormat::Dvdr)
        );
        assert_eq!(BurnSpeed::X4.kilobytes_per_second(DiscFormat::Bdr), 17_980);
        assert_eq!(BurnSpeed::X4.kilobytes_per_second(DiscFormat::Dvdr), 5_540);
    }
}
