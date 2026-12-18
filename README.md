# LGInputSwitch

A lightweight, native macOS (Apple Silicon) **software KVM & DDC/CI monitor input switcher** for sharing **one external monitor + one keyboard/mouse** between two Macs (e.g. a MacBook on USB-C and a Mac mini on HDMI) — with zero hardware KVM switch and zero paid software.

Tested on **LG 27UP850K-W** (4K USB-C 90W PD + HDMI), **Mac mini M2** (built-in HDMI via `AppleDCPMCDP29XX`), and **MacBook Pro M1** (USB-C).

## Features

- **Universal Apple Silicon DDC/CI Engine (`ddc.c` + `lgswitch` CLI)**
  - Uses `IOAVServiceCreateWithService` + `IOAVServiceReadI2C`/`WriteI2C` directly (no external dependencies).
  - Automatically detects `AppleDCPMCDP29XX` HDMI bridges (uses I2C chip address `0xB7` on Mac mini built-in HDMI and `0x37` on USB-C/DP).
  - **Auto-detects monitor vendor via EDID PNP ID**: sends LG proprietary `0x50/0xF4` + `0x51/0xF4` for LG displays (`GSM`), standard MCCS `0x51/0x60` (`0x0F`=DP, `0x11`=HDMI1, `0x12`=HDMI2, `0x1B`=USB-C, `0x10`=DP2) for Dell/BenQ/ASUS/Samsung/other displays, and falls back to both if EDID is unreadable.
  - Sub-100ms fast-path switching (`~20ms` in-app, `~90ms` CLI).
- **Menu Bar App (`LGInputSwitch.app`)**
  - **Global hotkeys** (Carbon `RegisterEventHotKey` + interactive hotkey recorder): switch input, quick dim/blackout overlay (brightness `0%` + black screen), Display Sleep (`pmset displaysleepnow` keeping USB-C 90W PD charging alive).
  - **`⌥ Option` + Screen Edge switching**: hold `Option` and touch the screen edge to switch both display input and mouse/keyboard cleanly without accidental triggers.
- **Seamless `lan-mouse` KVM Integration**
  - **Game-safe mouse isolation**: deactivates `lan-mouse` client when returning to MacBook so fullscreen games (e.g. League of Legends) never lose cursor lock.
  - **Wi-Fi Anti-Lag (`awdl0` auto-suppression)**: automatically brings `awdl0` down on MacBook while forwarding mouse over Wi-Fi (eliminates 85–113ms AWDL off-channel spikes down to ~5ms) and restores `awdl0` immediately when switching back so AirDrop & Universal Clipboard keep working.
  - **Bidirectional LAN Clipboard Sync**: syncs UTF-8 text copy/paste over SSH while `awdl0` is paused (skips password-manager `ConcealedType`/`TransientType` items).
  - **Automatic Vietnamese IME Pause/Resume**: pauses HID-tap IMEs (`XKey`, `OpenKey`, `EVKey`, `GoTiengViet`) on the host MacBook while typing on the remote Mac to avoid double-IME conflicts, and silently relaunches them when returning.
  - **Closed-Lid Clamshell Keep-Awake (AC only)** with a 30-second root Fail-Safe LaunchDaemon (`install_clamshell_helper.sh`) that always restores normal sleep on battery or app exit.
- **Upstream `lan-mouse v0.11.0` macOS Fixes (`patches/`)**
  - Removes automatic `EnterOnly` incoming edge barriers (fixes cursor freezing at the remote edge).
  - Guards `clamp_to_screen_space` against `0x0` display bounds when monitor switches away (fixes `min = 0.0, max = -1.0` panic).
  - Replaces `blocking_send` inside `CGEventTap` with `unbounded_channel` + `try_send` and adds 500ms reconnect backoff (fixes capture deadlock on Wi-Fi drops).
  - Auto-grabs capture immediately on `activate` when `/tmp/lg_forwarding_remote` is present.

## Architecture

```mermaid
flowchart LR
    MB["MacBook (USB-C, Mouse/KB)"]
    MM["Mac mini (HDMI 1)"]
    LG["LG 4K Monitor (USB-C + HDMI 1)"]

    MB -- "DDC/CI (0x37) -> HDMI 1" --> LG
    MM -- "DDC/CI (0xB7) -> USB-C" --> LG
    MB -- "UDP 4242 (Patched Lan Mouse)" --> MM
    MB <-- "SSH (State sync + LAN Clipboard)" --> MM
```

## Quick Start

### 1. Build `LGInputSwitch.app` & `lgswitch` CLI

Requires Xcode Command Line Tools (`xcode-select --install`) on Apple Silicon (macOS 13+).

```bash
git clone https://github.com/112516101106/LGInputSwitch.git
cd LGInputSwitch
./build.sh
cp -R LGInputSwitch.app /Applications/
mkdir -p ~/bin && cp lgswitch ~/bin/
open /Applications/LGInputSwitch.app
```

CLI usage:

```bash
~/bin/lgswitch status
~/bin/lgswitch usbc      # or hdmi1, hdmi2, dp
~/bin/lgswitch brightness 50
~/bin/lgswitch standby   # puts display to sleep while keeping USB-C PD alive
```

### 2. Optional: Clamshell Keep-Awake & Wi-Fi Anti-Lag Helper (MacBook only)

Installs a least-privilege `/etc/sudoers.d/lginputswitch-pmset` rule (scoped strictly to `pmset -a disablesleep 0/1` and `ifconfig awdl0 down/up`) plus a 30s crash-proof Fail-Safe LaunchDaemon:

```bash
sudo ./install_clamshell_helper.sh
# To remove cleanly:
sudo ./uninstall_clamshell_helper.sh
```

### 3. Optional: Patched `lan-mouse` Software KVM

1. Install [Lan Mouse v0.11.0](https://github.com/feschber/lan-mouse/releases/tag/v0.11.0) on both Macs and configure DTLS fingerprints in `~/.config/lan-mouse/config.toml`.
2. Set up passwordless SSH between both Macs and configure peer SSH in `LGInputSwitch`:
   ```bash
   defaults write com.local.LGInputSwitch lanMousePeerSSH "user@192.168.x.y"
   ```
3. Apply & build the patched headless `lan-mouse` binary (requires Rust `cargo`):
   ```bash
   ./patches/build_patched_lan_mouse.sh
   ```
4. Re-add `Lan Mouse.app` once (`-` then `+`) in **System Settings → Privacy & Security → Accessibility**.

## Monitor OSD Recommendations (LG)

For instant switching and uninterrupted USB-C Power Delivery during Display Sleep, set on the LG OSD:

- **SMART ENERGY SAVING**: `Off`
- **Auto Input Switch**: `Off`
- **Deep Sleep**: `Off`

## License

- `LGInputSwitch` (`ddc.h`, `ddc.c`, `cli.c`, `App.swift`, scripts): **MIT License**
- `patches/lan-mouse-v0.11.0.patch`: **GPL-3.0-or-later** (derived from [feschber/lan-mouse](https://github.com/feschber/lan-mouse))
