import Cocoa
import Carbon.HIToolbox
import ApplicationServices
import IOKit.ps
import IOKit.pwr_mgt

private let kHotkeyTargetKey     = "hotkeyTarget"
private let kProtocolKey         = "ddcProtocolV4"
private let kWakeSSHHostKey      = "wakeSSHHost"
private let kLanMousePeerSSHKey  = "lanMousePeerSSH"
private let kOptionEdgeKey       = "optionEdgeSwitch"
private let kAutoAWDLKey         = "autoDisableAWDLOnSwitch"
private let kClipboardSyncKey    = "lanClipboardSync"
private let kClamshellAwakeKey   = "clamshellKeepAwakeAC"
private let kSavedBrightnessKey  = "savedBrightness"
private let kLaunchAgentID       = "com.local.LGInputSwitch"
private let kLogPath             = "/tmp/lginputswitch.log"
private let kLanMouseBin         = "/Applications/Lan Mouse.app/Contents/MacOS/lan-mouse"
private let kSuppressAWDLFlag    = "/tmp/lg_suppress_awdl"
private let kForwardingFlag      = "/tmp/lg_forwarding_remote"
private let kRestoreIMEFlag      = "/tmp/lg_restore_ime"
private let kClipRxFlag          = "/tmp/lg_clip_rx"
private let kVietnameseIMEBundleIDs = [
    "com.codetay.XKey",
    "com.tuyenmai.openkey",
    "com.evkey.EVKey",
    "com.trankynam.GoTiengViet",
]

private func appLog(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(msg)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: kLogPath),
           let fh = FileHandle(forWritingAtPath: kLogPath) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: kLogPath))
        }
    }
}

private let allTargets: [(id: String, title: String)] = [
    ("usbc",  "USB-C (0xD1)"),
    ("hdmi1", "HDMI 1"),
    ("hdmi2", "HDMI 2"),
    ("dp",    "DisplayPort"),
]

private let allProtocols: [(val: Int, title: String)] = [
    (Int(LG_PROTO_LG_AUTO.rawValue),   "Auto (LG 0xF4 / Standard 0x60) — Khuyên dùng"),
    (Int(LG_PROTO_LG_ALT_50.rawValue), "LG Alt (0x50 / F4)"),
    (Int(LG_PROTO_STD_60.rawValue),    "Standard MCCS (0x51 / 60)"),
]

enum HotkeySlot: UInt32, CaseIterable {
    case switchInput   = 1
    case toggleDim     = 2
    case toggleStandby = 3
    case reconnectUC   = 4

    // Keep exact legacy UserDefaults keys for switchInput so existing user shortcut is preserved
    var keyCodeKey: String {
        switch self {
        case .switchInput:   return "hotkeyKeyCode"
        case .toggleDim:     return "dimHotkeyKeyCode"
        case .toggleStandby: return "standbyHotkeyKeyCode"
        case .reconnectUC:   return "ucHotkeyKeyCode"
        }
    }

    var modsKey: String {
        switch self {
        case .switchInput:   return "hotkeyCarbonMods"
        case .toggleDim:     return "dimHotkeyCarbonMods"
        case .toggleStandby: return "standbyHotkeyCarbonMods"
        case .reconnectUC:   return "ucHotkeyCarbonMods"
        }
    }

    var labelKey: String {
        switch self {
        case .switchInput:   return "hotkeyLabel"
        case .toggleDim:     return "dimHotkeyLabel"
        case .toggleStandby: return "standbyHotkeyLabel"
        case .reconnectUC:   return "ucHotkeyLabel"
        }
    }

    var defaultKeyCode: UInt32 {
        switch self {
        case .switchInput:   return UInt32(kVK_ANSI_S)
        case .toggleDim:     return UInt32(kVK_ANSI_D)
        case .toggleStandby: return UInt32(kVK_ANSI_P)
        case .reconnectUC:   return UInt32(kVK_ANSI_R)
        }
    }

    var defaultCarbonMods: UInt32 {
        switch self {
        case .switchInput:   return UInt32(controlKey | optionKey)
        case .toggleDim:     return UInt32(controlKey | shiftKey)
        case .toggleStandby: return UInt32(controlKey | shiftKey)
        case .reconnectUC:   return UInt32(controlKey | shiftKey)
        }
    }

    var recorderTitle: String {
        switch self {
        case .switchInput:   return "Ghi phím tắt chuyển màn hình"
        case .toggleDim:     return "Ghi phím tắt bật/tắt độ sáng (0% ↔ cũ)"
        case .toggleStandby: return "Ghi phím tắt tắt/bật đèn nền (Standby)"
        case .reconnectUC:   return "Ghi phím tắt kết nối lại Universal Control"
        }
    }
}

private func carbonModsFromCocoa(_ flags: NSEvent.ModifierFlags) -> UInt32 {
    var m: UInt32 = 0
    if flags.contains(.command) { m |= UInt32(cmdKey) }
    if flags.contains(.option)  { m |= UInt32(optionKey) }
    if flags.contains(.control) { m |= UInt32(controlKey) }
    if flags.contains(.shift)   { m |= UInt32(shiftKey) }
    return m
}

private func cocoaModsFromCarbon(_ m: UInt32) -> NSEvent.ModifierFlags {
    var f: NSEvent.ModifierFlags = []
    if (m & UInt32(cmdKey)) != 0     { f.insert(.command) }
    if (m & UInt32(optionKey)) != 0  { f.insert(.option) }
    if (m & UInt32(controlKey)) != 0 { f.insert(.control) }
    if (m & UInt32(shiftKey)) != 0   { f.insert(.shift) }
    return f
}

private func keyNameForCode(_ code: UInt16, fallbackChars: String?) -> String {
    switch Int(code) {
    case kVK_Space: return "Space"
    case kVK_Return: return "Return"
    case kVK_Tab: return "Tab"
    case kVK_Escape: return "Esc"
    case kVK_F1: return "F1"
    case kVK_F2: return "F2"
    case kVK_F3: return "F3"
    case kVK_F4: return "F4"
    case kVK_F5: return "F5"
    case kVK_F6: return "F6"
    case kVK_F7: return "F7"
    case kVK_F8: return "F8"
    case kVK_F9: return "F9"
    case kVK_F10: return "F10"
    case kVK_F11: return "F11"
    case kVK_F12: return "F12"
    case kVK_F13: return "F13"
    case kVK_F14: return "F14"
    case kVK_F15: return "F15"
    case kVK_F16: return "F16"
    case kVK_F17: return "F17"
    case kVK_F18: return "F18"
    case kVK_F19: return "F19"
    case kVK_F20: return "F20"
    case kVK_ANSI_A: return "A"
    case kVK_ANSI_B: return "B"
    case kVK_ANSI_C: return "C"
    case kVK_ANSI_D: return "D"
    case kVK_ANSI_E: return "E"
    case kVK_ANSI_F: return "F"
    case kVK_ANSI_G: return "G"
    case kVK_ANSI_H: return "H"
    case kVK_ANSI_I: return "I"
    case kVK_ANSI_J: return "J"
    case kVK_ANSI_K: return "K"
    case kVK_ANSI_L: return "L"
    case kVK_ANSI_M: return "M"
    case kVK_ANSI_N: return "N"
    case kVK_ANSI_O: return "O"
    case kVK_ANSI_P: return "P"
    case kVK_ANSI_Q: return "Q"
    case kVK_ANSI_R: return "R"
    case kVK_ANSI_S: return "S"
    case kVK_ANSI_T: return "T"
    case kVK_ANSI_U: return "U"
    case kVK_ANSI_V: return "V"
    case kVK_ANSI_W: return "W"
    case kVK_ANSI_X: return "X"
    case kVK_ANSI_Y: return "Y"
    case kVK_ANSI_Z: return "Z"
    case kVK_ANSI_0: return "0"
    case kVK_ANSI_1: return "1"
    case kVK_ANSI_2: return "2"
    case kVK_ANSI_3: return "3"
    case kVK_ANSI_4: return "4"
    case kVK_ANSI_5: return "5"
    case kVK_ANSI_6: return "6"
    case kVK_ANSI_7: return "7"
    case kVK_ANSI_8: return "8"
    case kVK_ANSI_9: return "9"
    default:
        if let s = fallbackChars?.uppercased(), !s.isEmpty { return s }
        return "Key(\(code))"
    }
}

private func formatHotkeyLabel(keyCode: UInt32, carbonMods: UInt32, fallbackChars: String? = nil) -> String {
    var parts: [String] = []
    if (carbonMods & UInt32(controlKey)) != 0 { parts.append("⌃") }
    if (carbonMods & UInt32(optionKey)) != 0  { parts.append("⌥") }
    if (carbonMods & UInt32(shiftKey)) != 0   { parts.append("⇧") }
    if (carbonMods & UInt32(cmdKey)) != 0     { parts.append("⌘") }
    parts.append(keyNameForCode(UInt16(keyCode), fallbackChars: fallbackChars))
    return parts.joined(separator: " ")
}

private var sharedDelegate: AppDelegate?

private func hotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    var hkID = EventHotKeyID()
    let err = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hkID
    )
    let slot = (err == noErr ? HotkeySlot(rawValue: hkID.id) : nil) ?? .switchInput
    appLog("Carbon hotKeyCallback fired! slot=\(slot)")
    DispatchQueue.main.async {
        sharedDelegate?.triggerHotkey(slot: slot, source: "carbon")
    }
    return noErr
}

private func powerSourceCallback(_ context: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async {
        sharedDelegate?.handlePowerSourceChanged()
    }
}

final class ClamshellAwakeManager {
    private var powerRunLoopSource: CFRunLoopSource?
    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0
    private var wasOnACPower: Bool = true
    private var pendingBatterySleepWork: DispatchWorkItem?
    private(set) var lastPmsetOK: Bool = true
    private(set) var currentlyBlockingSleep: Bool = false

    var hasInternalBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        return !list.isEmpty
    }

    var isOnACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let pType = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? else {
            return true
        }
        return pType == kIOPSACPowerValue
    }

    var isLidClosed: Bool {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        guard let prop = IORegistryEntryCreateCFProperty(svc, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return false
        }
        return (prop as? Bool) ?? false
    }

    var hasExternalDisplayOnline: Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private func isSystemSleepDisabled() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return false }
            return text.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
        } catch {
            return false
        }
    }

    private func requestImmediateSystemSleep() {
        let conn = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        if conn != 0 {
            let kr = IOPMSleepSystem(conn)
            IOServiceClose(conn)
            appLog("IOPMSleepSystem -> kr=\(kr)")
            if kr == kIOReturnSuccess { return }
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["sleepnow"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        appLog("pmset sleepnow fallback -> status=\(proc.terminationStatus)")
    }

    func startMonitoring() {
        guard hasInternalBattery, powerRunLoopSource == nil else { return }
        wasOnACPower = isOnACPower
        if let src = IOPSNotificationCreateRunLoopSource(powerSourceCallback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            powerRunLoopSource = src
        }
    }

    @discardableResult
    private func runPmsetDisableSleep(_ disable: Bool) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", disable ? "1" : "0"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let ok = (proc.terminationStatus == 0)
            appLog("pmset disablesleep \(disable ? 1 : 0) -> status=\(proc.terminationStatus)")
            return ok
        } catch {
            appLog("pmset launch error: \(error)")
            return false
        }
    }

    private func setAssertions(active: Bool) {
        if active {
            if displayAssertionID == 0 {
                IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "LGInputSwitch Clamshell Keep-Awake (AC)" as CFString,
                    &displayAssertionID
                )
            }
            if systemAssertionID == 0 {
                IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "LGInputSwitch Clamshell Keep-Awake (AC)" as CFString,
                    &systemAssertionID
                )
            }
        } else {
            if displayAssertionID != 0 {
                IOPMAssertionRelease(displayAssertionID)
                displayAssertionID = 0
            }
            if systemAssertionID != 0 {
                IOPMAssertionRelease(systemAssertionID)
                systemAssertionID = 0
            }
        }
    }

    @discardableResult
    func sync(enabled: Bool) -> Bool {
        guard hasInternalBattery else { return true }
        let onAC = isOnACPower
        let transitionedToBattery = wasOnACPower && !onAC
        wasOnACPower = onAC
        let shouldBlock = enabled && onAC

        if shouldBlock {
            pendingBatterySleepWork?.cancel()
            pendingBatterySleepWork = nil
            let ok = runPmsetDisableSleep(true)
            lastPmsetOK = ok
            currentlyBlockingSleep = ok
            setAssertions(active: ok)
            return ok
        } else {
            setAssertions(active: false)
            var ok = true
            if currentlyBlockingSleep || !enabled || isSystemSleepDisabled() {
                ok = runPmsetDisableSleep(false)
                if ok { lastPmsetOK = true }
                currentlyBlockingSleep = false
            }
            // Disabling `disablesleep` does NOT trigger sleep if the lid was already closed
            // before unplugging AC (or if an app holds Video Wake Lock). Force sleep after a 2s grace check.
            if enabled && transitionedToBattery && !hasExternalDisplayOnline {
                pendingBatterySleepWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    self.pendingBatterySleepWork = nil
                    guard !self.isOnACPower, self.isLidClosed, !self.hasExternalDisplayOnline else { return }
                    _ = self.runPmsetDisableSleep(false)
                    appLog("Unplugged on battery with lid closed & no external display -> sleeping now")
                    self.requestImmediateSystemSleep()
                }
                pendingBatterySleepWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
            }
            return ok
        }
    }

    func restoreNormalSleepOnQuit() {
        guard hasInternalBattery else { return }
        pendingBatterySleepWork?.cancel()
        pendingBatterySleepWork = nil
        setAssertions(active: false)
        if currentlyBlockingSleep || isSystemSleepDisabled() {
            _ = runPmsetDisableSleep(false)
            currentlyBlockingSleep = false
        }
    }
}

final class HotkeyRecorderWindow: NSPanel {
    var onCaptured: ((UInt32, UInt32, String) -> Void)?
    var onClosed: (() -> Void)?
    private var didCapture = false
    private let label = NSTextField(labelWithString: "Bấm tổ hợp phím tắt bạn muốn dùng...\n(Nhấn Esc để hủy)")

    init(windowTitle: String) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 110),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = windowTitle
        isFloatingPanel = true
        level = .floating
        center()

        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.frame = NSRect(x: 16, y: 24, width: 328, height: 60)
        contentView?.addSubview(label)
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        if !didCapture { onClosed?() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            close()
            return
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let cMods = carbonModsFromCocoa(mods)
        let isFKey = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                      kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
            .contains(Int(event.keyCode))
        guard cMods != 0 || isFKey else {
            label.stringValue = "Cần ít nhất 1 phím bổ trợ (⌘/⌃/⌥/⇧)\nhoặc phím F1–F20. (Esc để hủy)"
            return
        }
        didCapture = true
        let text = formatHotkeyLabel(keyCode: UInt32(event.keyCode), carbonMods: cMods, fallbackChars: event.charactersIgnoringModifiers)
        onCaptured?(UInt32(event.keyCode), cMods, text)
        close()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var statusMenuItem: NSMenuItem!
    private var dimMenuItem: NSMenuItem!
    private var standbyMenuItem: NSMenuItem!
    private var reconnectUCMenuItem: NSMenuItem!
    private var recordSwitchItem: NSMenuItem!
    private var recordDimItem: NSMenuItem!
    private var recordStandbyItem: NSMenuItem!
    private var recordUCItem: NSMenuItem!
    private var hotkeyTargetSubmenu: NSMenu!
    private var protoSubmenu: NSMenu!
    private var clamshellAwakeItem: NSMenuItem?
    private var optionEdgeItem: NSMenuItem!
    private var autoAWDLItem: NSMenuItem?
    private var restoreAirDropItem: NSMenuItem?
    private var clipboardSyncItem: NSMenuItem!
    private var isolateMouseItem: NSMenuItem?
    private var launchAtLoginItem: NSMenuItem!
    private var accessibilityItem: NSMenuItem!
    private var recorderWindow: HotkeyRecorderWindow?

    private let clamshell = ClamshellAwakeManager()
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [HotkeySlot: EventHotKeyRef] = [:]
    private var hotKeyStatuses: [HotkeySlot: OSStatus] = [:]
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastTriggerTimes: [HotkeySlot: TimeInterval] = [:]
    private let ddcQueue = DispatchQueue(label: "com.local.LGInputSwitch.ddc", qos: .userInitiated)
    private let lanMouseQueue = DispatchQueue(label: "com.local.LGInputSwitch.lanmouse", qos: .userInitiated)
    private let clipQueue = DispatchQueue(label: "com.local.LGInputSwitch.clipboard", qos: .utility)

    private var edgeTimer: Timer?
    private var awdlTimer: Timer?
    private var clipTimer: Timer?
    private var lastPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private var lastSyncedClipboardText: String = ""
    private var edgeHoldStart: TimeInterval = 0
    private var lastEdgeTriggerTime: TimeInterval = 0
    private var edgeNeedsReset: Bool = false

    private var lastKnownBrightness: Int = -1
    private var isDimmed: Bool = false
    private var blackoutWindows: [NSWindow] = []

    private var hotkeyTarget: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: kHotkeyTargetKey) {
                return saved
            }
            let info = lg_ddc_probe()
            let def = info.is_mcdp29xx ? "usbc" : "hdmi1"
            UserDefaults.standard.set(def, forKey: kHotkeyTargetKey)
            return def
        }
        set { UserDefaults.standard.set(newValue, forKey: kHotkeyTargetKey) }
    }

    private var savedBrightness: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: kSavedBrightnessKey)
            return (v > 0 && v <= 100) ? v : 50
        }
        set {
            let clamped = max(5, min(100, newValue))
            UserDefaults.standard.set(clamped, forKey: kSavedBrightnessKey)
        }
    }

    private func keyCode(for slot: HotkeySlot) -> UInt32 {
        if UserDefaults.standard.object(forKey: slot.keyCodeKey) == nil {
            return slot.defaultKeyCode
        }
        return UInt32(UserDefaults.standard.integer(forKey: slot.keyCodeKey))
    }

    private func carbonMods(for slot: HotkeySlot) -> UInt32 {
        if UserDefaults.standard.object(forKey: slot.modsKey) == nil {
            return slot.defaultCarbonMods
        }
        return UInt32(UserDefaults.standard.integer(forKey: slot.modsKey))
    }

    private func label(for slot: HotkeySlot) -> String {
        if let s = UserDefaults.standard.string(forKey: slot.labelKey), !s.isEmpty {
            return s
        }
        return formatHotkeyLabel(keyCode: keyCode(for: slot), carbonMods: carbonMods(for: slot))
    }

    private func saveHotkey(slot: HotkeySlot, keyCode: UInt32, carbonMods: UInt32, label: String) {
        UserDefaults.standard.set(Int(keyCode), forKey: slot.keyCodeKey)
        UserDefaults.standard.set(Int(carbonMods), forKey: slot.modsKey)
        UserDefaults.standard.set(label, forKey: slot.labelKey)
    }

    private var selectedProtocol: lg_ddc_protocol_t {
        get {
            if UserDefaults.standard.object(forKey: kProtocolKey) == nil {
                return LG_PROTO_LG_AUTO
            }
            let raw = UInt32(UserDefaults.standard.integer(forKey: kProtocolKey))
            return lg_ddc_protocol_t(rawValue: raw)
        }
        set { UserDefaults.standard.set(Int(newValue.rawValue), forKey: kProtocolKey) }
    }

    private var wakeSSHHost: String {
        get { UserDefaults.standard.string(forKey: kWakeSSHHostKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: kWakeSSHHostKey) }
    }

    private var lanMousePeerSSH: String {
        get { UserDefaults.standard.string(forKey: kLanMousePeerSSHKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: kLanMousePeerSSHKey) }
    }

    private var optionEdgeEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: kOptionEdgeKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: kOptionEdgeKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: kOptionEdgeKey) }
    }

    private var autoDisableAWDLEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: kAutoAWDLKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: kAutoAWDLKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: kAutoAWDLKey) }
    }

    private var clipboardSyncEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: kClipboardSyncKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: kClipboardSyncKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: kClipboardSyncKey) }
    }

    private var clamshellKeepAwakeEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: kClamshellAwakeKey) }
        set { UserDefaults.standard.set(newValue, forKey: kClamshellAwakeKey) }
    }

    private func wakePeerDisplayIfConfigured(forTarget target: String) {
        let host = wakeSSHHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, target == hotkeyTarget else { return }

        appLog("Pre-waking peer display via SSH: \(host)")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        let remoteCmd = """
        nohup caffeinate -u -d -i -t 15 </dev/null >/dev/null 2>&1 &
        for i in 1 2 3 4 5 6; do
          if [ -x "$HOME/bin/lgswitch" ] && "$HOME/bin/lgswitch" status 2>/dev/null | grep -q "DDC/CI:.*OK"; then
            exit 0
          fi
          sleep 0.35
        done
        """
        proc.arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=3",
            "-o", "ServerAliveInterval=2",
            "-o", "ServerAliveCountMax=2",
            "-o", "StrictHostKeyChecking=accept-new",
            host,
            remoteCmd
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            appLog("SSH pre-wake finished status=\(proc.terminationStatus)")
        } catch {
            appLog("SSH pre-wake launch error: \(error)")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        sharedDelegate = self
        NSApp.setActivationPolicy(.accessory)
        appLog("App launched v2.1.5. AXTrusted=\(AXIsProcessTrusted()) hasBattery=\(clamshell.hasInternalBattery) onAC=\(clamshell.isOnACPower) lidClosed=\(clamshell.isLidClosed) extDisp=\(clamshell.hasExternalDisplayOnline) optionEdge=\(optionEdgeEnabled) autoAWDL=\(autoDisableAWDLEnabled) clipSync=\(clipboardSyncEnabled) peer=\(lanMousePeerSSH)")
        clamshell.startMonitoring()
        if clamshellKeepAwakeEnabled {
            _ = clamshell.sync(enabled: true)
        }
        setupMenuBar()
        installHotKeyHandler()
        registerAllHotKeys()
        installNSEventMonitors()
        startOptionEdgeWatcher()
        startAWDLWatchdogIfNeeded()
        startClipboardSyncWatcher()
        bootstrapLanMouseOnLaunch()
        refreshStatusAsync()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isDimmed {
            hideBlackoutOverlay()
            _ = lg_ddc_set_brightness(Int32(savedBrightness))
        }
        if clamshell.hasInternalBattery {
            try? FileManager.default.removeItem(atPath: kForwardingFlag)
            restoreIMEIfPaused()
            restoreAWDLNow(sync: true)
        }
        clamshell.restoreNormalSleepOnQuit()
    }

    func handlePowerSourceChanged() {
        appLog("Power source changed: onAC=\(clamshell.isOnACPower) enabled=\(clamshellKeepAwakeEnabled)")
        if clamshellKeepAwakeEnabled {
            _ = clamshell.sync(enabled: true)
        }
        syncMenuCheckmarks()
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "display.2", accessibilityDescription: "LG Input Switch") {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "LG"
            }
        }

        menu = NSMenu()
        menu.delegate = self

        statusMenuItem = NSMenuItem(title: "Đang kiểm tra màn hình...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        for t in allTargets {
            let item = NSMenuItem(title: "Chuyển sang \(t.title)", action: #selector(switchMenuClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t.id
            menu.addItem(item)
        }

        menu.addItem(.separator())

        dimMenuItem = NSMenuItem(title: "Bật/tắt độ sáng (0% ↔ 50%)", action: #selector(dimMenuClicked), keyEquivalent: "")
        dimMenuItem.target = self
        menu.addItem(dimMenuItem)

        standbyMenuItem = NSMenuItem(title: "Tắt/bật đèn nền (Standby)", action: #selector(standbyMenuClicked), keyEquivalent: "")
        standbyMenuItem.target = self
        menu.addItem(standbyMenuItem)

        reconnectUCMenuItem = NSMenuItem(title: "Kết nối lại chuột/phím (Universal Control)", action: #selector(reconnectUCClicked), keyEquivalent: "")
        reconnectUCMenuItem.target = self
        menu.addItem(reconnectUCMenuItem)

        menu.addItem(.separator())

        let hotkeysRoot = NSMenuItem(title: "Phím tắt", action: nil, keyEquivalent: "")
        let hotkeysSubmenu = NSMenu()

        recordSwitchItem = NSMenuItem(title: "Ghi phím chuyển màn hình...", action: #selector(recordSwitchHotkey), keyEquivalent: "")
        recordSwitchItem.target = self
        hotkeysSubmenu.addItem(recordSwitchItem)

        recordDimItem = NSMenuItem(title: "Ghi phím bật/tắt độ sáng...", action: #selector(recordDimHotkey), keyEquivalent: "")
        recordDimItem.target = self
        hotkeysSubmenu.addItem(recordDimItem)

        recordStandbyItem = NSMenuItem(title: "Ghi phím tắt màn hình Standby...", action: #selector(recordStandbyHotkey), keyEquivalent: "")
        recordStandbyItem.target = self
        hotkeysSubmenu.addItem(recordStandbyItem)

        recordUCItem = NSMenuItem(title: "Ghi phím kết nối lại Universal Control...", action: #selector(recordUCHotkey), keyEquivalent: "")
        recordUCItem.target = self
        hotkeysSubmenu.addItem(recordUCItem)

        hotkeysSubmenu.addItem(.separator())

        let hotkeyTargetMenu = NSMenuItem(title: "Cổng mặc định cho phím chuyển", action: nil, keyEquivalent: "")
        hotkeyTargetSubmenu = NSMenu()
        for t in allTargets {
            let item = NSMenuItem(title: t.title, action: #selector(selectHotkeyTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t.id
            hotkeyTargetSubmenu.addItem(item)
        }
        hotkeyTargetMenu.submenu = hotkeyTargetSubmenu
        hotkeysSubmenu.addItem(hotkeyTargetMenu)

        hotkeysRoot.submenu = hotkeysSubmenu
        menu.addItem(hotkeysRoot)

        let protoMenu = NSMenuItem(title: "Giao thức DDC", action: nil, keyEquivalent: "")
        protoSubmenu = NSMenu()
        for p in allProtocols {
            let item = NSMenuItem(title: p.title, action: #selector(selectProtocol(_:)), keyEquivalent: "")
            item.target = self
            item.tag = p.val
            protoSubmenu.addItem(item)
        }
        protoMenu.submenu = protoSubmenu
        menu.addItem(protoMenu)

        optionEdgeItem = NSMenuItem(title: "Giữ ⌥ + kéo cạnh để đổi máy", action: #selector(toggleOptionEdge), keyEquivalent: "")
        optionEdgeItem.target = self
        menu.addItem(optionEdgeItem)

        clipboardSyncItem = NSMenuItem(title: "Đồng bộ Copy/Paste 2 Mac qua LAN", action: #selector(toggleClipboardSync), keyEquivalent: "")
        clipboardSyncItem.target = self
        menu.addItem(clipboardSyncItem)

        if clamshell.hasInternalBattery {
            let awdlItem = NSMenuItem(title: "Giảm lag chuột (tự tắt AWDL khi qua Mac mini)", action: #selector(toggleAutoAWDL), keyEquivalent: "")
            awdlItem.target = self
            menu.addItem(awdlItem)
            autoAWDLItem = awdlItem

            let airItem = NSMenuItem(title: "Bật lại AirDrop / AWDL ngay", action: #selector(restoreAirDropClicked), keyEquivalent: "")
            airItem.target = self
            menu.addItem(airItem)
            restoreAirDropItem = airItem

            let isoItem = NSMenuItem(title: "Cô lập chuột tại MacBook (Khóa chơi game)", action: #selector(isolateMouseLocally), keyEquivalent: "")
            isoItem.target = self
            menu.addItem(isoItem)
            isolateMouseItem = isoItem

            let csItem = NSMenuItem(title: "Giữ thức khi gập nắp (chỉ khi cắm sạc)", action: #selector(toggleClamshellAwake), keyEquivalent: "")
            csItem.target = self
            menu.addItem(csItem)
            clamshellAwakeItem = csItem
        }

        accessibilityItem = NSMenuItem(title: "Cấp quyền Accessibility (cho phím tắt)", action: #selector(requestAccessibility), keyEquivalent: "")
        accessibilityItem.target = self
        menu.addItem(accessibilityItem)

        launchAtLoginItem = NSMenuItem(title: "Khởi động cùng macOS", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Thoát", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        syncMenuCheckmarks()
    }

    private func installHotKeyHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let st = InstallEventHandler(
            GetEventDispatcherTarget(),
            hotKeyCallback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        appLog("InstallEventHandler(EventDispatcher) status=\(st)")
    }

    private func unregisterHotKey(_ slot: HotkeySlot) {
        if let existing = hotKeyRefs[slot] {
            UnregisterEventHotKey(existing)
            hotKeyRefs.removeValue(forKey: slot)
        }
    }

    private func registerHotKey(_ slot: HotkeySlot) {
        unregisterHotKey(slot)
        let kc = keyCode(for: slot)
        let mods = carbonMods(for: slot)
        let lbl = label(for: slot)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4C475357), id: slot.rawValue)
        let st = RegisterEventHotKey(
            kc,
            mods,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        if let r = ref { hotKeyRefs[slot] = r }
        hotKeyStatuses[slot] = st
        appLog("RegisterEventHotKey(\(slot)=\(lbl), code=\(kc), mods=\(mods)) status=\(st)")
    }

    private func registerAllHotKeys() {
        for slot in HotkeySlot.allCases {
            registerHotKey(slot)
        }
        syncMenuCheckmarks()
    }

    private func installNSEventMonitors() {
        let matchSlot: (NSEvent) -> HotkeySlot? = { [weak self] event in
            guard let self = self else { return nil }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            for slot in HotkeySlot.allCases {
                let wantFlags = cocoaModsFromCarbon(self.carbonMods(for: slot))
                if UInt32(event.keyCode) == self.keyCode(for: slot) && flags == wantFlags {
                    return slot
                }
            }
            return nil
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let slot = matchSlot(event) {
                appLog("NSEvent globalMonitor matched slot=\(slot)")
                self?.triggerHotkey(slot: slot, source: "globalMonitor")
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.recorderWindow?.isVisible == true { return event }
            if let slot = matchSlot(event) {
                appLog("NSEvent localMonitor matched slot=\(slot)")
                self?.triggerHotkey(slot: slot, source: "localMonitor")
                return nil
            }
            return event
        }
    }

    private func openRecorder(for slot: HotkeySlot) {
        unregisterHotKey(slot)
        let win = HotkeyRecorderWindow(windowTitle: slot.recorderTitle)
        win.onCaptured = { [weak self] kc, mods, lbl in
            guard let self = self else { return }
            self.saveHotkey(slot: slot, keyCode: kc, carbonMods: mods, label: lbl)
            appLog("Recorded hotkey \(slot): \(lbl) (code=\(kc), mods=\(mods))")
            self.registerHotKey(slot)
            self.syncMenuCheckmarks()
        }
        win.onClosed = { [weak self] in
            self?.registerHotKey(slot)
            self?.syncMenuCheckmarks()
        }
        recorderWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    @objc private func recordSwitchHotkey()  { openRecorder(for: .switchInput) }
    @objc private func recordDimHotkey()     { openRecorder(for: .toggleDim) }
    @objc private func recordStandbyHotkey() { openRecorder(for: .toggleStandby) }
    @objc private func recordUCHotkey()      { openRecorder(for: .reconnectUC) }

    @objc private func toggleClamshellAwake() {
        let next = !clamshellKeepAwakeEnabled
        if next {
            let ok = clamshell.sync(enabled: true)
            if ok || !clamshell.isOnACPower {
                clamshellKeepAwakeEnabled = true
            } else {
                clamshellKeepAwakeEnabled = false
                let cmd = "sudo ~/bin/install_clamshell_helper.sh"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Cần cấp quyền pmset 1 lần duy nhất"
                alert.informativeText = "Mở Terminal trên MacBook và dán lệnh sau (đã copy sẵn vào clipboard):\n\n\(cmd)\n\nSau đó tick lại mục này. App sẽ tự động tắt disablesleep ngay khi rút sạc USB-C."
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        } else {
            clamshellKeepAwakeEnabled = false
            _ = clamshell.sync(enabled: false)
        }
        syncMenuCheckmarks()
    }

    func menuWillOpen(_ menu: NSMenu) {
        syncMenuCheckmarks()
        refreshStatusAsync()
    }

    private func syncMenuCheckmarks() {
        let curTarget = hotkeyTarget
        let targetTitle = allTargets.first(where: { $0.id == curTarget })?.title ?? curTarget
        let swLbl  = label(for: .switchInput)
        let dimLbl = label(for: .toggleDim)
        let stbLbl = label(for: .toggleStandby)
        let ucLbl  = label(for: .reconnectUC)
        let axOK = AXIsProcessTrusted()

        statusItem.button?.toolTip = "LGInputSwitch (Đổi: \(swLbl) | Sáng: \(dimLbl) | Tắt: \(stbLbl) | UC: \(ucLbl))"

        // Update input switch items to show active hotkey badge on target port
        for item in menu.items {
            if let id = item.representedObject as? String,
               let t = allTargets.first(where: { $0.id == id }) {
                item.title = (id == curTarget)
                    ? "Chuyển sang \(t.title)   [\(swLbl)]"
                    : "Chuyển sang \(t.title)"
            }
        }

        let dimActionText = isDimmed
            ? "Bật lại màn hình (khôi phục \(savedBrightness)%)"
            : "Làm đen nhanh màn hình (0% + Blackout)"
        dimMenuItem.title = "\(dimActionText)   [\(dimLbl)]"

        standbyMenuItem.title = "Tắt hẳn đèn nền (Display Sleep)   [\(stbLbl)]"
        reconnectUCMenuItem.title = "Kết nối lại chuột/phím (Universal Control)   [\(ucLbl)]"

        let statusSuffix: (HotkeySlot) -> String = { slot in
            let st = self.hotKeyStatuses[slot] ?? noErr
            return st == noErr ? "" : " (lỗi \(st))"
        }
        recordSwitchItem.title  = "Đổi phím chuyển \(targetTitle) [\(swLbl)]\(statusSuffix(.switchInput))..."
        recordDimItem.title     = "Đổi phím bật/tắt độ sáng [\(dimLbl)]\(statusSuffix(.toggleDim))..."
        recordStandbyItem.title = "Đổi phím tắt màn hình Standby [\(stbLbl)]\(statusSuffix(.toggleStandby))..."
        recordUCItem.title      = "Đổi phím kết nối lại Universal Control [\(ucLbl)]\(statusSuffix(.reconnectUC))..."

        accessibilityItem.title = axOK ? "Accessibility: Đã cấp ✓" : "Cấp quyền Accessibility (nếu phím tắt không ăn)"
        accessibilityItem.isEnabled = !axOK

        let edgeDir = clamshell.hasInternalBattery ? "cạnh PHẢI → Mac mini" : "cạnh TRÁI → MacBook"
        optionEdgeItem.title = "Giữ ⌥ + kéo \(edgeDir)"
        optionEdgeItem.state = optionEdgeEnabled ? .on : .off
        clipboardSyncItem.state = clipboardSyncEnabled ? .on : .off

        if let awdlItem = autoAWDLItem {
            let suppressing = FileManager.default.fileExists(atPath: kSuppressAWDLFlag)
            awdlItem.state = autoDisableAWDLEnabled ? .on : .off
            awdlItem.title = suppressing
                ? "Giảm lag chuột (AWDL đang TẮT • 4ms)"
                : "Giảm lag chuột (tự tắt AWDL khi qua Mac mini)"
        }

        if let csItem = clamshellAwakeItem {
            let enabled = clamshellKeepAwakeEnabled
            csItem.state = enabled ? .on : .off
            if enabled {
                if clamshell.currentlyBlockingSleep {
                    csItem.title = "Giữ thức khi gập nắp (Đang bật • AC)"
                } else if !clamshell.isOnACPower {
                    csItem.title = "Giữ thức khi gập nắp (Tạm nghỉ • Dùng pin)"
                } else {
                    csItem.title = "Giữ thức khi gập nắp (Chưa cấp quyền)"
                }
            } else {
                csItem.title = "Giữ thức khi gập nắp (chỉ khi cắm sạc)"
            }
        }

        for item in hotkeyTargetSubmenu.items {
            item.state = ((item.representedObject as? String) == curTarget) ? .on : .off
        }
        let curProto = Int(selectedProtocol.rawValue)
        for item in protoSubmenu.items {
            item.state = (item.tag == curProto) ? .on : .off
        }
        launchAtLoginItem.state = isLaunchAgentInstalled() ? .on : .off
    }

    private func refreshStatusAsync() {
        ddcQueue.async { [weak self] in
            let info = lg_ddc_probe()
            let title: String
            var bVal = -1
            if info.found {
                var nameBuf = info.display_name
                let cap = MemoryLayout.size(ofValue: nameBuf)
                let name = withUnsafePointer(to: &nameBuf) {
                    $0.withMemoryRebound(to: CChar.self, capacity: cap) {
                        String(cString: $0)
                    }
                }
                let conn = info.is_mcdp29xx ? "HDMI 0xB7" : "USB-C 0x37"
                if info.brightness >= 0 {
                    bVal = Int(info.brightness)
                    title = "\(name) • \(conn) • Sáng \(bVal)%"
                } else {
                    title = "\(name) • \(conn) • DDC ?"
                }
            } else {
                title = "Không tìm thấy màn hình ngoài"
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.statusMenuItem.title = title
                if bVal >= 0 {
                    self.lastKnownBrightness = bVal
                    if bVal > 0 && !self.isDimmed { self.savedBrightness = bVal }
                    self.syncMenuCheckmarks()
                }
            }
        }
    }

    private func flashMenuBarIcon() {
        if let btn = statusItem.button {
            btn.highlight(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                btn.highlight(false)
            }
        }
    }

    func triggerHotkey(slot: HotkeySlot, source: String) {
        let now = Date().timeIntervalSince1970
        if now - (lastTriggerTimes[slot] ?? 0) < 0.4 { return }
        lastTriggerTimes[slot] = now

        flashMenuBarIcon()
        switch slot {
        case .switchInput:
            let target = hotkeyTarget
            appLog("Trigger switch via \(source) -> \(target)")
            performSwitch(target: target)
        case .toggleDim:
            appLog("Trigger toggleDim via \(source)")
            performToggleDim()
        case .toggleStandby:
            appLog("Trigger toggleStandby via \(source)")
            performToggleStandby()
        case .reconnectUC:
            appLog("Trigger reconnectUC via \(source)")
            performReconnectUC()
        }
    }

    @objc private func switchMenuClicked(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? String else { return }
        appLog("Menu switch -> \(target)")
        performSwitch(target: target)
    }

    @objc private func dimMenuClicked() {
        appLog("Menu toggleDim")
        performToggleDim()
    }

    @objc private func standbyMenuClicked() {
        appLog("Menu toggleStandby")
        performToggleStandby()
    }

    @objc private func reconnectUCClicked() {
        appLog("Menu reconnectUC")
        performReconnectUC()
    }

    private func showBlackoutOverlay() {
        hideBlackoutOverlay()
        for screen in NSScreen.screens {
            let win = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.backgroundColor = .black
            win.isOpaque = true
            win.hasShadow = false
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            win.ignoresMouseEvents = false
            win.orderFrontRegardless()
            blackoutWindows.append(win)
        }
    }

    private func hideBlackoutOverlay() {
        for win in blackoutWindows {
            win.orderOut(nil)
        }
        blackoutWindows.removeAll()
    }

    private func startOptionEdgeWatcher() {
        edgeTimer?.invalidate()
        edgeTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            self?.checkOptionEdge()
        }
    }

    private func checkOptionEdge() {
        guard optionEdgeEnabled else { edgeHoldStart = 0; edgeNeedsReset = false; return }
        // On MacBook: NEVER trigger Option+RightEdge while already forwarding mouse to Mac mini!
        // (Otherwise pressing Option while working on Mac mini re-triggers MacBook -> hdmi1!)
        if clamshell.hasInternalBattery && FileManager.default.fileExists(atPath: kForwardingFlag) {
            edgeHoldStart = 0
            return
        }

        let cgFlags = CGEventSource.flagsState(.combinedSessionState)
        let nsFlags = NSEvent.modifierFlags
        let hasOpt = cgFlags.contains(.maskAlternate) || nsFlags.contains(.option)
        let hasOther = cgFlags.contains(.maskCommand) || cgFlags.contains(.maskControl) || cgFlags.contains(.maskShift)
                    || nsFlags.contains(.command) || nsFlags.contains(.control) || nsFlags.contains(.shift)

        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: min(max(loc.x, $0.frame.minX), $0.frame.maxX - 1), y: min(max(loc.y, $0.frame.minY), $0.frame.maxY - 1))) }) ?? NSScreen.main else {
            return
        }
        let f = screen.frame
        // MacBook (has battery) -> RIGHT edge; Mac mini -> LEFT edge
        let atTargetEdge = clamshell.hasInternalBattery
            ? (loc.x >= f.maxX - 3.0)
            : (loc.x <= f.minX + 3.0)
        let farFromEdge = clamshell.hasInternalBattery
            ? (loc.x < f.maxX - 40.0)
            : (loc.x > f.minX + 40.0)

        // One-shot latch: never re-trigger until Option is released OR cursor moves >40px away from edge
        // (Prevents infinite loop when Lan Mouse deactivates while Option is still held!)
        if edgeNeedsReset {
            if !hasOpt || farFromEdge {
                edgeNeedsReset = false
            }
            edgeHoldStart = 0
            return
        }

        guard hasOpt && !hasOther && atTargetEdge else {
            edgeHoldStart = 0
            return
        }

        let now = Date().timeIntervalSince1970
        if now - lastEdgeTriggerTime < 2.0 { return }
        if edgeHoldStart == 0 {
            edgeHoldStart = now
            return
        }
        // Require holding Option at edge for 150ms to prevent accidental edge brushes
        if now - edgeHoldStart >= 0.15 {
            edgeHoldStart = 0
            lastEdgeTriggerTime = now
            edgeNeedsReset = true
            let target = hotkeyTarget
            appLog("Option+Edge triggered -> \(target)")
            flashMenuBarIcon()
            performSwitch(target: target)
        }
    }

    private func runLanMouseCLI(_ args: [String]) {
        guard FileManager.default.isExecutableFile(atPath: kLanMouseBin) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: kLanMouseBin)
        p.arguments = ["cli"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            appLog("lan-mouse cli \(args.joined(separator: " ")) -> status=\(p.terminationStatus)")
        } catch {
            appLog("lan-mouse cli error: \(error)")
        }
    }

    @discardableResult
    private func runIfconfigAWDL(up: Bool) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/sbin/ifconfig", "awdl0", up ? "up" : "down"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func isAWDLActive() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        p.arguments = ["awdl0"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let s = String(data: data, encoding: .utf8) ?? ""
            return s.contains("status: active") || s.contains("<UP,")
        } catch {
            return false
        }
    }

    private func startAWDLWatchdogIfNeeded() {
        guard clamshell.hasInternalBattery else { return }
        awdlTimer?.invalidate()
        awdlTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self = self,
                  self.autoDisableAWDLEnabled,
                  FileManager.default.fileExists(atPath: kSuppressAWDLFlag) else { return }
            self.lanMouseQueue.async {
                if self.isAWDLActive() {
                    _ = self.runIfconfigAWDL(up: false)
                }
            }
        }
    }

    private func suppressAWDLNow() {
        guard clamshell.hasInternalBattery && autoDisableAWDLEnabled else { return }
        FileManager.default.createFile(atPath: kSuppressAWDLFlag, contents: nil)
        let ok = runIfconfigAWDL(up: false)
        appLog("AWDL suppress down -> ok=\(ok)")
    }

    private func restoreAWDLNow(sync: Bool = false) {
        guard clamshell.hasInternalBattery else { return }
        try? FileManager.default.removeItem(atPath: kSuppressAWDLFlag)
        let work = {
            let ok = self.runIfconfigAWDL(up: true)
            appLog("AWDL restore up -> ok=\(ok)")
        }
        if sync { work() } else { lanMouseQueue.async(execute: work) }
    }

    private func startClipboardSyncWatcher() {
        clipTimer?.invalidate()
        lastPasteboardChangeCount = NSPasteboard.general.changeCount
        clipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkClipboardAndSync()
        }
    }

    private func checkClipboardAndSync() {
        let pb = NSPasteboard.general
        let cc = pb.changeCount
        guard cc != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = cc

        guard clipboardSyncEnabled else { return }
        let peer = lanMousePeerSSH.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !peer.isEmpty else { return }

        // Skip echo if this clipboard change just arrived from peer Mac
        if let attrs = try? FileManager.default.attributesOfItem(atPath: kClipRxFlag),
           let mod = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(mod) < 1.5 {
            return
        }

        // Security: never sync password-manager concealed/transient items
        let types = Set((pb.types ?? []).map { $0.rawValue })
        if types.contains("org.nspasteboard.ConcealedType") ||
           types.contains("org.nspasteboard.TransientType") ||
           types.contains("org.nspasteboard.AutoGeneratedType") {
            return
        }

        guard let text = pb.string(forType: .string), !text.isEmpty, text.utf8.count <= 512 * 1024 else {
            return
        }
        if text == lastSyncedClipboardText { return }
        lastSyncedClipboardText = text

        guard let data = text.data(using: .utf8) else { return }
        clipQueue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=2",
                "-o", "ServerAliveInterval=2",
                "-o", "ServerAliveCountMax=1",
                "-o", "StrictHostKeyChecking=accept-new",
                peer,
                "touch /tmp/lg_clip_rx && pbcopy"
            ]
            let inPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                inPipe.fileHandleForWriting.write(data)
                try? inPipe.fileHandleForWriting.close()
                p.waitUntilExit()
                appLog("LAN clipboard synced (\(data.count) bytes) -> \(peer) status=\(p.terminationStatus)")
            } catch {
                appLog("LAN clipboard sync error: \(error)")
            }
        }
    }

    @discardableResult
    private func ensureLanMouseRunning() -> Bool {
        guard FileManager.default.fileExists(atPath: kLanMouseBin) else { return false }
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        check.arguments = ["-f", "Lan Mouse.app/Contents/MacOS/lan-mouse"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        if (try? check.run()) != nil {
            check.waitUntilExit()
            if check.terminationStatus == 0 { return false }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-a", "/Applications/Lan Mouse.app"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        appLog("Auto-started Lan Mouse.app via open -g -a -> status=\(p.terminationStatus)")
        return true
    }

    private func bootstrapLanMouseOnLaunch() {
        lanMouseQueue.async { [weak self] in
            guard let self = self else { return }
            let justStarted = self.ensureLanMouseRunning()
            if self.clamshell.hasInternalBattery && !FileManager.default.fileExists(atPath: kForwardingFlag) {
                if justStarted { usleep(1_000_000) }
                self.runLanMouseCLI(["deactivate", "0"])
            }
        }
    }

    private func pauseIMEOnMacBook() {
        var pausedPaths: [String] = []
        for bid in kVietnameseIMEBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                if let path = app.bundleURL?.path {
                    pausedPaths.append(path)
                }
                app.terminate()
            }
        }
        guard !pausedPaths.isEmpty else { return }
        try? pausedPaths.joined(separator: "\n").write(toFile: kRestoreIMEFlag, atomically: true, encoding: .utf8)
        appLog("Paused IME on MacBook before switching to Mac mini: \(pausedPaths.joined(separator: ", "))")
    }

    private func restoreIMEIfPaused() {
        guard let content = try? String(contentsOfFile: kRestoreIMEFlag, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: kRestoreIMEFlag)
        for line in content.split(separator: "\n") {
            let path = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-a", path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        }
        appLog("Restored IME on MacBook")
    }

    private func syncLanMouseOnSwitch(target: String) {
        if clamshell.hasInternalBattery && (target == "hdmi1" || target == "hdmi2") {
            // Mark MacBook as currently forwarding to Mac mini so MacBook's Option+Edge stays paused
            FileManager.default.createFile(atPath: kForwardingFlag, contents: nil)
            // Pause MacBook HID-tap IME (XKey/OpenKey/EVKey) so it cannot conflict with remote Mac's IME
            pauseIMEOnMacBook()
            // Switching MacBook -> Mac mini:
            // 1. Suppress awdl0 so Wi-Fi stops 85-113ms off-channel spikes (mouse stays 4ms smooth!)
            // 2. Reset & activate Lan Mouse client 0 -> patched lan-mouse auto-grabs capture immediately
            lanMouseQueue.async { [weak self] in
                guard let self = self else { return }
                self.suppressAWDLNow()
                if self.ensureLanMouseRunning() { usleep(1_000_000) }
                self.runLanMouseCLI(["deactivate", "0"])
                self.runLanMouseCLI(["activate", "0"])
            }
        } else if !clamshell.hasInternalBattery && target == "usbc" {
            // Switching Mac mini -> MacBook:
            // 0. Move Mac mini cursor away from left edge so Option+Edge cannot re-trigger while stuck
            DispatchQueue.main.async {
                if let screen = NSScreen.main {
                    CGWarpMouseCursorPosition(CGPoint(x: screen.frame.width * 0.5, y: screen.frame.height * 0.5))
                }
            }
            // 1. Clear forwarding flag & re-enable awdl0 on MacBook so AirDrop & iPhone Copy/Paste come right back!
            // 2. Deactivate Lan Mouse client 0 -> releases mouse back to MacBook AND isolates it for LoL!
            // 3. Re-launch paused IME silently on MacBook
            let peer = lanMousePeerSSH.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !peer.isEmpty else { return }
            lanMouseQueue.async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                p.arguments = [
                    "-o", "BatchMode=yes",
                    "-o", "ConnectTimeout=2",
                    "-o", "ServerAliveInterval=2",
                    "-o", "ServerAliveCountMax=1",
                    "-o", "StrictHostKeyChecking=accept-new",
                    peer,
                    "rm -f /tmp/lg_suppress_awdl /tmp/lg_forwarding_remote; sudo -n /sbin/ifconfig awdl0 up 2>/dev/null || true; \"/Applications/Lan Mouse.app/Contents/MacOS/lan-mouse\" cli deactivate 0; if [ -f /tmp/lg_restore_ime ]; then while IFS= read -r app; do [ -n \"$app\" ] && open -g -a \"$app\" 2>/dev/null || true; done < /tmp/lg_restore_ime; rm -f /tmp/lg_restore_ime; fi; if [ -f /tmp/lg_restore_xkey ]; then rm -f /tmp/lg_restore_xkey; open -g -a /Applications/XKey.app 2>/dev/null || true; fi"
                ]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do {
                    try p.run()
                    p.waitUntilExit()
                    appLog("lan-mouse remote deactivate + awdl0 up on \(peer) -> status=\(p.terminationStatus)")
                } catch {
                    appLog("lan-mouse remote deactivate error: \(error)")
                }
            }
        }
    }

    @objc private func toggleOptionEdge() {
        optionEdgeEnabled = !optionEdgeEnabled
        syncMenuCheckmarks()
    }

    @objc private func toggleClipboardSync() {
        clipboardSyncEnabled = !clipboardSyncEnabled
        syncMenuCheckmarks()
    }

    @objc private func toggleAutoAWDL() {
        let next = !autoDisableAWDLEnabled
        if next {
            // Quick non-destructive check that sudoers allows ifconfig awdl0 up
            let ok = runIfconfigAWDL(up: true)
            if ok {
                autoDisableAWDLEnabled = true
            } else {
                autoDisableAWDLEnabled = false
                let cmd = "sudo ~/bin/install_clamshell_helper.sh"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cmd, forType: .string)
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Cần cập nhật quyền awdl0 1 lần"
                alert.informativeText = "Chạy lại lệnh sau trên Terminal MacBook (đã copy vào clipboard):\n\n\(cmd)\n\nSau đó tick lại mục này để tự động giảm lag chuột khi qua Mac mini."
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        } else {
            autoDisableAWDLEnabled = false
            restoreAWDLNow()
        }
        syncMenuCheckmarks()
    }

    @objc private func restoreAirDropClicked() {
        restoreAWDLNow()
        syncMenuCheckmarks()
    }

    @objc private func isolateMouseLocally() {
        try? FileManager.default.removeItem(atPath: kForwardingFlag)
        restoreAWDLNow()
        lanMouseQueue.async { [weak self] in
            self?.runLanMouseCLI(["deactivate", "0"])
        }
        syncMenuCheckmarks()
    }

    private func performSwitch(target: String) {
        let proto = selectedProtocol
        if isDimmed {
            hideBlackoutOverlay()
            isDimmed = false
        }
        syncLanMouseOnSwitch(target: target)
        ddcQueue.async { [weak self] in
            self?.wakePeerDisplayIfConfigured(forTarget: target)
            let ok = target.withCString { cstr in
                lg_ddc_switch_input(cstr, proto)
            }
            appLog("lg_ddc_switch_input(\(target), proto=\(proto.rawValue)) -> \(ok)")
        }
    }

    private func performToggleDim() {
        let shouldBlackout = !isDimmed
        if shouldBlackout {
            isDimmed = true
            showBlackoutOverlay()
            syncMenuCheckmarks()
            ddcQueue.async { [weak self] in
                guard let self = self else { return }
                let cur = Int(lg_ddc_get_brightness())
                if cur > 0 {
                    DispatchQueue.main.async { self.savedBrightness = cur }
                }
                let ok = lg_ddc_set_brightness(0)
                appLog("toggleDim -> BLACKOUT + 0% (saved \(cur > 0 ? cur : self.savedBrightness)%) ok=\(ok)")
                DispatchQueue.main.async {
                    self.lastKnownBrightness = 0
                    self.syncMenuCheckmarks()
                }
            }
        } else {
            isDimmed = false
            hideBlackoutOverlay()
            let restore = savedBrightness
            syncMenuCheckmarks()
            ddcQueue.async { [weak self] in
                let ok = lg_ddc_set_brightness(Int32(restore))
                appLog("toggleDim -> RESTORE \(restore)% ok=\(ok)")
                DispatchQueue.main.async {
                    self?.lastKnownBrightness = restore
                    self?.syncMenuCheckmarks()
                }
            }
        }
    }

    private func performToggleStandby() {
        if isDimmed {
            hideBlackoutOverlay()
            isDimmed = false
        }
        // Delay 0.8s so hotkey key-up events (especially forwarded via Deskflow) finish
        // BEFORE pmset displaysleepnow runs — prevents instant wake back to Lock Screen.
        ddcQueue.asyncAfter(deadline: .now() + 0.8) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            p.arguments = ["displaysleepnow"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                p.waitUntilExit()
                appLog("toggleStandby -> pmset displaysleepnow (after 0.8s delay) status=\(p.terminationStatus)")
            } catch {
                appLog("toggleStandby -> pmset error: \(error)")
            }
        }
    }

    private func performReconnectUC() {
        let peerHost = wakeSSHHost.trimmingCharacters(in: .whitespacesAndNewlines)
        ddcQueue.async {
            // Restart UniversalControl + rapportd locally (launchd immediately respawns them)
            let local = Process()
            local.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            local.arguments = ["UniversalControl", "rapportd"]
            local.standardOutput = FileHandle.nullDevice
            local.standardError = FileHandle.nullDevice
            try? local.run()
            local.waitUntilExit()
            appLog("reconnectUC local killall status=\(local.terminationStatus)")

            // Also restart on peer Mac via SSH if configured
            if !peerHost.isEmpty {
                let remote = Process()
                remote.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                remote.arguments = [
                    "-o", "BatchMode=yes",
                    "-o", "ConnectTimeout=3",
                    "-o", "ServerAliveInterval=2",
                    "-o", "ServerAliveCountMax=2",
                    "-o", "StrictHostKeyChecking=accept-new",
                    peerHost,
                    "killall UniversalControl rapportd 2>/dev/null || true"
                ]
                remote.standardOutput = FileHandle.nullDevice
                remote.standardError = FileHandle.nullDevice
                try? remote.run()
                remote.waitUntilExit()
                appLog("reconnectUC remote(\(peerHost)) status=\(remote.terminationStatus)")
            }
        }
    }

    @objc private func selectHotkeyTarget(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? String else { return }
        hotkeyTarget = target
        syncMenuCheckmarks()
    }

    @objc private func selectProtocol(_ sender: NSMenuItem) {
        selectedProtocol = lg_ddc_protocol_t(rawValue: UInt32(sender.tag))
        syncMenuCheckmarks()
    }

    @objc private func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(kLaunchAgentID).plist")
    }

    private func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @objc private func toggleLaunchAtLogin() {
        let url = launchAgentURL
        if isLaunchAgentInstalled() {
            try? FileManager.default.removeItem(at: url)
        } else if let exePath = Bundle.main.executablePath {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "Label": kLaunchAgentID,
                "ProgramArguments": [exePath],
                "RunAtLoad": true,
                "KeepAlive": false,
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: url)
            }
        }
        syncMenuCheckmarks()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
