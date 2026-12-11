#ifndef HOLODISC_SCSI_H
#define HOLODISC_SCSI_H

/*
 * Thin IOKit SCSITaskLib bridge for raw MMC-5 command execution on optical
 * burners (BD / DVD / CD authoring devices). Everything Swift needs is plain
 * C data: no CoreFoundation types cross the boundary.
 */

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define HD_STRING_MAX 64

/* Device class the drive was discovered through. */
typedef enum {
    HD_DRIVE_KIND_CD = 0,
    HD_DRIVE_KIND_DVD = 1,
    HD_DRIVE_KIND_BD = 2,
} hd_drive_kind;

typedef struct {
    /* IORegistry entry ID of the authoring service (stable while attached). */
    uint64_t entry_id;
    char vendor[HD_STRING_MAX];
    char product[HD_STRING_MAX];
    char revision[HD_STRING_MAX];
    /* "disk4" when media is present, empty when the tray is empty. */
    char bsd_name[HD_STRING_MAX];
    /* "USB", "SATA", "Thunderbolt"… from the protocol characteristics. */
    char interconnect[HD_STRING_MAX];
    int32_t kind;
    int32_t has_media;
} hd_drive_info;

/* Transfer directions (match kSCSIDataTransfer_*). */
#define HD_DIR_NONE 0
#define HD_DIR_WRITE 1
#define HD_DIR_READ 2

typedef struct {
    int32_t io_return;       /* IOReturn of ExecuteTaskSync / setup. */
    uint8_t scsi_status;     /* SCSITaskStatus (0 = GOOD, 2 = CHECK CONDITION). */
    uint8_t sense_key;
    uint8_t asc;
    uint8_t ascq;
    uint64_t transferred;    /* Realized transfer count in bytes. */
} hd_exec_result;

typedef struct hd_drive hd_drive;

/*
 * Fill up to `capacity` entries; returns the number of drives found (may be
 * larger than capacity). Scans IOBDServices, IODVDServices and
 * IOCompactDiscServices plus authoring devices without block storage (empty
 * trays on some USB bridges) so empty drives still appear.
 */
int32_t hd_enumerate_drives(hd_drive_info *out, int32_t capacity);

/*
 * Open the drive by registry entry ID: MMC user client first (falling back to
 * the SCSITask device user client), obtain exclusive access and create a task.
 * Returns NULL on failure and writes the IOReturn to `out_error`.
 */
hd_drive *hd_open_drive(uint64_t entry_id, int32_t *out_error);

/*
 * Execute one CDB (6–16 bytes). `buffer`/`length` describe the data phase;
 * `direction` is HD_DIR_NONE / HD_DIR_WRITE / HD_DIR_READ.
 */
hd_exec_result hd_exec_cdb(hd_drive *drive,
                           const uint8_t *cdb, uint8_t cdb_length,
                           void *buffer, uint64_t length,
                           int32_t direction,
                           uint32_t timeout_ms);

/* Release task, exclusive access, MMC/SCSI interfaces and the plug-in. */
void hd_close_drive(hd_drive *drive);

#ifdef __cplusplus
}
#endif

#endif /* HOLODISC_SCSI_H */
