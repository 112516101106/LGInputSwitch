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

static void extract_edid_name(IOAVServiceRef av, char *out_name, size_t out_size) {
    snprintf(out_name, out_size, "External Display");
    uint8_t edid[128] = {0};
    if (IOAVServiceReadI2C(av, 0x50, 0x00, edid, sizeof(edid)) != kIOReturnSuccess) {
        return;
    }
    // Check EDID header
    static const uint8_t hdr[8] = {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    if (memcmp(edid, hdr, 8) != 0) return;

    // Scan 4 18-byte descriptor blocks (offsets 54, 72, 90, 108) for monitor name (0xFC)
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
                snprintf(out_name, out_size, "%s", name);
                return;
            }
        }
    }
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
    extract_edid_name(av, info.display_name, sizeof(info.display_name));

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

bool lg_ddc_switch_input(const char *target, lg_ddc_protocol_t proto) {
    if (!target) return false;

    if (proto == LG_PROTO_STD_60) {
        uint16_t val = 0;
        if (strcmp(target, "hdmi1") == 0)      val = 0x11;
        else if (strcmp(target, "hdmi2") == 0) val = 0x12;
        else if (strcmp(target, "dp") == 0)    val = 0x0F;
        else if (strcmp(target, "usbc") == 0 || strcmp(target, "usbc2") == 0) val = 0x1B;
        else return false;
        return lg_ddc_write_raw(0x51, 0x60, val);
    }

    uint16_t val = 0;
    if (strcmp(target, "hdmi1") == 0)      val = 0x90;
    else if (strcmp(target, "hdmi2") == 0) val = 0x91;
    else if (strcmp(target, "dp") == 0)    val = 0xD0;
    else if (strcmp(target, "usbc") == 0)  val = 0xD1;
    else if (strcmp(target, "usbc2") == 0) val = 0xD2;
    else return false;

    if (proto == LG_PROTO_LG_AUTO) {
        bool is_mcdp = false;
        uint32_t chip = 0x37;
        IOAVServiceRef av = open_external_av_service_fast(&is_mcdp, &chip);
        if (!av) return false;
        // Send LG proprietary 0x50/0xF4 first (what LG 27UP850K uses for input switch), then 0x51/0xF4 on same handle
        bool ok1 = write_vcp_on(av, chip, 0x50, 0xF4, val);
        usleep(12000);
        bool ok2 = write_vcp_on(av, chip, 0x51, 0xF4, val);
        CFRelease(av);
        return ok1 || ok2;
    }

    uint8_t addr = (proto == LG_PROTO_LG_ALT_51) ? 0x51 : 0x50;
    return lg_ddc_write_raw(addr, 0xF4, val);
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
