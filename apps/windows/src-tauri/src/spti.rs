//! Optical drive transport layer:
//! - On Windows (`cfg(windows)`): native Win32 SCSI Pass-Through Interface (SPTI)
//!   via `CreateFileW(\\.\X:)` + `DeviceIoControl(IOCTL_SCSI_PASS_THROUGH_DIRECT)`.
//! - Cross-platform: `VirtualBurnerTransport` for deterministic dry-runs & tests.

use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use crate::mmc::{
    be16, be32, is_dvdr_profile, SenseCode, FEATURE_REAL_TIME_STREAMING, PROFILE_BD_R_SRM,
    PROFILE_DVD_R_SEQ,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransferDirection {
    None,
    Read,
    Write,
}

#[derive(Debug, Clone)]
pub struct ScsiResult {
    pub ok: bool,
    pub scsi_status: u8,
    pub sense: Option<SenseCode>,
    pub bytes_transferred: usize,
    pub transport_error: Option<String>,
}

impl ScsiResult {
    pub fn success(bytes_transferred: usize) -> Self {
        Self {
            ok: true,
            scsi_status: 0,
            sense: None,
            bytes_transferred,
            transport_error: None,
        }
    }

    pub fn check_condition(sense: SenseCode) -> Self {
        Self {
            ok: false,
            scsi_status: 0x02,
            sense: Some(sense),
            bytes_transferred: 0,
            transport_error: None,
        }
    }

    pub fn transport_err(msg: impl Into<String>) -> Self {
        Self {
            ok: false,
            scsi_status: 0xFF,
            sense: None,
            bytes_transferred: 0,
            transport_error: Some(msg.into()),
        }
    }
}

pub trait MmcTransport: Send {
    fn execute(
        &mut self,
        cdb: &[u8],
        direction: TransferDirection,
        buffer: Option<&mut [u8]>,
        timeout_ms: u32,
    ) -> ScsiResult;
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpticalDrive {
    /// Device identifier (`\\.\E:` on Windows, `virtual://bdr` or `virtual://dvdr` for dry-run).
    pub id: String,
    pub display_name: String,
    pub vendor: String,
    pub product: String,
    pub revision: String,
    pub is_virtual: bool,
    pub virtual_profile: Option<u16>,
}

impl OpticalDrive {
    pub fn virtual_bdr() -> Self {
        Self {
            id: "virtual://bdr".to_string(),
            display_name: "Virtual Dry-Run Burner (BD-R 25 GB)".to_string(),
            vendor: "HOLODISC".to_string(),
            product: "VIRTUAL BD-R".to_string(),
            revision: "2.1".to_string(),
            is_virtual: true,
            virtual_profile: Some(PROFILE_BD_R_SRM),
        }
    }

    pub fn virtual_dvdr() -> Self {
        Self {
            id: "virtual://dvdr".to_string(),
            display_name: "Virtual Dry-Run Burner (DVD-R 4.7 GB)".to_string(),
            vendor: "HOLODISC".to_string(),
            product: "VIRTUAL DVD-R".to_string(),
            revision: "2.1".to_string(),
            is_virtual: true,
            virtual_profile: Some(PROFILE_DVD_R_SEQ),
        }
    }
}

/// Deterministic in-memory MMC-5 responder for dry-runs and automated tests.
pub struct VirtualBurnerTransport {
    pub profile: u16,
    pub supports_write12_streaming: bool,
    pub max_write_speed_kbs: u32,
    pub simulated_mb_s: Option<f64>,
    pub formatted_spare_areas: bool,
    pub log: Mutex<Vec<Vec<u8>>>,
    pub bytes_written: u64,
    pub finalized: bool,
    pub ejected: bool,
}

impl VirtualBurnerTransport {
    pub fn new(profile: u16) -> Self {
        let max_write_speed_kbs = if is_dvdr_profile(profile) {
            11_080 // 8x DVD-R
        } else {
            26_970 // 6x BD-R
        };
        Self {
            profile,
            supports_write12_streaming: !is_dvdr_profile(profile),
            max_write_speed_kbs,
            simulated_mb_s: None,
            formatted_spare_areas: false,
            log: Mutex::new(Vec::new()),
            bytes_written: 0,
            finalized: false,
            ejected: false,
        }
    }

    pub fn recorded_log(&self) -> Vec<Vec<u8>> {
        self.log.lock().unwrap().clone()
    }
}

impl MmcTransport for VirtualBurnerTransport {
    fn execute(
        &mut self,
        cdb: &[u8],
        _direction: TransferDirection,
        buffer: Option<&mut [u8]>,
        _timeout_ms: u32,
    ) -> ScsiResult {
        if let Ok(mut guard) = self.log.lock() {
            guard.push(cdb.to_vec());
        }
        if cdb.is_empty() {
            return ScsiResult::transport_err("Empty CDB");
        }

        match cdb[0] {
            0x00 => ScsiResult::success(0), // TEST UNIT READY
            0x12 => {
                // INQUIRY
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 36 {
                        buf[0] = 0x05; // MMC optical device
                        let v = b"HOLODISC";
                        let p = if is_dvdr_profile(self.profile) {
                            b"VIRTUAL DVD-R   "
                        } else {
                            b"VIRTUAL BD-R    "
                        };
                        let r = b"2.10";
                        buf[8..16].copy_from_slice(v);
                        buf[16..32].copy_from_slice(p);
                        buf[32..36].copy_from_slice(r);
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0x46 => {
                // GET CONFIGURATION
                let starting_feature = be16(cdb, 2);
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 8 {
                        buf[6] = (self.profile >> 8) as u8;
                        buf[7] = (self.profile & 0xFF) as u8;
                    }
                    if starting_feature == FEATURE_REAL_TIME_STREAMING
                        && self.supports_write12_streaming
                        && buf.len() >= 16
                    {
                        buf[8] = (FEATURE_REAL_TIME_STREAMING >> 8) as u8;
                        buf[9] = (FEATURE_REAL_TIME_STREAMING & 0xFF) as u8;
                        buf[10] = 0x01; // Current
                        buf[11] = 0x04; // Additional length
                        buf[12] = 0x01; // SW (Stream Writing)
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0x51 => {
                // READ DISC INFORMATION
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 3 {
                        buf[2] = if self.finalized { 0x0E } else { 0x00 };
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0x23 => {
                // READ FORMAT CAPACITIES
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 12 {
                        buf[3] = 8;
                        let blocks: u32 = if is_dvdr_profile(self.profile) {
                            2_295_104
                        } else {
                            12_219_392
                        };
                        buf[4..8].copy_from_slice(&blocks.to_be_bytes());
                        buf[8] = if self.formatted_spare_areas {
                            0x02
                        } else {
                            0x01
                        };
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0xAC => {
                // GET PERFORMANCE (Write Speeds)
                if let Some(buf) = buffer {
                    buf.fill(0);
                    if buf.len() >= 24 {
                        buf[0..4].copy_from_slice(&20u32.to_be_bytes());
                        buf[20..24].copy_from_slice(&self.max_write_speed_kbs.to_be_bytes());
                    }
                    return ScsiResult::success(buf.len());
                }
                ScsiResult::success(0)
            }
            0xAA => {
                // WRITE(12)
                if !self.supports_write12_streaming && (cdb[10] & 0x80) != 0 {
                    return ScsiResult::check_condition(SenseCode {
                        key: 0x05,
                        asc: 0x24,
                        ascq: 0x00,
                    });
                }
                let blocks = be32(cdb, 6) as u64;
                let written = blocks * 2048;
                self.bytes_written += written;
                if let Some(mb_s) = self.simulated_mb_s {
                    if mb_s > 0.0 {
                        let secs = (written as f64) / (mb_s * 1_048_576.0);
                        thread::sleep(Duration::from_secs_f64(secs.min(0.25)));
                    }
                }
                ScsiResult::success(written as usize)
            }
            0x2A => {
                // WRITE(10)
                let blocks = be16(cdb, 7) as u64;
                let written = blocks * 2048;
                self.bytes_written += written;
                if let Some(mb_s) = self.simulated_mb_s {
                    if mb_s > 0.0 {
                        let secs = (written as f64) / (mb_s * 1_048_576.0);
                        thread::sleep(Duration::from_secs_f64(secs.min(0.25)));
                    }
                }
                ScsiResult::success(written as usize)
            }
            0x5B => {
                // CLOSE TRACK/SESSION
                if cdb.len() >= 3 && (cdb[2] == 0x02 || cdb[2] == 0x06) {
                    self.finalized = true;
                }
                ScsiResult::success(0)
            }
            0x1B => {
                // START STOP UNIT
                if cdb.len() >= 5 && cdb[4] == 0x02 {
                    self.ejected = true;
                }
                ScsiResult::success(0)
            }
            0xB6 | 0x54 | 0x35 | 0x1E => ScsiResult::success(0),
            _ => ScsiResult::success(0),
        }
    }
}

#[cfg(windows)]
mod win32_spti {
    use super::*;
    use crate::mmc::{inquiry, parse_inquiry};
    use std::ffi::c_void;
    use std::mem::{offset_of, size_of};
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{
        CloseHandle, GetLastError, HANDLE, INVALID_HANDLE_VALUE,
    };
    use windows_sys::Win32::Storage::FileSystem::{
        CreateFileW, GetDriveTypeW, GetLogicalDrives, FILE_SHARE_READ, FILE_SHARE_WRITE,
        OPEN_EXISTING,
    };
    use windows_sys::Win32::System::IO::DeviceIoControl;

    const DRIVE_CDROM: u32 = 5;
    const GENERIC_READ: u32 = 0x8000_0000;
    const GENERIC_WRITE: u32 = 0x4000_0000;
    const IOCTL_SCSI_PASS_THROUGH_DIRECT: u32 = 0x0004_D014;
    const SCSI_IOCTL_DATA_OUT: u8 = 0;
    const SCSI_IOCTL_DATA_IN: u8 = 1;
    const SCSI_IOCTL_DATA_UNSPECIFIED: u8 = 2;

    #[repr(C)]
    struct ScsiPassThroughDirect {
        length: u16,
        scsi_status: u8,
        path_id: u8,
        target_id: u8,
        lun: u8,
        cdb_length: u8,
        sense_info_length: u8,
        data_in: u8,
        data_transfer_length: u32,
        time_out_value: u32,
        data_buffer: *mut c_void,
        sense_info_offset: u32,
        cdb: [u8; 16],
    }

    #[repr(C)]
    struct ScsiPassThroughDirectWithBuffer {
        sptd: ScsiPassThroughDirect,
        filler: u32,
        sense: [u8; 32],
    }

    pub struct Win32SptiTransport {
        handle: HANDLE,
    }

    // Win32 device HANDLE is safe to send to a single dedicated burn worker thread.
    unsafe impl Send for Win32SptiTransport {}

    impl Win32SptiTransport {
        pub fn open(device_path: &str) -> Result<Self, String> {
            let wide: Vec<u16> = device_path.encode_utf16().chain(Some(0)).collect();
            let handle = unsafe {
                CreateFileW(
                    wide.as_ptr(),
                    GENERIC_READ | GENERIC_WRITE,
                    FILE_SHARE_READ | FILE_SHARE_WRITE,
                    null_mut(),
                    OPEN_EXISTING,
                    0,
                    null_mut(),
                )
            };
            if handle == INVALID_HANDLE_VALUE {
                let err = unsafe { GetLastError() };
                return Err(format!(
                    "Could not open optical drive {device_path} (Win32 error {err}). Run as Administrator or close Explorer/burners holding the drive."
                ));
            }
            Ok(Self { handle })
        }
    }

    impl Drop for Win32SptiTransport {
        fn drop(&mut self) {
            if self.handle != INVALID_HANDLE_VALUE {
                unsafe {
                    CloseHandle(self.handle);
                }
            }
        }
    }

    impl MmcTransport for Win32SptiTransport {
        fn execute(
            &mut self,
            cdb: &[u8],
            direction: TransferDirection,
            buffer: Option<&mut [u8]>,
            timeout_ms: u32,
        ) -> ScsiResult {
            if cdb.len() > 16 {
                return ScsiResult::transport_err("CDB exceeds 16 bytes");
            }
            let (data_ptr, data_len) = match buffer {
                Some(b) => (b.as_mut_ptr() as *mut c_void, b.len() as u32),
                None => (null_mut(), 0),
            };
            let data_in = match direction {
                TransferDirection::Write => SCSI_IOCTL_DATA_OUT,
                TransferDirection::Read => SCSI_IOCTL_DATA_IN,
                TransferDirection::None => SCSI_IOCTL_DATA_UNSPECIFIED,
            };

            let mut cdb_arr = [0u8; 16];
            cdb_arr[..cdb.len()].copy_from_slice(cdb);

            let mut req = ScsiPassThroughDirectWithBuffer {
                sptd: ScsiPassThroughDirect {
                    length: size_of::<ScsiPassThroughDirect>() as u16,
                    scsi_status: 0,
                    path_id: 0,
                    target_id: 0,
                    lun: 0,
                    cdb_length: cdb.len() as u8,
                    sense_info_length: 32,
                    data_in,
                    data_transfer_length: data_len,
                    time_out_value: (timeout_ms / 1000).max(5),
                    data_buffer: data_ptr,
                    sense_info_offset: offset_of!(ScsiPassThroughDirectWithBuffer, sense) as u32,
                    cdb: cdb_arr,
                },
                filler: 0,
                sense: [0u8; 32],
            };

            let mut bytes_returned: u32 = 0;
            let ok = unsafe {
                DeviceIoControl(
                    self.handle,
                    IOCTL_SCSI_PASS_THROUGH_DIRECT,
                    &mut req as *mut _ as *mut c_void,
                    size_of::<ScsiPassThroughDirectWithBuffer>() as u32,
                    &mut req as *mut _ as *mut c_void,
                    size_of::<ScsiPassThroughDirectWithBuffer>() as u32,
                    &mut bytes_returned,
                    null_mut(),
                )
            };

            if ok == 0 {
                let err = unsafe { GetLastError() };
                return ScsiResult::transport_err(format!(
                    "IOCTL_SCSI_PASS_THROUGH_DIRECT failed (Win32 error {err})"
                ));
            }

            let sense = SenseCode::from_sense_buffer(&req.sense);
            if req.sptd.scsi_status == 0 {
                ScsiResult::success(req.sptd.data_transfer_length as usize)
            } else {
                ScsiResult {
                    ok: false,
                    scsi_status: req.sptd.scsi_status,
                    sense,
                    bytes_transferred: req.sptd.data_transfer_length as usize,
                    transport_error: None,
                }
            }
        }
    }

    pub fn enumerate_physical_drives() -> Vec<OpticalDrive> {
        let mut drives = Vec::new();
        let mask = unsafe { GetLogicalDrives() };
        for i in 0..26u8 {
            if (mask & (1 << i)) == 0 {
                continue;
            }
            let letter = (b'A' + i) as char;
            let root = format!("{letter}:\\");
            let root_w: Vec<u16> = root.encode_utf16().chain(Some(0)).collect();
            let kind = unsafe { GetDriveTypeW(root_w.as_ptr()) };
            if kind != DRIVE_CDROM {
                continue;
            }
            let dev_path = format!(r"\\.\{letter}:");
            let mut vendor = "Optical".to_string();
            let mut product = format!("Drive ({letter}:)");
            let mut revision = String::new();

            if let Ok(mut transport) = Win32SptiTransport::open(&dev_path) {
                let mut buf = vec![0u8; 96];
                let res = transport.execute(&inquiry(96), TransferDirection::Read, Some(&mut buf), 5000);
                if res.ok {
                    let info = parse_inquiry(&buf);
                    if !info.vendor.is_empty() {
                        vendor = info.vendor;
                    }
                    if !info.product.is_empty() {
                        product = info.product;
                    }
                    revision = info.revision;
                }
            }

            let display_name = format!("{vendor} {product} ({letter}:)").trim().to_string();
            drives.push(OpticalDrive {
                id: dev_path,
                display_name,
                vendor,
                product,
                revision,
                is_virtual: false,
                virtual_profile: None,
            });
        }
        // Prefer real physical BD/DVD burners ahead of VM-emulated Virtual DVD-ROM drives.
        drives.sort_by_key(|d| {
            let p = d.product.to_ascii_uppercase();
            let v = d.vendor.to_ascii_uppercase();
            if p.contains("VIRTUAL") || v.contains("VIRTUAL") {
                2u8
            } else if p.contains("BD") {
                0u8
            } else {
                1u8
            }
        });
        drives
    }

    #[cfg(test)]
    mod win32_tests {
        use super::*;

        #[test]
        fn sptd_struct_matches_ntddscsi_abi() {
            #[cfg(target_pointer_width = "64")]
            assert_eq!(size_of::<ScsiPassThroughDirect>(), 56);
            #[cfg(target_pointer_width = "32")]
            assert_eq!(size_of::<ScsiPassThroughDirect>(), 44);
            assert!(
                offset_of!(ScsiPassThroughDirectWithBuffer, sense)
                    >= size_of::<ScsiPassThroughDirect>()
            );
        }

        #[test]
        fn win32_drive_enumeration_and_virtual_fallback_succeed() {
            let drives = list_available_drives();
            assert!(drives.iter().any(|d| d.id == "virtual://bdr"));
            assert!(drives.iter().any(|d| d.id == "virtual://dvdr"));
        }
    }
}

pub fn list_available_drives() -> Vec<OpticalDrive> {
    #[cfg(windows)]
    let mut drives = win32_spti::enumerate_physical_drives();
    #[cfg(not(windows))]
    let mut drives = Vec::new();

    drives.push(OpticalDrive::virtual_bdr());
    drives.push(OpticalDrive::virtual_dvdr());
    drives
}

pub fn open_transport(drive_id: &str) -> Result<Box<dyn MmcTransport>, String> {
    if drive_id == "virtual://bdr" {
        let mut t = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        t.simulated_mb_s = Some(64.0);
        return Ok(Box::new(t));
    }
    if drive_id == "virtual://dvdr" {
        let mut t = VirtualBurnerTransport::new(PROFILE_DVD_R_SEQ);
        t.simulated_mb_s = Some(32.0);
        return Ok(Box::new(t));
    }
    #[cfg(windows)]
    {
        let t = win32_spti::Win32SptiTransport::open(drive_id)?;
        Ok(Box::new(t))
    }
    #[cfg(not(windows))]
    {
        Err(format!(
            "Physical Win32 SCSI SPTI drive '{drive_id}' is only available on Windows. Use a Virtual Dry-Run Burner on this host."
        ))
    }
}
