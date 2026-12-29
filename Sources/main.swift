// LogiSwitch: one shortcut moves your Logitech mouse + keyboard to the other Mac.
//
// It speaks Logitech's HID++ 2.0 protocol over Bluetooth, locally, to the devices
// connected to this Mac. No network, no internet, no Logitech software involved.
//
//   Shortcut ⌃⌥⌘S (or the ⇄ menu-bar item): for every connected Logitech device that
//   supports CHANGE_HOST (feature 0x1814), read its current channel and send it to the
//   other one of the pair (default: channel 1 <-> channel 2).
//
//   Sync: the keyboard's own Easy-Switch keys are handled in its firmware and cannot be
//   intercepted. So when a Logitech device ARRIVES on a Mac, that Mac sends a signed UDP
//   broadcast on the local network; the Mac still holding the other device(s) sends them
//   over too. Press the keyboard's switch key and the mouse follows, and the other way round.
//   (Disconnects are not used as a signal: the keyboard also disconnects when it sleeps.)
//
// Permission: Input Monitoring (macOS requires it to open a mouse/keyboard device).
// The app never reads keystrokes or mouse movement; it only listens for replies on
// Logitech's vendor channel (usage page 0xFF43).

import AppKit
import Carbon
import IOKit.hid
import CryptoKit

let logitechVendorID = 0x046D
let softwareID: UInt8 = 0x0A
let featureChangeHost: [UInt8] = [0x18, 0x14]

// Channels to toggle between, 1-based like the lights on the devices.
// Change with:  defaults write local.logiswitch channelA -int 1
//               defaults write local.logiswitch channelB -int 2
let channelA = UInt8(max(1, min(3, UserDefaults.standard.object(forKey: "channelA") as? Int ?? 1))) - 1
let channelB = UInt8(max(1, min(3, UserDefaults.standard.object(forKey: "channelB") as? Int ?? 2))) - 1

// MARK: - Logging

let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/LogiSwitch.log")

func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(line.data(using: .utf8)!)
        try? handle.close()
    } else {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
    }
}

// MARK: - HID++

var inbox: [(device: IOHIDDevice, bytes: [UInt8])] = []

final class Switcher {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let startedAt = Date()
    var onArrival: ((Int) -> Void)?   // product ID of a Logitech device that just connected here

    init() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: logitechVendorID] as CFDictionary)
        IOHIDManagerRegisterInputReportCallback(manager, { _, _, sender, _, _, report, length in
            guard let sender = sender else { return }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            if bytes.first == 0x11 { inbox.append((device, bytes)) }  // HID++ long reports only
        }, nil)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            let me = Unmanaged<Switcher>.fromOpaque(context!).takeUnretainedValue()
            me.deviceArrived(device)
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        log("HID manager open: \(result == kIOReturnSuccess ? "ok" : String(format: "0x%08x", result))")
    }

    private func productID(_ device: IOHIDDevice) -> Int {
        IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
    }

    private func connectedDevices() -> [IOHIDDevice] {
        Array(IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).filter(supportsHIDPP)
    }

    private func deviceArrived(_ device: IOHIDDevice) {
        // Devices already connected at launch are reported too; only real arrivals count.
        guard Date().timeIntervalSince(startedAt) > 3, supportsHIDPP(device) else { return }
        log("\(name(device)) connected to this Mac")
        let pid = productID(device)
        DispatchQueue.main.async { self.onArrival?(pid) }
    }

    /// Another Mac reports that device `pid` arrived there: send what we still hold after it.
    func follow(deviceArrivedElsewhere pid: Int) {
        let here = connectedDevices()
        if here.contains(where: { productID($0) == pid }) {
            log(String(format: "device 0x%04x is also here, nothing to follow", pid)); return
        }
        if here.isEmpty { return }
        log(String(format: "device 0x%04x moved to the other Mac, following", pid))
        switchToOtherMac(here)
    }

    private func supportsHIDPP(_ device: IOHIDDevice) -> Bool {
        guard let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]
        else { return false }
        return pairs.contains { $0[kIOHIDDeviceUsagePageKey] == 0xFF43 && $0[kIOHIDDeviceUsageKey] == 0x0202 }
    }

    private func name(_ device: IOHIDDevice) -> String {
        IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech device"
    }

    private func send(_ device: IOHIDDevice, feature: UInt8, function: UInt8, params: [UInt8] = []) -> Bool {
        var message: [UInt8] = [0x11, 0xFF, feature, (function << 4) | softwareID] + params
        message += [UInt8](repeating: 0, count: 20 - message.count)
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x11, message, message.count)
        return result == kIOReturnSuccess
    }

    /// Sends a request and waits (pumping the run loop) for the matching reply.
    private func request(_ device: IOHIDDevice, feature: UInt8, function: UInt8, params: [UInt8] = []) -> [UInt8]? {
        inbox.removeAll()
        guard send(device, feature: feature, function: function, params: params) else { return nil }
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, false)
            if let reply = inbox.first(where: { item in
                CFEqual(item.device, device) && item.bytes.count >= 7 &&
                (item.bytes[2] == feature || item.bytes[2] == 0xFF) && (item.bytes[3] & 0x0F) == softwareID
            }) {
                return reply.bytes[2] == 0xFF ? nil : reply.bytes  // 0xFF = HID++ error
            }
        }
        return nil
    }

    /// Returns a short summary for the menu, e.g. "Mouse → 1, Keyboard → 1".
    @discardableResult
    func switchToOtherMac(_ only: [IOHIDDevice]? = nil) -> String {
        let devices = only ?? connectedDevices()
        var plan: [(device: IOHIDDevice, feature: UInt8, target: UInt8)] = []

        // 1. Ask every device first: switching the mouse can drop the link for the others.
        for device in devices {
            IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard let featureReply = request(device, feature: 0x00, function: 0, params: featureChangeHost),
                  featureReply[4] != 0 else {
                log("\(name(device)): no CHANGE_HOST support, skipped"); continue
            }
            let feature = featureReply[4]
            guard let hostInfo = request(device, feature: feature, function: 0) else {
                log("\(name(device)): could not read current channel, skipped"); continue
            }
            let current = hostInfo[5]
            let target = current == channelA ? channelB : channelA
            log("\(name(device)): channel \(current + 1) -> \(target + 1)")
            plan.append((device, feature, target))
        }

        // 2. Then switch them all. The device leaves right away, so no reply is expected.
        for step in plan {
            _ = send(step.device, feature: step.feature, function: 1, params: [step.target])
        }

        let summary = plan.isEmpty ? "No device found to switch"
            : plan.map { "\(name($0.device)) → \($0.target + 1)" }.joined(separator: ", ")
        log("switch: \(summary)")
        return summary
    }
}

// MARK: - Local network link (signed UDP broadcast, LAN only)

final class Link {
    static let port: UInt16 = 47811
    let key: SymmetricKey
    let instance = String(UUID().uuidString.prefix(8))
    var onDeviceArrived: ((Int) -> Void)?
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var seen = Set<String>()

    init(pairKey: String) {
        key = SymmetricKey(data: Data(pairKey.utf8))
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, size)
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, size)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Link.port.bigEndian
        addr.sin_addr.s_addr = in_addr_t(0)  // INADDR_ANY
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        log(bound == 0 ? "Listening on UDP \(Link.port)" : "UDP bind failed: errno \(errno)")
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source?.setEventHandler { [weak self] in self?.receive() }
        source?.resume()
    }

    private func sign(_ body: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(body.utf8), using: key).map { String(format: "%02x", $0) }.joined()
    }

    func announce(deviceArrived pid: Int) {
        let body = "LGSW1|\(instance)|\(pid)|\(Int(Date().timeIntervalSince1970))"
        let message = Array((body + "|" + sign(body)).utf8)
        let targets = broadcastAddresses()
        for delay in [0.0, 0.3, 1.0] {  // UDP can drop packets; duplicates are ignored on receipt
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [fd] in
                for var target in targets {
                    _ = withUnsafePointer(to: &target) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
        log(String(format: "announced device 0x%04x on %d interface(s)", pid, targets.count))
    }

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 512)
        let n = recv(fd, &buffer, buffer.count, 0)
        guard n > 0, let text = String(bytes: buffer[0..<n], encoding: .utf8) else { return }
        let parts = text.split(separator: "|").map(String.init)
        guard parts.count == 5, parts[0] == "LGSW1", parts[1] != instance,
              let pid = Int(parts[2]), let time = Int(parts[3]) else { return }
        let body = parts[0...3].joined(separator: "|")
        guard sign(body) == parts[4] else { log("ignored message with wrong pairing key"); return }
        guard abs(Int(Date().timeIntervalSince1970) - time) < 30, !seen.contains(body) else { return }
        seen.insert(body)
        onDeviceArrived?(pid)
    }

    private func broadcastAddresses() -> [sockaddr_in] {
        var result: [sockaddr_in] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var cursor = list
        while let ifa = cursor?.pointee {
            let flags = Int32(ifa.ifa_flags)
            if let address = ifa.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
               flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
               let broadcast = ifa.ifa_dstaddr {
                var target = broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                target.sin_port = Link.port.bigEndian
                result.append(target)
            }
            cursor = ifa.ifa_next
        }
        return result
    }
}

// MARK: - App (menu bar + global shortcut)

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate!
    var switcher: Switcher!
    var statusItem: NSStatusItem!
    var lastResultItem = NSMenuItem(title: "Ready", action: nil, keyEquivalent: "")
    var hotKeyRef: EventHotKeyRef?
    var link: Link?
    var syncItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    var syncEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "sync") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sync") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        log("LogiSwitch started (channels \(channelA + 1) <-> \(channelB + 1))")

        if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
            log("Input Monitoring not granted")
            let alert = NSAlert()
            alert.messageText = "LogiSwitch needs Input Monitoring"
            alert.informativeText = """
                macOS requires this permission to talk to a mouse or keyboard. LogiSwitch only \
                sends the channel-switch command; it does not read what you type.

                Turn on LogiSwitch in Privacy & Security → Input Monitoring, then open LogiSwitch again.
                """
            alert.addButton(withTitle: "Open Settings")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(URL(string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
            }
            NSApp.terminate(nil)
            return
        }

        switcher = Switcher()
        if let pairKey = UserDefaults.standard.string(forKey: "pairKey"), pairKey.count >= 16 {
            let link = Link(pairKey: pairKey)
            switcher.onArrival = { [weak self] pid in
                if self?.syncEnabled == true { link.announce(deviceArrived: pid) }
            }
            link.onDeviceArrived = { [weak self] pid in
                guard let self = self, self.syncEnabled else { return }
                self.switcher.follow(deviceArrivedElsewhere: pid)
                self.lastResultItem.title = "Last: followed the other device"
            }
            self.link = link
        } else {
            log("No pairing key set: sync is off (run install.sh)")
        }
        setUpMenu()
        registerHotKey()
    }

    func setUpMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "⇄"
        statusItem.button?.toolTip = "LogiSwitch: ⌃⌥⌘S moves mouse + keyboard to the other Mac"

        let menu = NSMenu()
        let switchItem = NSMenuItem(title: "Switch to Other Mac", action: #selector(switchNow), keyEquivalent: "s")
        switchItem.keyEquivalentModifierMask = [.control, .option, .command]
        switchItem.target = self
        menu.addItem(switchItem)
        menu.addItem(lastResultItem)
        syncItem.action = #selector(toggleSync)
        syncItem.target = self
        refreshSyncItem()
        menu.addItem(syncItem)
        menu.addItem(.separator())
        let logItem = NSMenuItem(title: "Show Log", action: #selector(showLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
        menu.addItem(NSMenuItem(title: "Quit LogiSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func registerHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { AppDelegate.shared.switchNow() }
            return noErr
        }, 1, &eventType, nil, nil)

        let hotKeyID = EventHotKeyID(signature: OSType(0x4C475357), id: 1)  // 'LGSW'
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey | cmdKey),
                                         hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        log(status == noErr ? "Shortcut ⌃⌥⌘S registered" : "Shortcut registration failed: \(status)")
    }

    @objc func switchNow() {
        lastResultItem.title = "Last: " + switcher.switchToOtherMac()
    }

    func refreshSyncItem() {
        if link == nil {
            syncItem.title = "Keep Mouse + Keyboard Together (no pairing key)"
            syncItem.isEnabled = false
        } else {
            syncItem.title = "Keep Mouse + Keyboard Together"
            syncItem.state = syncEnabled ? .on : .off
        }
    }

    @objc func toggleSync() {
        syncEnabled.toggle()
        refreshSyncItem()
        log("sync \(syncEnabled ? "on" : "off")")
    }

    @objc func showLog() {
        NSWorkspace.shared.open(logURL)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
