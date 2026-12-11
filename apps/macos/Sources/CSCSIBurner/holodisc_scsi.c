#include "holodisc_scsi.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/scsi/SCSITaskLib.h>
#include <IOKit/scsi/SCSICommandOperationCodes.h>
#include <stdlib.h>
#include <string.h>

struct hd_drive {
    IOCFPlugInInterface **plugin;
    MMCDeviceInterface **mmc;
    SCSITaskDeviceInterface **device;
    SCSITaskInterface **task;
    int exclusive;
    int owns_device; /* device interface came from QueryInterface (fallback path) */
};

/* ------------------------------------------------------------ helpers -- */

static void copy_cfstring(CFTypeRef value, char *out, size_t cap) {
    out[0] = 0;
    if (value == NULL || CFGetTypeID(value) != CFStringGetTypeID()) return;
    if (!CFStringGetCString((CFStringRef)value, out, (CFIndex)cap, kCFStringEncodingUTF8)) out[0] = 0;
    /* Trim trailing blanks that INQUIRY strings are padded with. */
    size_t n = strlen(out);
    while (n > 0 && (out[n - 1] == ' ' || out[n - 1] == '\t')) out[--n] = 0;
}

static CFTypeRef search_property(io_registry_entry_t entry, CFStringRef key, IOOptionBits options) {
    return IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key, kCFAllocatorDefault, options);
}

/* Walk up the service plane to the node that publishes the SCSITask user client. */
static io_registry_entry_t authoring_ancestor(io_registry_entry_t start) {
    io_registry_entry_t current = start;
    IOObjectRetain(current);
    for (int depth = 0; depth < 12 && current != IO_OBJECT_NULL; depth++) {
        CFTypeRef category = IORegistryEntryCreateCFProperty(current, CFSTR(kIOPropertySCSITaskDeviceCategory),
                                                             kCFAllocatorDefault, 0);
        if (category != NULL) {
            CFRelease(category);
            return current;
        }
        io_registry_entry_t parent = IO_OBJECT_NULL;
        kern_return_t kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent);
        IOObjectRelease(current);
        current = (kr == KERN_SUCCESS) ? parent : IO_OBJECT_NULL;
    }
    if (current != IO_OBJECT_NULL) IOObjectRelease(current);
    return IO_OBJECT_NULL;
}

static void fill_info(io_registry_entry_t service, io_registry_entry_t authoring, int kind, hd_drive_info *info) {
    memset(info, 0, sizeof(*info));
    uint64_t entry_id = 0;
    IORegistryEntryGetRegistryEntryID(authoring != IO_OBJECT_NULL ? authoring : service, &entry_id);
    info->entry_id = entry_id;
    info->kind = kind;

    IOOptionBits up = kIORegistryIterateRecursively | kIORegistryIterateParents;
    CFTypeRef chars = search_property(service, CFSTR("Device Characteristics"), up);
    if (chars != NULL && CFGetTypeID(chars) == CFDictionaryGetTypeID()) {
        CFDictionaryRef dict = (CFDictionaryRef)chars;
        copy_cfstring(CFDictionaryGetValue(dict, CFSTR("Vendor Name")), info->vendor, HD_STRING_MAX);
        copy_cfstring(CFDictionaryGetValue(dict, CFSTR("Product Name")), info->product, HD_STRING_MAX);
        copy_cfstring(CFDictionaryGetValue(dict, CFSTR("Product Revision Level")), info->revision, HD_STRING_MAX);
    }
    if (chars != NULL) CFRelease(chars);

    CFTypeRef proto = search_property(service, CFSTR("Protocol Characteristics"), up);
    if (proto != NULL && CFGetTypeID(proto) == CFDictionaryGetTypeID()) {
        copy_cfstring(CFDictionaryGetValue((CFDictionaryRef)proto, CFSTR("Physical Interconnect")),
                      info->interconnect, HD_STRING_MAX);
    }
    if (proto != NULL) CFRelease(proto);

    /* The IOMedia child (and its BSD name) only exists while media is loaded. */
    CFTypeRef bsd = search_property(service, CFSTR("BSD Name"), kIORegistryIterateRecursively);
    if (bsd != NULL) {
        copy_cfstring(bsd, info->bsd_name, HD_STRING_MAX);
        info->has_media = info->bsd_name[0] != 0;
        CFRelease(bsd);
    }
}

static int contains_id(const uint64_t *ids, int32_t count, uint64_t id) {
    for (int32_t i = 0; i < count; i++)
        if (ids[i] == id) return 1;
    return 0;
}

/* -------------------------------------------------------- enumeration -- */

int32_t hd_enumerate_drives(hd_drive_info *out, int32_t capacity) {
    static const char *classes[] = {"IOBDServices", "IODVDServices", "IOCompactDiscServices"};
    static const int kinds[] = {HD_DRIVE_KIND_BD, HD_DRIVE_KIND_DVD, HD_DRIVE_KIND_CD};
    uint64_t seen[64];
    int32_t count = 0;

    for (int c = 0; c < 3; c++) {
        io_iterator_t iter = IO_OBJECT_NULL;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(classes[c]), &iter) != KERN_SUCCESS)
            continue;
        io_service_t service;
        while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
            io_registry_entry_t authoring = authoring_ancestor(service);
            hd_drive_info info;
            fill_info(service, authoring, kinds[c], &info);
            if (authoring != IO_OBJECT_NULL) IOObjectRelease(authoring);
            IOObjectRelease(service);
            if (contains_id(seen, count < 64 ? count : 64, info.entry_id)) continue;
            if (count < 64) seen[count] = info.entry_id;
            if (count < capacity && out != NULL) out[count] = info;
            count++;
        }
        IOObjectRelease(iter);
    }

    /* Authoring devices that publish no block-storage nub (empty tray on some bridges). */
    CFMutableDictionaryRef match = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
    CFMutableDictionaryRef props = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                             &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(props, CFSTR(kIOPropertySCSITaskDeviceCategory), CFSTR(kIOPropertySCSITaskAuthoringDevice));
    CFDictionarySetValue(match, CFSTR(kIOPropertyMatchKey), props);
    CFRelease(props);
    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &iter) == KERN_SUCCESS) {
        io_service_t service;
        while ((service = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
            hd_drive_info info;
            fill_info(service, service, HD_DRIVE_KIND_DVD, &info);
            IOObjectRelease(service);
            if (contains_id(seen, count < 64 ? count : 64, info.entry_id)) continue;
            if (count < 64) seen[count] = info.entry_id;
            if (count < capacity && out != NULL) out[count] = info;
            count++;
        }
        IOObjectRelease(iter);
    }
    return count;
}

/* ---------------------------------------------------------- open/close -- */

static int open_via_mmc(io_service_t service, hd_drive *drive) {
    SInt32 score = 0;
    IOCFPlugInInterface **plugin = NULL;
    if (IOCreatePlugInInterfaceForService(service, kIOMMCDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin,
                                          &score) != kIOReturnSuccess || plugin == NULL)
        return 0;
    MMCDeviceInterface **mmc = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOMMCDeviceInterfaceID), (LPVOID *)&mmc);
    if (hr != S_OK || mmc == NULL) {
        IODestroyPlugInInterface(plugin);
        return 0;
    }
    SCSITaskDeviceInterface **device = (*mmc)->GetSCSITaskDeviceInterface(mmc);
    if (device == NULL) {
        (*mmc)->Release(mmc);
        IODestroyPlugInInterface(plugin);
        return 0;
    }
    drive->plugin = plugin;
    drive->mmc = mmc;
    drive->device = device;
    drive->owns_device = 0;
    return 1;
}

static int open_via_scsi_task(io_service_t service, hd_drive *drive) {
    SInt32 score = 0;
    IOCFPlugInInterface **plugin = NULL;
    if (IOCreatePlugInInterfaceForService(service, kIOSCSITaskDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin,
                                          &score) != kIOReturnSuccess || plugin == NULL)
        return 0;
    SCSITaskDeviceInterface **device = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOSCSITaskDeviceInterfaceID), (LPVOID *)&device);
    if (hr != S_OK || device == NULL) {
        IODestroyPlugInInterface(plugin);
        return 0;
    }
    drive->plugin = plugin;
    drive->mmc = NULL;
    drive->device = device;
    drive->owns_device = 1;
    return 1;
}

hd_drive *hd_open_drive(uint64_t entry_id, int32_t *out_error) {
    if (out_error) *out_error = kIOReturnSuccess;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(entry_id));
    if (service == IO_OBJECT_NULL) {
        if (out_error) *out_error = kIOReturnNoDevice;
        return NULL;
    }
    io_registry_entry_t authoring = authoring_ancestor(service);
    if (authoring == IO_OBJECT_NULL) {
        IOObjectRelease(service);
        if (out_error) *out_error = kIOReturnUnsupported;
        return NULL;
    }
    io_service_t target = authoring;

    hd_drive *drive = calloc(1, sizeof(hd_drive));
    if (drive == NULL) {
        if (authoring != IO_OBJECT_NULL) IOObjectRelease(authoring);
        IOObjectRelease(service);
        if (out_error) *out_error = kIOReturnNoMemory;
        return NULL;
    }
    int ok = open_via_mmc(target, drive) || open_via_scsi_task(target, drive);
    if (authoring != IO_OBJECT_NULL) IOObjectRelease(authoring);
    IOObjectRelease(service);
    if (!ok) {
        free(drive);
        if (out_error) *out_error = kIOReturnUnsupported;
        return NULL;
    }

    IOReturn kr = (*drive->device)->ObtainExclusiveAccess(drive->device);
    if (kr != kIOReturnSuccess) {
        if (out_error) *out_error = kr;
        hd_close_drive(drive);
        return NULL;
    }
    drive->exclusive = 1;
    drive->task = (*drive->device)->CreateSCSITask(drive->device);
    if (drive->task == NULL) {
        if (out_error) *out_error = kIOReturnNoResources;
        hd_close_drive(drive);
        return NULL;
    }
    return drive;
}

void hd_close_drive(hd_drive *drive) {
    if (drive == NULL) return;
    if (drive->task != NULL) {
        (*drive->task)->Release(drive->task);
        drive->task = NULL;
    }
    if (drive->exclusive && drive->device != NULL) {
        (*drive->device)->ReleaseExclusiveAccess(drive->device);
        drive->exclusive = 0;
    }
    if (drive->owns_device && drive->device != NULL) {
        (*drive->device)->Release(drive->device);
    }
    drive->device = NULL;
    if (drive->mmc != NULL) {
        (*drive->mmc)->Release(drive->mmc);
        drive->mmc = NULL;
    }
    if (drive->plugin != NULL) {
        IODestroyPlugInInterface(drive->plugin);
        drive->plugin = NULL;
    }
    free(drive);
}

/* ------------------------------------------------------------- execute -- */

hd_exec_result hd_exec_cdb(hd_drive *drive, const uint8_t *cdb, uint8_t cdb_length, void *buffer, uint64_t length,
                           int32_t direction, uint32_t timeout_ms) {
    hd_exec_result result;
    memset(&result, 0, sizeof(result));
    if (drive == NULL || drive->task == NULL || cdb == NULL || cdb_length < 6 || cdb_length > 16) {
        result.io_return = kIOReturnBadArgument;
        return result;
    }
    if (direction != HD_DIR_NONE && direction != HD_DIR_WRITE && direction != HD_DIR_READ) {
        result.io_return = kIOReturnBadArgument;
        return result;
    }
    if (direction != HD_DIR_NONE && length > 0 && buffer == NULL) {
        result.io_return = kIOReturnBadArgument;
        return result;
    }
    SCSITaskInterface **task = drive->task;
    uint8_t cdb_copy[16];
    memset(cdb_copy, 0, sizeof(cdb_copy));
    memcpy(cdb_copy, cdb, cdb_length);

    IOReturn kr = (*task)->SetCommandDescriptorBlock(task, cdb_copy, cdb_length);
    if (kr == kIOReturnSuccess) {
        if (buffer != NULL && length > 0 && direction != HD_DIR_NONE) {
            SCSITaskSGElement element;
            element.address = (IOVirtualAddress)(uintptr_t)buffer;
            element.length = (IOByteCount)length;
            UInt8 dir = direction == HD_DIR_WRITE ? kSCSIDataTransfer_FromInitiatorToTarget
                                                  : kSCSIDataTransfer_FromTargetToInitiator;
            kr = (*task)->SetScatterGatherEntries(task, &element, 1, length, dir);
        } else {
            kr = (*task)->SetScatterGatherEntries(task, NULL, 0, 0, kSCSIDataTransfer_NoDataTransfer);
        }
    }
    if (kr == kIOReturnSuccess) kr = (*task)->SetTimeoutDuration(task, timeout_ms);
    if (kr != kIOReturnSuccess) {
        result.io_return = kr;
        return result;
    }

    SCSI_Sense_Data sense;
    memset(&sense, 0, sizeof(sense));
    SCSITaskStatus status = kSCSITaskStatus_No_Status;
    UInt64 transferred = 0;
    kr = (*task)->ExecuteTaskSync(task, &sense, &status, &transferred);
    result.io_return = kr;
    result.scsi_status = (uint8_t)status;
    result.transferred = transferred;
    if (status == kSCSITaskStatus_CHECK_CONDITION) {
        result.sense_key = sense.SENSE_KEY & 0x0F;
        result.asc = sense.ADDITIONAL_SENSE_CODE;
        result.ascq = sense.ADDITIONAL_SENSE_CODE_QUALIFIER;
    }
    return result;
}
