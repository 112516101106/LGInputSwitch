#include "ddc.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreate(CFAllocatorRef allocator);
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);

// Check whether any ancestor of a DCPAVServiceProxy is AppleDCPMCDP29XX
static bool service_has_mcdp29xx_ancestor(io_service_t svc) {
    io_registry_entry_t cur = svc;
    IOObjectRetain(cur);
    bool found = false;

    for (int depth = 0; depth < 8 && cur != IO_OBJECT_NULL; depth++) {
        CFTypeRef prop = IORegistryEntryCreateCFProperty(cur, CFSTR("EPICProviderClass"), kCFAllocatorDefault, 0);
        if (prop) {
            if (CFGetTypeID(prop) == CFStringGetTypeID()) {
                char buf[128] = {0};
                if (CFStringGetCString((CFStringRef)prop, buf, sizeof(buf), kCFStringEncodingUTF8)) {
                    if (strstr(buf, "MCDP29") != NULL) {
                        found = true;
                    }
                }
            }
            CFRelease(prop);
        }
        if (found) break;

        io_registry_entry_t parent = IO_OBJECT_NULL;
        if (IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent) != KERN_SUCCESS) {
            break;
        }
        IOObjectRelease(cur);
        cur = parent;
    }

    if (cur != IO_OBJECT_NULL) IOObjectRelease(cur);
    return found;
}

static bool service_is_external(io_service_t svc) {
    CFTypeRef loc = IORegistryEntryCreateCFProperty(svc, CFSTR("Location"), kCFAllocatorDefault, 0);
    if (!loc) return true;
    bool ext = true;
    if (CFGetTypeID(loc) == CFStringGetTypeID()) {
        char buf[64] = {0};
        if (CFStringGetCString((CFStringRef)loc, buf, sizeof(buf), kCFStringEncodingUTF8)) {
            if (strcmp(buf, "Embedded") == 0) ext = false;
        }
    }
    CFRelease(loc);
    return ext;
}

static bool try_read_vcp_on(IOAVServiceRef av, uint32_t chip_addr, uint8_t vcp, int *out_cur, int *out_max) {
    uint8_t pkt[4];
    pkt[0] = 0x82;
    pkt[1] = 0x01;
    pkt[2] = vcp;
    pkt[3] = (uint8_t)(0x6E ^ 0x51 ^ pkt[0] ^ pkt[1] ^ pkt[2]);

    uint32_t rd_off = (chip_addr == 0xB7) ? 0x51 : 0x00;

    for (int attempt = 0; attempt < 2; attempt++) {
        if (IOAVServiceWriteI2C(av, chip_addr, 0x51, pkt, sizeof(pkt)) != kIOReturnSuccess) {
            usleep(20000);
            continue;
        }
        usleep(45000);
        uint8_t r[12] = {0};
        if (IOAVServiceReadI2C(av, chip_addr, rd_off, r, sizeof(r)) != kIOReturnSuccess) {
            usleep(20000);
            continue;
        }
        if (r[0] == 0x6E && r[2] == 0x02 && r[4] == vcp) {
            int maxv = ((int)r[6] << 8) | r[7];
            int curv = ((int)r[8] << 8) | r[9];
            if (out_cur) *out_cur = curv;
            if (out_max) *out_max = maxv;
            return true;
        }
        usleep(30000);
    }
    return false;
}

static bool read_edid_block(IOAVServiceRef av, uint8_t edid[128]) {
    memset(edid, 0, 128);
    if (IOAVServiceReadI2C(av, 0x50, 0x00, edid, 128) != kIOReturnSuccess) {
        return false;
    }
    static const uint8_t hdr[8] = {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    return memcmp(edid, hdr, 8) == 0;
}

static void decode_edid_vendor(const uint8_t edid[128], char out_vendor[4]) {
    uint16_t mfg = ((uint16_t)edid[8] << 8) | edid[9];
    out_vendor[0] = (char)('@' + ((mfg >> 10) & 0x1F));
    out_vendor[1] = (char)('@' + ((mfg >> 5) & 0x1F));
    out_vendor[2] = (char)('@' + (mfg & 0x1F));
    out_vendor[3] = '\0';
}

// Returns 1 if LG (PNP "GSM"), 0 if confirmed non-LG monitor, -1 if EDID unreadable
static int edid_detect_vendor_lg(IOAVServiceRef av, char *out_vendor, char *out_name, size_t out_name_size) {
    if (out_name && out_name_size > 0) snprintf(out_name, out_name_size, "External Display");
    if (out_vendor) out_vendor[0] = '\0';

    uint8_t edid[128];
    if (!read_edid_block(av, edid)) return -1;

    char vendor[4] = {0};
    decode_edid_vendor(edid, vendor);
    if (out_vendor) memcpy(out_vendor, vendor, 4);

    if (out_name && out_name_size > 0) {
        for (int off = 54; off <= 108; off += 18) {
            if (edid[off] == 0x00 && edid[off + 1] == 0x00 && edid[off + 2] == 0x00 && edid[off + 3] == 0xFC) {
                char name[14] = {0};
                memcpy(name, &edid[off + 5], 13);
                for (int i = 12; i >= 0; i--) {
                    if (name[i] == '\n' || name[i] == '\r' || name[i] == ' ' || name[i] == '\0') {
                        name[i] = '\0';
                    } else {
                        break;
                    }
                }
                if (name[0] != '\0') {
                    snprintf(out_name, out_name_size, "%s", name);
                    break;
                }
            }
        }
    }

    return (strcmp(vendor, "GSM") == 0) ? 1 : 0;
}

static IOAVServiceRef open_external_av_service(bool *out_mcdp, uint32_t *out_chip) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS) {
        io_service_t svc;
        while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
            if (!service_is_external(svc)) {
                IOObjectRelease(svc);
                continue;
            }
            bool is_mcdp = service_has_mcdp29xx_ancestor(svc);
            IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, svc);
            IOObjectRelease(svc);
            if (av) {
                uint32_t preferred = is_mcdp ? 0xB7 : 0x37;
                uint32_t fallback  = is_mcdp ? 0x37 : 0xB7;
                int tmp = 0;
                if (try_read_vcp_on(av, preferred, 0x10, &tmp, NULL)) {
                    if (out_mcdp) *out_mcdp = (preferred == 0xB7);
                    if (out_chip) *out_chip = preferred;
                    IOObjectRelease(iter);
                    return av;
                }
                if (try_read_vcp_on(av, fallback, 0x10, &tmp, NULL)) {
                    if (out_mcdp) *out_mcdp = (fallback == 0xB7);
                    if (out_chip) *out_chip = fallback;
                    IOObjectRelease(iter);
                    return av;
                }
                // Even if brightness read fails, return first external AV service with preferred chip
                if (out_mcdp) *out_mcdp = is_mcdp;
                if (out_chip) *out_chip = preferred;
                IOObjectRelease(iter);
                return av;
            }
        }
        IOObjectRelease(iter);
    }

    // Fallback to IOAVServiceCreate
    IOAVServiceRef av = IOAVServiceCreate(kCFAllocatorDefault);
    if (av) {
        int tmp = 0;
        if (try_read_vcp_on(av, 0x37, 0x10, &tmp, NULL)) {
            if (out_mcdp) *out_mcdp = false;
            if (out_chip) *out_chip = 0x37;
        } else if (try_read_vcp_on(av, 0xB7, 0x10, &tmp, NULL)) {
            if (out_mcdp) *out_mcdp = true;
            if (out_chip) *out_chip = 0xB7;
        } else {
            if (out_mcdp) *out_mcdp = false;
            if (out_chip) *out_chip = 0x37;
        }
    }
    return av;
}

lg_ddc_info_t lg_ddc_probe(void) {
    lg_ddc_info_t info;
    memset(&info, 0, sizeof(info));
    info.brightness = -1;
    info.max_brightness = -1;

    bool is_mcdp = false;
    uint32_t chip = 0x37;
    IOAVServiceRef av = open_external_av_service(&is_mcdp, &chip);
    if (!av) return info;

    info.found = true;
    info.is_mcdp29xx = is_mcdp;
    info.chip_addr = chip;
    info.is_lg_vendor = (edid_detect_vendor_lg(av, info.vendor_id, info.display_name, sizeof(info.display_name)) == 1);

    int cur = -1, maxv = -1;
    if (try_read_vcp_on(av, chip, 0x10, &cur, &maxv)) {
        info.brightness = cur;
        info.max_brightness = maxv;
    }

    CFRelease(av);
    return info;
}

int lg_ddc_read_vcp(uint8_t vcp, int *out_max) {
    bool is_mcdp = false;
    uint32_t chip = 0x37;
    IOAVServiceRef av = open_external_av_service(&is_mcdp, &chip);
    if (!av) return -1;

    int cur = -1, maxv = -1;
    bool ok = try_read_vcp_on(av, chip, vcp, &cur, &maxv);
    CFRelease(av);
    if (!ok) return -1;
    if (out_max) *out_max = maxv;
    return cur;
}

// Fast path for writes: detect AppleDCPMCDP29XX from IORegistry (<1ms) without extra VCP read round-trip
static IOAVServiceRef open_external_av_service_fast(bool *out_mcdp, uint32_t *out_chip) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS) {
        io_service_t svc;
        while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
            if (!service_is_external(svc)) {
                IOObjectRelease(svc);
                continue;
            }
            bool is_mcdp = service_has_mcdp29xx_ancestor(svc);
            IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, svc);
            IOObjectRelease(svc);
            if (av) {
                if (out_mcdp) *out_mcdp = is_mcdp;
                if (out_chip) *out_chip = is_mcdp ? 0xB7 : 0x37;
                IOObjectRelease(iter);
                return av;
            }
        }
        IOObjectRelease(iter);
    }
    return open_external_av_service(out_mcdp, out_chip);
}

static bool write_vcp_on(IOAVServiceRef av, uint32_t chip, uint8_t data_addr, uint8_t vcp, uint16_t value) {
    uint8_t hi = (uint8_t)((value >> 8) & 0xFF);
    uint8_t lo = (uint8_t)(value & 0xFF);
    uint8_t pkt[6];
    pkt[0] = 0x84;
    pkt[1] = 0x03;
    pkt[2] = vcp;
    pkt[3] = hi;
    pkt[4] = lo;
    pkt[5] = (uint8_t)(0x6E ^ data_addr ^ pkt[0] ^ pkt[1] ^ pkt[2] ^ pkt[3] ^ pkt[4]);

    bool ok = false;
    for (int i = 0; i < 2; i++) {
        IOReturn wr = IOAVServiceWriteI2C(av, chip, data_addr, pkt, sizeof(pkt));
        if (wr == kIOReturnSuccess) ok = true;
        if (i == 0) usleep(10000);
    }
    return ok;
}

bool lg_ddc_write_raw(uint8_t data_addr, uint8_t vcp, uint16_t value) {
    bool is_mcdp = false;
    uint32_t chip = 0x37;
    IOAVServiceRef av = open_external_av_service_fast(&is_mcdp, &chip);
    if (!av) return false;
    bool ok = write_vcp_on(av, chip, data_addr, vcp, value);
    CFRelease(av);
    return ok;
}

static bool target_to_std60(const char *target, uint16_t *out_val) {
    if (strcmp(target, "hdmi1") == 0)      { *out_val = 0x11; return true; }
    if (strcmp(target, "hdmi2") == 0)      { *out_val = 0x12; return true; }
    if (strcmp(target, "dp") == 0)         { *out_val = 0x0F; return true; }
    if (strcmp(target, "usbc") == 0)       { *out_val = 0x1B; return true; }
    if (strcmp(target, "usbc2") == 0)      { *out_val = 0x10; return true; } // DP-2 / Alt USB-C
    return false;
}

static bool target_to_lgf4(const char *target, uint16_t *out_val) {
    if (strcmp(target, "hdmi1") == 0)      { *out_val = 0x90; return true; }
    if (strcmp(target, "hdmi2") == 0)      { *out_val = 0x91; return true; }
    if (strcmp(target, "dp") == 0)         { *out_val = 0xD0; return true; }
    if (strcmp(target, "usbc") == 0)       { *out_val = 0xD1; return true; }
    if (strcmp(target, "usbc2") == 0)      { *out_val = 0xD2; return true; }
    return false;
}

bool lg_ddc_switch_input(const char *target, lg_ddc_protocol_t proto) {
    if (!target) return false;

    uint16_t std_val = 0, lg_val = 0;
    if (!target_to_std60(target, &std_val) || !target_to_lgf4(target, &lg_val)) {
        return false;
    }

    if (proto == LG_PROTO_STD_60) {
        return lg_ddc_write_raw(0x51, 0x60, std_val);
    }

    if (proto == LG_PROTO_LG_AUTO) {
        bool is_mcdp = false;
        uint32_t chip = 0x37;
        IOAVServiceRef av = open_external_av_service_fast(&is_mcdp, &chip);
        if (!av) return false;
        int is_lg = edid_detect_vendor_lg(av, NULL, NULL, 0);
        bool ok = false;
        if (is_lg == 1) {
            // LG monitor (PNP "GSM"): send LG proprietary 0x50/0xF4 then 0x51/0xF4 on same handle
            bool ok1 = write_vcp_on(av, chip, 0x50, 0xF4, lg_val);
            usleep(12000);
            bool ok2 = write_vcp_on(av, chip, 0x51, 0xF4, lg_val);
            ok = ok1 || ok2;
        } else if (is_lg == 0) {
            // Non-LG monitor (Dell/BenQ/ASUS/Samsung/etc.): standard MCCS VCP 0x60
            ok = write_vcp_on(av, chip, 0x51, 0x60, std_val);
        } else {
            // EDID unreadable: try LG 0x50/0xF4 then standard MCCS 0x51/0x60
            bool ok1 = write_vcp_on(av, chip, 0x50, 0xF4, lg_val);
            usleep(12000);
            bool ok2 = write_vcp_on(av, chip, 0x51, 0x60, std_val);
            ok = ok1 || ok2;
        }
        CFRelease(av);
        return ok;
    }

    uint8_t addr = (proto == LG_PROTO_LG_ALT_51) ? 0x51 : 0x50;
    return lg_ddc_write_raw(addr, 0xF4, lg_val);
}

int lg_ddc_get_brightness(void) {
    return lg_ddc_read_vcp(0x10, NULL);
}

bool lg_ddc_set_brightness(int value) {
    if (value < 0) value = 0;
    if (value > 100) value = 100;
    return lg_ddc_write_raw(0x51, 0x10, (uint16_t)value);
}

int lg_ddc_get_power(void) {
    return lg_ddc_read_vcp(0xD6, NULL);
}

bool lg_ddc_set_power(bool on) {
    return lg_ddc_write_raw(0x51, 0xD6, on ? 0x01 : 0x04);
}
