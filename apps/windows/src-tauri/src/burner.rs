//! MMC-5 optical burning state machine for BD-R (25 GB) and DVD-R / DVD+R (4.7 GB).

use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use crate::mmc::{
    close_track_session, current_profile, detected_format_for_profile, get_configuration,
    get_performance_write_speeds, has_real_time_streaming_feature, inquiry, is_bdr_srm_profile,
    is_dvdr_profile, parse_disc_information, parse_format_capacities, parse_inquiry,
    parse_max_write_speed_kbs, performance_descriptor, prevent_allow_medium_removal, profile_name,
    read_disc_information, read_format_capacities, send_opc_information, set_streaming,
    start_stop_unit, synchronize_cache, test_unit_ready, write10, write12, BurnSpeed,
    CloseFunction, DiscFormat, BD_ONE_X_KBS, BYTES_PER_SECTOR, DVD_ONE_X_KBS,
    FEATURE_REAL_TIME_STREAMING, PAYLOAD_BYTES_PER_CLUSTER, PROFILE_DVD_PLUS_R,
    SECTORS_PER_CLUSTER,
};
use crate::spti::{MmcTransport, ScsiResult, TransferDirection};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscProbe {
    pub ready: bool,
    pub profile: u16,
    pub profile_name: String,
    pub detected_format: Option<DiscFormat>,
    pub disc_status: u8,
    pub is_blank: bool,
    pub zero_spare_areas: bool,
    pub supports_streaming_write12: bool,
    pub max_write_speed_kbs: Option<u32>,
    pub max_write_speed_x: Option<u32>,
    pub capacity_blocks: Option<u32>,
    pub vendor: String,
    pub product: String,
    pub warning: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BurnStage {
    Probing,
    SettingSpeed,
    Calibrating,
    Writing,
    Synchronizing,
    ClosingTrack,
    Finalizing,
    Ejecting,
    Completed,
    Cancelled,
    Failed,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BurnProgress {
    pub stage: BurnStage,
    pub clusters_written: u64,
    pub total_clusters: u64,
    pub bytes_written: u64,
    pub total_bytes: u64,
    pub radius_mm: f64,
    pub speed_mb_s: f64,
    pub elapsed_secs: f64,
    pub used_write10_fallback: bool,
    pub message: String,
}

pub struct BurnSession<'a> {
    transport: &'a mut dyn MmcTransport,
    poll_interval: Duration,
}

impl<'a> BurnSession<'a> {
    pub fn new(transport: &'a mut dyn MmcTransport) -> Self {
        Self {
            transport,
            poll_interval: Duration::from_millis(250),
        }
    }

    pub fn with_poll_interval(mut self, interval: Duration) -> Self {
        self.poll_interval = interval;
        self
    }

    fn exec_retry(
        &mut self,
        cdb: &[u8],
        dir: TransferDirection,
        mut buf: Option<&mut [u8]>,
        timeout_ms: u32,
    ) -> Result<ScsiResult, String> {
        for attempt in 0..40 {
            let res = self.transport.execute(
                cdb,
                dir,
                buf.as_deref_mut(),
                timeout_ms,
            );
            if res.ok {
                return Ok(res);
            }
            if let Some(sense) = res.sense {
                if sense.is_unit_attention() && attempt < 4 {
                    continue;
                }
                if sense.is_becoming_ready() && attempt < 39 {
                    thread::sleep(self.poll_interval);
                    continue;
                }
                return Err(sense.message());
            }
            if let Some(err) = res.transport_error {
                return Err(err);
            }
            return Err(format!("SCSI status 0x{:02X}", res.scsi_status));
        }
        Err("Drive stayed busy past retry window".to_string())
    }

    pub fn probe(&mut self) -> Result<DiscProbe, String> {
        // Test Unit Ready (best-effort wait for spin-up)
        let _ = self.exec_retry(&test_unit_ready(), TransferDirection::None, None, 10_000);

        let mut inq_buf = vec![0u8; 96];
        let inq_res = self.transport.execute(
            &inquiry(96),
            TransferDirection::Read,
            Some(&mut inq_buf),
            5_000,
        );
        let inq = if inq_res.ok {
            parse_inquiry(&inq_buf)
        } else {
            crate::mmc::InquiryInfo {
                vendor: String::new(),
                product: String::new(),
                revision: String::new(),
            }
        };

        let mut cfg_buf = vec![0u8; 16];
        self.exec_retry(
            &get_configuration(0x02, FEATURE_REAL_TIME_STREAMING, 16),
            TransferDirection::Read,
            Some(&mut cfg_buf),
            10_000,
        )?;
        let profile = current_profile(&cfg_buf);
        let supports_streaming = has_real_time_streaming_feature(&cfg_buf);
        let detected_format = detected_format_for_profile(profile);

        let mut di_buf = vec![0u8; 34];
        let di = match self.exec_retry(
            &read_disc_information(34),
            TransferDirection::Read,
            Some(&mut di_buf),
            10_000,
        ) {
            Ok(_) => parse_disc_information(&di_buf),
            Err(_) => crate::mmc::DiscInfo {
                disc_status: 0xFF,
                erasable: false,
                last_session_status: 0xFF,
            },
        };

        let mut fc_buf = vec![0u8; 252];
        let fc = self
            .exec_retry(
                &read_format_capacities(252),
                TransferDirection::Read,
                Some(&mut fc_buf),
                10_000,
            )
            .ok()
            .and_then(|_| parse_format_capacities(&fc_buf));

        let mut perf_buf = vec![0u8; 8 + 16 * 16];
        let max_kbs = self
            .exec_retry(
                &get_performance_write_speeds(16),
                TransferDirection::Read,
                Some(&mut perf_buf),
                10_000,
            )
            .ok()
            .and_then(|_| parse_max_write_speed_kbs(&perf_buf));

        let is_blank = di.disc_status == 0;
        let zero_spare_areas = match detected_format {
            Some(DiscFormat::Bdr) => fc.map(|c| !c.is_formatted()).unwrap_or(true),
            Some(DiscFormat::Dvdr) => true,
            None => false,
        };

        let max_write_speed_x = max_kbs.map(|kbs| {
            let one_x = match detected_format {
                Some(DiscFormat::Dvdr) => DVD_ONE_X_KBS,
                _ => BD_ONE_X_KBS,
            };
            ((kbs as f64) / (one_x as f64)).round().max(1.0) as u32
        });

        let warning = if detected_format.is_none() {
            Some(format!(
                "Unsupported disc profile: {} (0x{:04X}). Insert a blank 25 GB BD-R or 4.7 GB DVD-R / DVD+R.",
                profile_name(profile),
                profile
            ))
        } else if !is_blank {
            Some("Disc is not blank. Insert a fresh blank BD-R or DVD-R.".to_string())
        } else if !zero_spare_areas {
            Some(
                "BD-R has formatted spare areas (defect management enabled), which breaks hologram alignment."
                    .to_string(),
            )
        } else {
            None
        };

        let ready = detected_format.is_some() && is_blank && zero_spare_areas;

        Ok(DiscProbe {
            ready,
            profile,
            profile_name: profile_name(profile).to_string(),
            detected_format,
            disc_status: di.disc_status,
            is_blank,
            zero_spare_areas,
            supports_streaming_write12: supports_streaming,
            max_write_speed_kbs: max_kbs,
            max_write_speed_x,
            capacity_blocks: fc.map(|c| c.blocks),
            vendor: inq.vendor,
            product: inq.product,
            warning,
        })
    }

    pub fn eject(&mut self) -> Result<(), String> {
        let _ = self.transport.execute(
            &prevent_allow_medium_removal(false),
            TransferDirection::None,
            None,
            5_000,
        );
        self.exec_retry(
            &start_stop_unit(true, false, false),
            TransferDirection::None,
            None,
            15_000,
        )?;
        Ok(())
    }

    pub fn burn_iso_reader<R: Read, F: FnMut(BurnProgress)>(
        &mut self,
        reader: &mut R,
        total_bytes: u64,
        speed: BurnSpeed,
        eject_after: bool,
        cancel_flag: Option<&Arc<AtomicBool>>,
        mut on_progress: F,
    ) -> Result<BurnProgress, String> {
        if total_bytes == 0 || (total_bytes as usize) % PAYLOAD_BYTES_PER_CLUSTER != 0 {
            return Err(format!(
                "ISO size ({total_bytes} B) must be a positive multiple of 64 KiB clusters."
            ));
        }
        let total_clusters = total_bytes / (PAYLOAD_BYTES_PER_CLUSTER as u64);
        let total_sectors = (total_bytes / (BYTES_PER_SECTOR as u64)) as u32;
        let started = Instant::now();

        let emit = |stage: BurnStage,
                    clusters_written: u64,
                    used_write10: bool,
                    format: DiscFormat,
                    msg: &str,
                    cb: &mut F| {
            let elapsed = started.elapsed().as_secs_f64();
            let bytes_written = clusters_written * (PAYLOAD_BYTES_PER_CLUSTER as u64);
            let speed_mb_s = if elapsed > 0.05 {
                (bytes_written as f64) / 1_048_576.0 / elapsed
            } else {
                0.0
            };
            let radius_mm = estimate_radius_mm(clusters_written, format);
            let p = BurnProgress {
                stage,
                clusters_written,
                total_clusters,
                bytes_written,
                total_bytes,
                radius_mm,
                speed_mb_s,
                elapsed_secs: elapsed,
                used_write10_fallback: used_write10,
                message: msg.to_string(),
            };
            cb(p.clone());
            p
        };

        emit(
            BurnStage::Probing,
            0,
            false,
            DiscFormat::Bdr,
            "Probing optical drive and blank media...",
            &mut on_progress,
        );
        let probe = self.probe()?;
        let format = probe.detected_format.ok_or_else(|| {
            probe
                .warning
                .clone()
                .unwrap_or_else(|| "Unsupported optical disc profile".to_string())
        })?;
        if !probe.is_blank {
            return Err("Inserted disc is not blank.".to_string());
        }
        if !probe.zero_spare_areas {
            return Err(
                "BD-R has formatted spare areas; HoloDisc requires unformatted BD-R without defect management."
                    .to_string(),
            );
        }

        // SET STREAMING
        emit(
            BurnStage::SettingSpeed,
            0,
            false,
            format,
            "Configuring write speed...",
            &mut on_progress,
        );
        let write_kbs = speed.kilobytes_per_second(format);
        let mut perf_desc = performance_descriptor(
            0,
            total_sectors.saturating_sub(1),
            write_kbs,
            write_kbs,
            false,
        );
        let _ = self.exec_retry(
            &set_streaming(perf_desc.len() as u16),
            TransferDirection::Write,
            Some(&mut perf_desc),
            10_000,
        );

        // SEND OPC INFORMATION
        emit(
            BurnStage::Calibrating,
            0,
            false,
            format,
            "Calibrating laser write power (OPC)...",
            &mut on_progress,
        );
        let _ = self.exec_retry(
            &send_opc_information(true),
            TransferDirection::None,
            None,
            60_000,
        );

        // Write in 4-cluster (256 KiB = 128 sector) batches to keep USB drives fed.
        const BATCH_CLUSTERS: usize = 4;
        let mut batch_buf = vec![0u8; BATCH_CLUSTERS * PAYLOAD_BYTES_PER_CLUSTER];
        let mut use_write12 = is_bdr_srm_profile(probe.profile) && probe.supports_streaming_write12;
        let mut used_write10_fallback = !use_write12;
        let mut clusters_written: u64 = 0;

        emit(
            BurnStage::Writing,
            0,
            used_write10_fallback,
            format,
            "Writing optical hologram spiral...",
            &mut on_progress,
        );

        while clusters_written < total_clusters {
            if let Some(flag) = cancel_flag {
                if flag.load(Ordering::Relaxed) {
                    let _ = self.exec_retry(
                        &synchronize_cache(false),
                        TransferDirection::None,
                        None,
                        60_000,
                    );
                    return Ok(emit(
                        BurnStage::Cancelled,
                        clusters_written,
                        used_write10_fallback,
                        format,
                        "Burn cancelled; drive cache flushed.",
                        &mut on_progress,
                    ));
                }
            }

            let count = ((total_clusters - clusters_written) as usize).min(BATCH_CLUSTERS);
            let byte_len = count * PAYLOAD_BYTES_PER_CLUSTER;
            let sector_len = (count * SECTORS_PER_CLUSTER) as u32;
            let lba = (clusters_written * (SECTORS_PER_CLUSTER as u64)) as u32;

            reader
                .read_exact(&mut batch_buf[..byte_len])
                .map_err(|e| format!("Failed reading ISO payload: {e}"))?;

            if use_write12 {
                let cdb = write12(lba, sector_len, true);
                let res = self.transport.execute(
                    &cdb,
                    TransferDirection::Write,
                    Some(&mut batch_buf[..byte_len]),
                    60_000,
                );
                if !res.ok {
                    if let Some(sense) = res.sense {
                        if sense.key == 0x05 && sense.asc == 0x24 {
                            // Drive rejected WRITE(12) streaming bit; fall back cleanly to WRITE(10).
                            use_write12 = false;
                            used_write10_fallback = true;
                        } else {
                            return Err(sense.message());
                        }
                    } else if let Some(err) = res.transport_error {
                        return Err(err);
                    } else {
                        return Err(format!("WRITE(12) failed with status 0x{:02X}", res.scsi_status));
                    }
                }
            }

            if !use_write12 {
                let cdb = write10(lba, sector_len as u16);
                self.exec_retry(
                    &cdb,
                    TransferDirection::Write,
                    Some(&mut batch_buf[..byte_len]),
                    60_000,
                )?;
            }

            clusters_written += count as u64;
            emit(
                BurnStage::Writing,
                clusters_written,
                used_write10_fallback,
                format,
                "Writing optical hologram spiral...",
                &mut on_progress,
            );
        }

        // SYNCHRONIZE CACHE
        emit(
            BurnStage::Synchronizing,
            clusters_written,
            used_write10_fallback,
            format,
            "Flushing drive write buffer...",
            &mut on_progress,
        );
        self.exec_retry(
            &synchronize_cache(false),
            TransferDirection::None,
            None,
            120_000,
        )?;

        // Finalize per disc profile (BD-R SRM vs DVD-R vs DVD+R)
        if is_dvdr_profile(probe.profile) {
            emit(
                BurnStage::Finalizing,
                clusters_written,
                used_write10_fallback,
                format,
                "Closing DVD session...",
                &mut on_progress,
            );
            self.exec_retry(
                &close_track_session(CloseFunction::CloseSession, 1, false),
                TransferDirection::None,
                None,
                180_000,
            )?;
            if probe.profile == PROFILE_DVD_PLUS_R {
                let _ = self.exec_retry(
                    &close_track_session(CloseFunction::Finalize, 0, false),
                    TransferDirection::None,
                    None,
                    180_000,
                );
            }
        } else {
            emit(
                BurnStage::ClosingTrack,
                clusters_written,
                used_write10_fallback,
                format,
                "Closing BD-R track...",
                &mut on_progress,
            );
            self.exec_retry(
                &close_track_session(CloseFunction::CloseTrack, 1, false),
                TransferDirection::None,
                None,
                180_000,
            )?;
            emit(
                BurnStage::Finalizing,
                clusters_written,
                used_write10_fallback,
                format,
                "Finalizing BD-R session...",
                &mut on_progress,
            );
            self.exec_retry(
                &close_track_session(CloseFunction::Finalize, 0, false),
                TransferDirection::None,
                None,
                180_000,
            )?;
        }

        // Re-read disc info after finalization
        let mut final_di = vec![0u8; 34];
        let _ = self.exec_retry(
            &read_disc_information(34),
            TransferDirection::Read,
            Some(&mut final_di),
            15_000,
        );

        if eject_after {
            emit(
                BurnStage::Ejecting,
                clusters_written,
                used_write10_fallback,
                format,
                "Ejecting finished disc...",
                &mut on_progress,
            );
            let _ = self.eject();
        }

        Ok(emit(
            BurnStage::Completed,
            clusters_written,
            used_write10_fallback,
            format,
            "Burn completed successfully.",
            &mut on_progress,
        ))
    }

    pub fn burn_iso_path<F: FnMut(BurnProgress)>(
        &mut self,
        iso_path: &Path,
        speed: BurnSpeed,
        eject_after: bool,
        cancel_flag: Option<&Arc<AtomicBool>>,
        on_progress: F,
    ) -> Result<BurnProgress, String> {
        let mut file = File::open(iso_path)
            .map_err(|e| format!("Could not open ISO '{}': {e}", iso_path.display()))?;
        let total_bytes = file
            .metadata()
            .map_err(|e| format!("Could not stat ISO: {e}"))?
            .len();
        self.burn_iso_reader(&mut file, total_bytes, speed, eject_after, cancel_flag, on_progress)
    }
}

fn estimate_radius_mm(clusters: u64, format: DiscFormat) -> f64 {
    let r0 = 24.0_f64;
    let (pitch_mm, cluster_len_mm) = match format {
        DiscFormat::Bdr => (0.00032, 117.16368),
        DiscFormat::Dvdr => (0.00074, 165.0688),
    };
    let arc = (clusters as f64) * cluster_len_mm;
    (r0 * r0 + (arc * pitch_mm) / std::f64::consts::PI).sqrt()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mmc::{PROFILE_BD_R_SRM, PROFILE_DVD_PLUS_R, PROFILE_DVD_R_SEQ};
    use crate::spti::VirtualBurnerTransport;
    use std::io::Cursor;

    #[test]
    fn bdr_virtual_burn_uses_write12_streaming_and_finalizes() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        let iso = vec![0xAAu8; 64 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let mut stages = Vec::new();
        let final_p = BurnSession::new(&mut transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (64 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                false,
                None,
                |p| {
                    if stages.last().copied() != Some(p.stage) {
                        stages.push(p.stage);
                    }
                },
            )
            .unwrap();

        assert_eq!(
            stages,
            vec![
                BurnStage::Probing,
                BurnStage::SettingSpeed,
                BurnStage::Calibrating,
                BurnStage::Writing,
                BurnStage::Synchronizing,
                BurnStage::ClosingTrack,
                BurnStage::Finalizing,
                BurnStage::Completed
            ]
        );
        assert_eq!(final_p.clusters_written, 64);
        assert!(!final_p.used_write10_fallback);
        assert!(transport.finalized);
        assert_eq!(transport.bytes_written, (64 * PAYLOAD_BYTES_PER_CLUSTER) as u64);

        let log = transport.recorded_log();
        let write12s: Vec<_> = log.iter().filter(|c| c[0] == 0xAA).collect();
        assert_eq!(write12s.len(), 16);
        assert!(write12s.iter().all(|c| c[10] == 0x80));
        let closes: Vec<u8> = log.iter().filter(|c| c[0] == 0x5B).map(|c| c[2]).collect();
        assert_eq!(closes, vec![0x01, 0x06]);
    }

    #[test]
    fn bdr_falls_back_to_write10_when_streaming_unsupported() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.supports_write12_streaming = false;
        let iso = vec![0x55u8; 32 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let final_p = BurnSession::new(&mut transport)
            .burn_iso_reader(
                &mut cursor,
                (32 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X2,
                false,
                None,
                |_| {},
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Completed);
        assert!(final_p.used_write10_fallback);
        assert_eq!(
            transport.recorded_log().iter().filter(|c| c[0] == 0x2A).count(),
            8
        );
    }

    #[test]
    fn dvdr_and_dvdplusr_probe_burn_and_eject() {
        for profile in [PROFILE_DVD_R_SEQ, PROFILE_DVD_PLUS_R] {
            let mut transport = VirtualBurnerTransport::new(profile);
            let iso = vec![0x33u8; 16 * PAYLOAD_BYTES_PER_CLUSTER];
            let mut cursor = Cursor::new(iso);
            let final_p = BurnSession::new(&mut transport)
                .burn_iso_reader(
                    &mut cursor,
                    (16 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                    BurnSpeed::X4,
                    true,
                    None,
                    |_| {},
                )
                .unwrap();

            assert_eq!(final_p.stage, BurnStage::Completed);
            assert!(transport.finalized);
            assert!(transport.ejected);
            assert_eq!(
                transport.bytes_written,
                (16 * PAYLOAD_BYTES_PER_CLUSTER) as u64
            );
        }
    }

    #[test]
    fn rejects_formatted_spare_area_bdr() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.formatted_spare_areas = true;
        let iso = vec![0u8; 8 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let err = BurnSession::new(&mut transport)
            .burn_iso_reader(
                &mut cursor,
                (8 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X2,
                false,
                None,
                |_| {},
            )
            .unwrap_err();
        assert!(err.contains("spare areas"));
    }

    #[test]
    fn cancellation_flushes_cache_and_skips_close() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        let iso = vec![0u8; 32 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel_clone = cancel.clone();

        let final_p = BurnSession::new(&mut transport)
            .burn_iso_reader(
                &mut cursor,
                (32 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X2,
                false,
                Some(&cancel),
                move |p| {
                    if p.stage == BurnStage::Writing && p.clusters_written >= 8 {
                        cancel_clone.store(true, Ordering::Relaxed);
                    }
                },
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Cancelled);
        assert!(!transport.finalized);
        let log = transport.recorded_log();
        assert!(log.iter().any(|c| c[0] == 0x35));
        assert!(!log.iter().any(|c| c[0] == 0x5B));
    }
}
