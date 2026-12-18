#ifndef LG_DDC_H
#define LG_DDC_H

#include <stdint.h>
#include <stdbool.h>

typedef enum {
    LG_PROTO_LG_ALT_50 = 0, // dataAddr=0x50, VCP=0xF4 (LG proprietary: 0x90/0x91/0xD0/0xD1/0xD2)
    LG_PROTO_STD_60    = 1, // dataAddr=0x51, VCP=0x60 (MCCS standard: 0x11/0x12/0x0F/0x1B)
    LG_PROTO_LG_ALT_51 = 2, // dataAddr=0x51, VCP=0xF4 (fallback)
    LG_PROTO_LG_AUTO   = 3, // Auto: LG EDID (GSM) -> 0x50+0x51/0xF4; other monitors -> MCCS 0x51/0x60
} lg_ddc_protocol_t;

typedef struct {
    bool found;
    bool is_mcdp29xx;
    bool is_lg_vendor;
    uint32_t chip_addr; // 0xB7 for AppleDCPMCDP29XX HDMI, 0x37 for USB-C/DP
    int brightness;     // -1 if read failed
    int max_brightness;
    char vendor_id[4];  // 3-letter EDID PNP ID (e.g. "GSM", "DEL", "BNQ")
    char display_name[128];
} lg_ddc_info_t;

// Probe external display & detect chip address (0x37 vs 0xB7)
lg_ddc_info_t lg_ddc_probe(void);

// Read a VCP value (returns >= 0 on success, -1 on failure)
int lg_ddc_read_vcp(uint8_t vcp, int *out_max);

// Send raw DDC SetVCP command (returns true if IOAVServiceWriteI2C succeeded)
bool lg_ddc_write_raw(uint8_t data_addr, uint8_t vcp, uint16_t value);

// High-level input switch helpers
// target: "usbc", "usbc2", "hdmi1", "hdmi2", "dp"
bool lg_ddc_switch_input(const char *target, lg_ddc_protocol_t proto);

// Brightness (VCP 0x10, 0..100)
int  lg_ddc_get_brightness(void);
bool lg_ddc_set_brightness(int value);

// Monitor power mode (VCP 0xD6: 0x01 = On, 0x04 = Standby — keeps USB-C PD alive when Deep Sleep is Off)
int  lg_ddc_get_power(void);
bool lg_ddc_set_power(bool on);

#endif
