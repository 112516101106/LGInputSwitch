#include "ddc.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void usage(const char *prog) {
    printf("Usage:\n");
    printf("  %s status\n", prog);
    printf("  %s <usbc|usbc2|hdmi1|hdmi2|dp> [--proto auto|lg50|lg51|vcp60]\n", prog);
    printf("  %s brightness [0-100]\n", prog);
    printf("  %s standby | wake\n", prog);
    printf("  %s raw <dataAddrHex> <vcpHex> <valHex>\n", prog);
}

int main(int argc, char **argv) {
    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        lg_ddc_info_t info = lg_ddc_probe();
        if (!info.found) {
            printf("No external display IOAVService found.\n");
            return 1;
        }
        printf("Display:    %s", info.display_name);
        if (info.vendor_id[0] != '\0') {
            printf(" (PNP %s -> Auto: %s)", info.vendor_id,
                   info.is_lg_vendor ? "LG 0xF4" : "Standard MCCS 0x60");
        }
        printf("\n");
        printf("Connection: %s (chip 0x%02X)\n",
               info.is_mcdp29xx ? "Built-in HDMI (AppleDCPMCDP29XX)" : "USB-C / DisplayPort",
               info.chip_addr);
        if (info.brightness >= 0) {
            printf("DDC/CI:     OK (brightness %d/%d)\n", info.brightness, info.max_brightness);
        } else {
            printf("DDC/CI:     Read failed\n");
        }
        return 0;
    }

    if (strcmp(argv[1], "brightness") == 0) {
        if (argc < 3) {
            int b = lg_ddc_get_brightness();
            printf("brightness=%d\n", b);
            return b >= 0 ? 0 : 1;
        }
        int val = atoi(argv[2]);
        bool ok = lg_ddc_set_brightness(val);
        printf("brightness %d -> %s\n", val, ok ? "OK" : "FAIL");
        return ok ? 0 : 1;
    }

    if (strcmp(argv[1], "standby") == 0) {
        bool ok = lg_ddc_set_power(false);
        printf("standby (0xD6=0x04) -> %s\n", ok ? "OK" : "FAIL");
        return ok ? 0 : 1;
    }

    if (strcmp(argv[1], "wake") == 0) {
        bool ok = lg_ddc_set_power(true);
        printf("wake (0xD6=0x01) -> %s\n", ok ? "OK" : "FAIL");
        return ok ? 0 : 1;
    }

    if (strcmp(argv[1], "raw") == 0) {
        if (argc < 5) { usage(argv[0]); return 1; }
        uint8_t addr = (uint8_t)strtoul(argv[2], NULL, 16);
        uint8_t vcp  = (uint8_t)strtoul(argv[3], NULL, 16);
        uint16_t val = (uint16_t)strtoul(argv[4], NULL, 16);
        bool ok = lg_ddc_write_raw(addr, vcp, val);
        printf("raw addr=0x%02X vcp=0x%02X val=0x%04X -> %s\n", addr, vcp, val, ok ? "OK" : "FAIL");
        return ok ? 0 : 1;
    }

    if (strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0) {
        usage(argv[0]);
        return 0;
    }

    lg_ddc_protocol_t proto = LG_PROTO_LG_AUTO;
    for (int i = 2; i < argc - 1; i++) {
        if (strcmp(argv[i], "--proto") == 0) {
            if (strcmp(argv[i + 1], "auto") == 0) proto = LG_PROTO_LG_AUTO;
            else if (strcmp(argv[i + 1], "lg50") == 0) proto = LG_PROTO_LG_ALT_50;
            else if (strcmp(argv[i + 1], "lg51") == 0) proto = LG_PROTO_LG_ALT_51;
            else if (strcmp(argv[i + 1], "vcp60") == 0) proto = LG_PROTO_STD_60;
        }
    }

    bool ok = lg_ddc_switch_input(argv[1], proto);
    printf("switch %s -> %s\n", argv[1], ok ? "OK" : "FAIL");
    return ok ? 0 : 1;
}
