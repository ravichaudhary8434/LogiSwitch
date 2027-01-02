// LogiSwitch: switch a Logitech mouse + keyboard between two Macs with one key.
//
// It talks to the devices over their existing Bluetooth link using Logitech's HID++ 2.0
// protocol (CHANGE_HOST, feature 0x1814). No Logitech software, no account, no internet.
//
//   Shortcut ⌥` (Option + backtick, or the ⇄ menu-bar item): for every connected Logitech
//   device that supports CHANGE_HOST, read its current channel and send it to the other one
//   of the pair (default: channel 1 <-> channel 2).
//
//   Sync: the keyboard's own Easy-Switch keys are handled in its firmware and cannot be
//   intercepted. So when a Logitech device ARRIVES on a Mac, that Mac sends a signed UDP
//   broadcast (port 47811) on the local network; the Mac still holding the other device(s)
//   sends them over too. Disconnects are not used as a signal: devices also disconnect
//   when they sleep.
//
// Permission: Input Monitoring (macOS requires it to open a mouse/keyboard device).
// Devices are opened only while a switch runs (normally well under a second, at most about
// 2 s per device if it does not answer), then closed. While open, macOS hands every report
// to the app; all but HID++ replies (report ID 0x11) are dropped unread, so key presses and
// mouse movement are never stored, logged or sent anywhere.
//
//   Screens (optional, see "Screens" below and the README): ⌥1, ⌥2… hand a monitor that is
//   cabled to both Macs to the other Mac. This Mac stops using it (macOS treats it as
//   unplugged, so the pointer and windows stay off it), the monitor's input is switched, and
//   the other Mac is told to start using it.
//
// Command line (used by install.sh; none of these need Input Monitoring except --probe):
//   --probe            list devices and their channels, switch nothing
//   --has-key          exit 0 if a pairing key is stored (moves a key stored by older versions)
//   --new-key          create, store and print a new pairing key
//   --set-key          read a pairing key from stdin and store it
//   --list-screens     list connected monitors, with what screens.json needs for each
//   --pair-samsung IP  pair with a Samsung Smart Monitor on the local network
//   --screens-on       turn back on every screen LogiSwitch turned off (rescue)

import AppKit
import Carbon
import IOKit.hid
import CryptoKit
import Security
import CoreGraphics

let logitechVendorID = 0x046D
let softwareID: UInt8 = 0x0A
let featureChangeHost: [UInt8] = [0x18, 0x14]
let arguments = CommandLine.arguments

// Channels to toggle between, 1-based like the lights on the devices.
// Change with:  defaults write local.logiswitch channelA -int 1
//               defaults write local.logiswitch channelB -int 2
let channelA = UInt8(max(1, min(3, UserDefaults.standard.object(forKey: "channelA") as? Int ?? 1))) - 1
let channelB = UInt8(max(1, min(3, UserDefaults.standard.object(forKey: "channelB") as? Int ?? 2))) - 1

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
}

func isLowerHex(_ s: Substring, count: ClosedRange<Int>) -> Bool {
    count.contains(s.count) && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
}

func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

// MARK: - Logging (serial queue; rotates at 512 KB so it can never fill the disk)

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/LogiSwitch.log")
let logQueue = DispatchQueue(label: "local.logiswitch.log")
let maxLogBytes = 512 * 1024

func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
    if arguments.contains("--probe") { print(message) }
    logQueue.async {
        let files = FileManager.default
        if let size = (try? files.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > maxLogBytes {
            let old = logURL.appendingPathExtension("old")
            try? files.removeItem(at: old)
            try? files.moveItem(at: logURL, to: old)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))  // throws (not crashes) on e.g. a full disk
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}

// MARK: - Pairing key (private file)
//
// Stored in ~/Library/Application Support/LogiSwitch/pairing-key, readable only by your user
// (folder 0700, file 0600). A file, not the Keychain: Keychain items are tied to the exact app
// build, so every update brought back a login-password dialog. The key only authenticates
// switch messages; the worst anyone who reads it can do is make your devices switch Macs.

enum PairKey {
    static let service = "local.logiswitch"   // legacy Keychain location (migrated, see below)
    static let account = "pairKey"

    static var home: URL {
        if let path = ProcessInfo.processInfo.environment["HOME"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser
    }
    static var directory: URL { home.appendingPathComponent("Library/Application Support/LogiSwitch") }
    static var file: URL { directory.appendingPathComponent("pairing-key") }

    /// Lower-case hex, at least 128 bits. Case is normalised so a re-typed key still matches.
    static func normalized(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isLowerHex(Substring(key), count: 32...128) ? key : nil
    }

    static func load() -> String? {
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { return nil }
        return normalized(text)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        writePrivate(Data((key + "\n").utf8), to: file)
    }

    /// Writes a file in the private folder, readable only by your user (folder 0700, file
    /// 0600): a private temp file is written, then renamed into place (atomic).
    static func writePrivate(_ data: Data, to target: URL) -> Bool {
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let temp = directory.appendingPathComponent(".\(target.lastPathComponent).\(getpid())")
            try? files.removeItem(at: temp)
            guard files.createFile(atPath: temp.path, contents: data,
                                   attributes: [.posixPermissions: 0o600]) else { return false }
            guard rename(temp.path, target.path) == 0 else { try? files.removeItem(at: temp); return false }
            return true
        } catch {
            return false
        }
    }

    static func generate() -> String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return hex(bytes)
    }

    /// Earlier versions kept the key in user defaults, then in the login Keychain. Move it into
    /// the file. Reading the Keychain item may show one last Keychain dialog.
    static func migrate() {
        guard load() == nil else { return }
        let defaults = UserDefaults.standard
        if let old = defaults.string(forKey: "pairKey"), let key = normalized(old), save(key) {
            defaults.removeObject(forKey: "pairKey"); return
        }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data, let text = String(data: data, encoding: .utf8),
           let key = normalized(text), save(key) {
            log("Moved the pairing key from the Keychain to \(file.path)")
        }
    }
}

// MARK: - HID++

var inbox: [(device: IOHIDDevice, bytes: [UInt8])] = []

// Receives input reports only while a device is open for a switch (see withOpen).
// Anything that is not a HID++ long report (ID 0x11) is dropped without being read.
let reportCallback: IOHIDReportCallback = { _, _, sender, _, reportID, report, length in
    guard reportID == 0x11, length >= 7, length <= 64, let sender = sender else { return }
    let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
    inbox.append((device, Array(UnsafeBufferPointer(start: report, count: length))))
}

final class Switcher {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var ready = false                    // set by markReady() once startup has finished
    private var connectedAtStartup = Set<UInt64>()  // registry IDs; a reconnect gets a new ID
    var onArrival: ((Int) -> Void)?   // product ID of a Logitech device that just connected here
    private var busy = false          // one switch at a time (the run loop is pumped while waiting)

    init() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: logitechVendorID] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            let me = Unmanaged<Switcher>.fromOpaque(context!).takeUnretainedValue()
            me.deviceArrived(device)
        }, Unmanaged.passUnretained(self).toOpaque())
        // The manager is scheduled (to hear about devices arriving) but never opened:
        // devices are opened one at a time, briefly, in withOpen().
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    // Report buffers handed to IOKit are never freed: macOS can still write a report into a
    // buffer after the callback is unregistered (e.g. as a device leaves for another Mac),
    // which corrupted memory when the buffer had been freed. One 64-byte buffer per device
    // connection, reused across switches.
    private var reportBuffers: [UInt64: UnsafeMutablePointer<UInt8>] = [:]

    private func reportBuffer(for device: IOHIDDevice) -> UnsafeMutablePointer<UInt8> {
        let id = registryID(device)
        if let buffer = reportBuffers[id] { return buffer }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        reportBuffers[id] = buffer
        return buffer
    }

    /// Opens a device just long enough to run `body`, then closes it again. With
    /// `listen: false` no report callback is registered (used for the switch command itself:
    /// the device leaves at once and no reply is needed).
    private func withOpen<T>(_ device: IOHIDDevice, listen: Bool = true, _ body: () -> T) -> T? {
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            log("\(name(device)): could not open (Input Monitoring?)"); return nil
        }
        let buffer = listen ? reportBuffer(for: device) : nil
        if let buffer = buffer {
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, reportCallback, nil)
        }
        defer {
            if let buffer = buffer { IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, nil, nil) }
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            inbox.removeAll()
        }
        return body()
    }

    private func productID(_ device: IOHIDDevice) -> Int {
        IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
    }

    private func name(_ device: IOHIDDevice) -> String {
        IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech device"
    }

    private func supportsHIDPP(_ device: IOHIDDevice) -> Bool {
        guard let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]
        else { return false }
        return pairs.contains { $0[kIOHIDDeviceUsagePageKey] == 0xFF43 && $0[kIOHIDDeviceUsageKey] == 0x0202 }
    }

    private func connectedDevices() -> [IOHIDDevice] {
        Array(IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).filter(supportsHIDPP)
    }

    private func registryID(_ device: IOHIDDevice) -> UInt64 {
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &id)
        return id
    }

    /// Called when startup has finished. Devices connected right now are not "arrivals", even
    /// though the system reports them through the same callback, possibly much later.
    func markReady() {
        connectedAtStartup = Set((IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []).map(registryID))
        ready = true
    }

    private func deviceArrived(_ device: IOHIDDevice) {
        guard ready, supportsHIDPP(device) else { return }
        if connectedAtStartup.remove(registryID(device)) != nil { return }  // was already connected
        log("\(name(device)) connected to this Mac")
        let pid = productID(device)
        DispatchQueue.main.async { self.onArrival?(pid) }
    }

    /// Another Mac reports that device `pid` arrived there: send what we still hold after it.
    func follow(deviceArrivedElsewhere pid: Int) {
        let here = connectedDevices()
        if here.contains(where: { productID($0) == pid }) {
            log(String(format: "device 0x%04lx is also here, nothing to follow", pid)); return
        }
        if here.isEmpty { return }
        log(String(format: "device 0x%04lx moved to the other Mac, following", pid))
        switchToOtherMac(here)
    }

    private func send(_ device: IOHIDDevice, feature: UInt8, function: UInt8, params: [UInt8] = []) -> Bool {
        var message: [UInt8] = [0x11, 0xFF, feature, (function << 4) | softwareID] + params
        message += [UInt8](repeating: 0, count: max(0, 20 - message.count))
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x11, message, message.count) == kIOReturnSuccess
    }

    /// Sends a request and waits (pumping the run loop) for the matching reply.
    /// Returns nil on timeout or on a HID++ error reply.
    private func request(_ device: IOHIDDevice, feature: UInt8, function: UInt8, params: [UInt8] = []) -> [UInt8]? {
        inbox.removeAll()
        guard send(device, feature: feature, function: function, params: params) else { return nil }
        let functionAndID = (function << 4) | softwareID
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, false)
            for item in inbox where CFEqual(item.device, device) {
                let b = item.bytes
                guard b.count >= 7, b[0] == 0x11, b[1] == 0xFF else { continue }
                // Error reply: [0x11, dev, 0xFF, feature, function|swid, error code]
                if b[2] == 0xFF, b[3] == feature, b[4] == functionAndID { return nil }
                if b[2] == feature, b[3] == functionAndID { return b }
            }
        }
        return nil
    }

    /// Returns a short summary for the menu, e.g. "Pebble M350s → 1, Pebble K380s → 1".
    @discardableResult
    func switchToOtherMac(_ only: [IOHIDDevice]? = nil, dryRun: Bool = false) -> String {
        guard !busy else { log("a switch is already running, ignored"); return "Busy, ignored" }
        busy = true
        defer { busy = false }

        let devices = only ?? connectedDevices()
        var plan: [(device: IOHIDDevice, feature: UInt8, target: UInt8)] = []

        // 1. Ask every device first: switching the mouse can drop the link for the others.
        for device in devices {
            let step: (UInt8, UInt8)?? = withOpen(device) {
                guard let featureReply = request(device, feature: 0x00, function: 0, params: featureChangeHost),
                      featureReply[4] != 0 else {
                    log("\(name(device)): no CHANGE_HOST support, skipped"); return nil
                }
                let feature = featureReply[4]
                guard let hostInfo = request(device, feature: feature, function: 0),
                      hostInfo[4] > 0, hostInfo[5] < hostInfo[4] else {
                    log("\(name(device)): could not read current channel, skipped"); return nil
                }
                let hosts = hostInfo[4], current = hostInfo[5]
                let target = current == channelA ? channelB : channelA
                guard target < hosts else {
                    log("\(name(device)): has only \(hosts) channel(s), cannot use channel \(Int(target) + 1)"); return nil
                }
                log("\(name(device)): channel \(Int(current) + 1) -> \(Int(target) + 1)")
                return (feature, target)
            }
            if let (feature, target) = step ?? nil { plan.append((device, feature, target)) }
        }

        if dryRun { return "probe only, nothing switched" }

        // 2. Then switch them all. The device leaves right away, so no reply is expected.
        for step in plan {
            _ = withOpen(step.device, listen: false) { send(step.device, feature: step.feature, function: 1, params: [step.target]) }
        }

        let summary = plan.isEmpty ? "No device found to switch"
            : plan.map { "\(name($0.device)) → \(Int($0.target) + 1)" }.joined(separator: ", ")
        log("switch: \(summary)")
        return summary
    }
}

// MARK: - Local network link (signed UDP broadcast)
//
// Message:  LGSW2|<nonce>|<product id>|<unix time ms>|<hmac>      a device arrived here
//           LGSS2|<nonce>|<screen><+|->|<unix time ms>|<hmac>     a screen changed hands
//   nonce:  16 random hex chars, new for every message (no stable ID to track a Mac by)
//   screen: 8 hex chars, the monitor's vendor + model number (e.g. 30ae67c0)
//           "+" = the receiver takes this screen, "-" = the sender took it
//   hmac:   HMAC-SHA256 over the first four fields, keyed with the pairing key
// Accepted only if: sent from a directly connected subnet, correctly signed, within 30 s of
// our clock, not seen before, and newer than the newest message ever accepted (persisted,
// so a recorded message cannot be replayed even after a restart).

final class Link {
    static let port: UInt16 = 47811
    var onDeviceArrived: ((Int) -> Void)?   // called on the main queue
    var onScreen: ((String, Bool) -> Void)?  // screen key, true = it's ours now; main queue

    private let key: SymmetricKey
    private let fd: Int32
    private let queue = DispatchQueue(label: "local.logiswitch.net")  // all state below lives here
    private var source: DispatchSourceRead?
    private var seenNonces: [String: Date] = [:]
    private var ownNonces: [String: Date] = [:]
    private var subnets: [(network: UInt32, mask: UInt32)] = []
    private var broadcasts: [sockaddr_in] = []
    private var interfacesRead = Date.distantPast
    private var rateWindow = Date.distantPast
    private var rateCount = 0
    private var lastNotice: [String: Date] = [:]

    init?(pairKey: String) {
        key = SymmetricKey(data: Data(pairKey.utf8))
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { log("sync off: could not create UDP socket (errno \(errno))"); return nil }
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, size)
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, size)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Link.port.bigEndian
        addr.sin_addr.s_addr = in_addr_t(0)  // INADDR_ANY; non-local senders are dropped in receive()
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            log("sync off: could not listen on UDP \(Link.port) (errno \(errno))")
            close(fd); return nil
        }
        log("Listening on UDP \(Link.port) (local subnets only)")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.receive() }
        source.resume()
        self.source = source
    }

    private func signature(_ body: String) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: Data(body.utf8), using: key))
    }

    /// Logs a notice at most once a minute per kind, so junk traffic cannot flood the log.
    private func notice(_ kind: String, _ message: String) {
        if Date().timeIntervalSince(lastNotice[kind] ?? .distantPast) > 60 {
            lastNotice[kind] = Date(); log(message)
        }
    }

    private func refreshInterfaces() {
        guard Date().timeIntervalSince(interfacesRead) > 10 else { return }
        interfacesRead = Date()
        subnets = []; broadcasts = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return }
        defer { freeifaddrs(list) }
        var cursor = list
        while let ifa = cursor?.pointee {
            cursor = ifa.ifa_next
            let flags = Int32(ifa.ifa_flags)
            guard let address = ifa.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
                  let netmask = ifa.ifa_netmask,
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            guard mask != 0 else { continue }
            subnets.append((ip & mask, mask))
            if flags & IFF_BROADCAST != 0, let broadcast = ifa.ifa_dstaddr {
                var target = broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                target.sin_port = Link.port.bigEndian
                broadcasts.append(target)
            }
        }
    }

    func announce(deviceArrived pid: Int) {
        broadcast(kind: "LGSW2", payload: String(pid), describe: String(format: "device 0x%04lx", pid))
    }

    /// Tells the other Mac a screen changed hands: `theirsNow` true = it should take it.
    func announce(screen key: String, theirsNow: Bool) {
        broadcast(kind: "LGSS2", payload: key + (theirsNow ? "+" : "-"),
                  describe: "screen \(key) \(theirsNow ? "given" : "taken")")
    }

    private func broadcast(kind: String, payload: String, describe: String) {
        queue.async { [self] in
            refreshInterfaces()
            guard let nonceBytes = PairKey.generate() else { return }
            let nonce = String(nonceBytes.prefix(16))
            let body = "\(kind)|\(nonce)|\(payload)|\(nowMs())"
            let message = Array((body + "|" + hex(signature(body))).utf8)
            ownNonces[nonce] = Date()
            let targets = broadcasts
            for delay in [0.0, 0.3, 1.0] {  // UDP can drop packets; copies are ignored on receipt
                queue.asyncAfter(deadline: .now() + delay) { [fd] in
                    for var target in targets {
                        _ = withUnsafePointer(to: &target) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                }
            }
            log("announced \(describe) on \(targets.count) network(s)")
        }
    }

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 512)
        var from = sockaddr_in()
        var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &fromLength) }
        }
        guard n > 0 else { return }

        // Cheap checks first: rate limit, then sender must be on a directly connected subnet.
        let now = Date()
        if now.timeIntervalSince(rateWindow) > 1 { rateWindow = now; rateCount = 0 }
        rateCount += 1
        guard rateCount <= 50 else { notice("rate", "too many packets, dropping some"); return }
        refreshInterfaces()
        let sender = UInt32(bigEndian: from.sin_addr.s_addr)
        guard subnets.contains(where: { sender & $0.mask == $0.network }) else {
            notice("remote", "ignored packet from outside the local network"); return
        }

        // Strict parsing: exactly five non-empty fields in the expected format.
        guard let text = String(bytes: buffer[0..<n], encoding: .utf8) else { return }
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "LGSW2" || parts[0] == "LGSS2",
              isLowerHex(parts[1], count: 16...16) else { return }
        var pid = 0, screenKey = "", screenOurs = false
        if parts[0] == "LGSW2" {
            guard (1...5).contains(parts[2].count), parts[2].allSatisfy(\.isASCII), parts[2].allSatisfy(\.isNumber),
                  let value = Int(parts[2]), value <= 0xFFFF else { return }
            pid = value
        } else {
            guard parts[2].count == 9, let sign = parts[2].last, sign == "+" || sign == "-",
                  isLowerHex(parts[2].dropLast(), count: 8...8) else { return }
            screenKey = String(parts[2].dropLast())
            screenOurs = sign == "+"
        }
        guard (1...14).contains(parts[3].count), parts[3].allSatisfy(\.isASCII), parts[3].allSatisfy(\.isNumber),
              let sentMs = Int64(parts[3]),
              isLowerHex(parts[4], count: 64...64) else { return }
        let nonce = String(parts[1])
        if ownNonces[nonce] != nil { return }  // our own broadcast

        // Authenticate (constant-time comparison).
        let body = parts[0...3].joined(separator: "|")
        var mac: [UInt8] = []
        var index = parts[4].startIndex
        while index < parts[4].endIndex {
            let next = parts[4].index(index, offsetBy: 2)
            mac.append(UInt8(parts[4][index..<next], radix: 16)!)
            index = next
        }
        guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(body.utf8), using: key) else {
            notice("key", "ignored message(s) with wrong pairing key"); return
        }

        // Freshness and replay protection. sentMs has at most 14 digits, so no overflow here.
        seenNonces = seenNonces.filter { now.timeIntervalSince($0.value) < 60 }
        ownNonces = ownNonces.filter { now.timeIntervalSince($0.value) < 60 }
        if seenNonces[nonce] != nil { return }  // another copy of a message already handled
        let skew = abs(nowMs() - sentMs)
        guard skew < 30_000 else {
            notice("clock", "ignored message: the Macs' clocks differ by \(skew / 1000) s (check Date & Time on both)")
            return
        }
        let newest = Int64(UserDefaults.standard.object(forKey: "lastAcceptedMs") as? Int ?? 0)
        guard sentMs > newest else { notice("replay", "ignored an old (replayed) message"); return }
        UserDefaults.standard.set(Int(sentMs), forKey: "lastAcceptedMs")
        seenNonces[nonce] = now

        if parts[0] == "LGSW2" {
            DispatchQueue.main.async { [weak self] in self?.onDeviceArrived?(pid) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.onScreen?(screenKey, screenOurs) }
        }
    }
}

// MARK: - Screens
//
// Optional. A monitor cabled to both Macs stays "connected" to the Mac it isn't showing, so
// that Mac keeps putting the pointer and windows on it. For each monitor listed in
// ~/Library/Application Support/LogiSwitch/screens.json (same order on both Macs), ⌥1, ⌥2…
// hand it over:
//   give (this Mac has it): switch the monitor's input to the other Mac, turn the screen off
//        here, and tell the other Mac to turn it on.
//   take (this Mac turned it off): turn it on here, switch the monitor's input to this Mac,
//        and tell the other Mac to turn it off there.
// The Mac where the key is pressed always switches the input, so it works even if the other
// Mac is off or asleep.
// "Turning off" uses the same private macOS call as display utilities such as BetterDisplay
// (CGSConfigureDisplayEnabled). It lasts until LogiSwitch turns it back on, until you log out,
// or until you quit LogiSwitch. A Mac's last working screen is never turned off.
//
// Switching the input, per monitor:
//   ddc:        the standard DDC/CI "input source" command over the video cable (Apple silicon)
//   samsungTV:  Samsung Smart Monitors ignore DDC but take remote-control key presses over the
//               local network (port 8002, TLS). Pair once with --pair-samsung; the token and the
//               monitor's certificate fingerprint are kept in a private file, and LogiSwitch
//               refuses to talk to it if the certificate changes.
//   neither:    the screen is still turned off and on; press the monitor's own button.

/// Private system functions, looked up at run time so a missing one only disables a feature.
enum PrivateAPI {
    typealias AVCreate = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias AVI2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias AVCopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    typealias DisplayEnable = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> CGError

    static let handle = dlopen(nil, RTLD_NOW)
    static func find<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(handle, name).map { unsafeBitCast($0, to: type) }
    }
    static let avCreate = find("IOAVServiceCreateWithService", AVCreate.self)
    static let avRead = find("IOAVServiceReadI2C", AVI2C.self)
    static let avWrite = find("IOAVServiceWriteI2C", AVI2C.self)
    static let avCopyEDID = find("IOAVServiceCopyEDID", AVCopyEDID.self)
    static let displayEnable = find("CGSConfigureDisplayEnabled", DisplayEnable.self)
}

enum Displays {
    static func active() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return Array(ids[0..<Int(count)])
    }

    static func find(vendor: Int, models: [Int]) -> CGDirectDisplayID? {
        active().first { Int(CGDisplayVendorNumber($0)) == vendor && models.contains(Int(CGDisplayModelNumber($0))) }
    }

    static func name(_ id: CGDirectDisplayID) -> String {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }?
            .localizedName ?? "Display \(id)"
    }

    /// Turns a display on or off for this login session.
    static func setEnabled(_ id: CGDirectDisplayID, _ on: Bool) -> Bool {
        guard let enable = PrivateAPI.displayEnable else { log("this macOS has no display on/off call"); return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config = config else { return false }
        guard enable(config, id, on) == .success else { CGCancelDisplayConfiguration(config); return false }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }
}

/// DDC/CI over the video cable, via the display's IOAVService (Apple silicon only).
enum DDC {
    /// The service of the external display whose EDID has this vendor and one of these model numbers.
    static func service(vendor: Int, models: [Int]) -> CFTypeRef? {
        guard let create = PrivateAPI.avCreate, let copyEDID = PrivateAPI.avCopyEDID else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: CFTypeRef?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard found == nil,
                  (IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String) == "External",
                  let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            var edid: Unmanaged<CFData>?
            guard copyEDID(service, &edid) == kIOReturnSuccess, let data = edid?.takeRetainedValue() as Data?,
                  data.count >= 12 else { continue }
            let b = [UInt8](data)
            if Int(b[8]) << 8 | Int(b[9]) == vendor, models.contains(Int(b[10]) | Int(b[11]) << 8) { found = service }
        }
        return found
    }

    private static func checksummed(_ bytes: [UInt8]) -> [UInt8] {
        bytes + [bytes.reduce(0x6E ^ 0x51, ^)]
    }

    /// Reads a VCP feature's current value, or nil if the monitor doesn't answer.
    static func read(_ service: CFTypeRef, _ code: UInt8) -> Int? {
        guard let write = PrivateAPI.avWrite, let read = PrivateAPI.avRead else { return nil }
        var request = checksummed([0x82, 0x01, code])
        for _ in 0..<4 {
            usleep(10_000)
            guard write(service, 0x37, 0x51, &request, UInt32(request.count)) == kIOReturnSuccess else { continue }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 12)
            guard read(service, 0x37, 0x51, &reply, 12) == kIOReturnSuccess else { continue }
            if reply[2] == 0x02, reply[3] == 0x00, reply[4] == code { return Int(reply[8]) << 8 | Int(reply[9]) }
        }
        return nil
    }

    static func write(_ service: CFTypeRef, _ code: UInt8, _ value: UInt8) -> Bool {
        guard let write = PrivateAPI.avWrite else { return false }
        var request = checksummed([0x84, 0x03, code, 0x00, value])
        var sent = false
        for _ in 0..<2 {  // sent twice: DDC has no acknowledgement and setting a value is idempotent
            usleep(20_000)
            if write(service, 0x37, 0x51, &request, UInt32(request.count)) == kIOReturnSuccess { sent = true }
        }
        return sent
    }
}

/// The IPv4 networks this Mac is directly connected to (network, mask), loopback excluded.
func localSubnets() -> [(network: UInt32, mask: UInt32)] {
    var result: [(network: UInt32, mask: UInt32)] = []
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    var cursor = list
    while let ifa = cursor?.pointee {
        cursor = ifa.ifa_next
        let flags = Int32(ifa.ifa_flags)
        guard let address = ifa.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET), let netmask = ifa.ifa_netmask,
              flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
              flags & IFF_POINTOPOINT == 0 else { continue }  // VPN tunnels can claim wide ranges
        let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        if mask != 0 { result.append((ip & mask, mask)) }
    }
    return result
}

/// A Samsung Smart Monitor's network remote control (Tizen, wss://<host>:8002).
final class SamsungRemote: NSObject, URLSessionDelegate {
    let host: String
    var searching = false                  // trying a device found by search: a wrong certificate is expected
    /// A token the monitor sent that differs from the one used (it issues a new one after Allow).
    private(set) var newToken: String?
    private let pinned: String?           // SHA-256 of the monitor's certificate, from pairing
    private(set) var certificate: String?  // fingerprint seen on this connection

    init(host: String, pinned: String?) { self.host = host; self.pinned = pinned }

    /// Host names and IPv4 addresses only, so the value can't change the URL's meaning.
    static func validHost(_ s: String) -> Bool {
        (1...253).contains(s.count) && s.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "." || $0 == "-"
        }
    }

    static func validKey(_ s: String) -> Bool {
        s.hasPrefix("KEY_") && (5...32).contains(s.count) && s.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_"
        }
    }

    // Pairing data: ~/Library/Application Support/LogiSwitch/samsung-<host>.json, private (0600).
    // <host> is the address in screens.json. If the monitor later gets a new address, it is
    // found again by its device ID and the new address is kept here as "lastHost".
    struct Credentials {
        var token: String
        var certificate: String   // SHA-256 of the monitor's TLS certificate
        var deviceID: String?     // e.g. uuid:…, from the monitor's info page
        var lastHost: String?     // where it was last reached, if not at the configured address

        static func file(_ host: String) -> URL {
            PairKey.directory.appendingPathComponent("samsung-\(host).json")
        }

        static func load(_ host: String) -> Credentials? {
            guard let data = try? Data(contentsOf: file(host)),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  let token = object["token"], let cert = object["certificate"],
                  (1...64).contains(token.count), token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  isLowerHex(Substring(cert), count: 64...64) else { return nil }
            return Credentials(token: token, certificate: cert,
                               deviceID: object["id"].flatMap { SamsungRemote.validDeviceID($0) ? $0 : nil },
                               lastHost: object["lastHost"].flatMap { SamsungRemote.validHost($0) ? $0 : nil })
        }

        func save(_ host: String) -> Bool {
            var object = ["token": token, "certificate": certificate]
            if let id = deviceID { object["id"] = id }
            if let last = lastHost, last != host { object["lastHost"] = last }
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
            return PairKey.writePrivate(data, to: Credentials.file(host))
        }
    }

    static func validDeviceID(_ s: String) -> Bool {
        (8...64).contains(s.count) && s.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == ":" || $0 == "-"
        }
    }

    /// Network settings for talking to the monitor: direct (never through a system proxy, which
    /// could be outside the local network) and with a hard time limit.
    static func directConfiguration(timeout: TimeInterval, lifetime: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = timeout    // idle time
        configuration.timeoutIntervalForResource = lifetime  // whole connection
        return configuration
    }

    /// Reads a small info page: no redirects, at most 64 KB, at most 3 seconds.
    private final class InfoPage: NSObject, URLSessionDataDelegate {
        private let lock = NSLock()
        private var body = Data()
        let done = DispatchSemaphore(value: 0)
        var data: Data { lock.lock(); defer { lock.unlock() }; return body }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock(); body.append(data); let tooBig = body.count > 65_536; lock.unlock()
            if tooBig { dataTask.cancel() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if error != nil { lock.lock(); body = Data(); lock.unlock() }
            done.signal()
        }
    }

    /// The device ID a Samsung TV or monitor reports on its info page (http://<host>:8001/api/v2/).
    /// Plain HTTP, so it is only a hint: the pinned certificate is what proves it's the monitor.
    static func deviceID(at host: String) -> String? {
        guard validHost(host), let url = URL(string: "http://\(host):8001/api/v2/") else { return nil }
        let page = InfoPage()
        let session = URLSession(configuration: directConfiguration(timeout: 3, lifetime: 3), delegate: page, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: url).resume()
        guard page.done.wait(timeout: .now() + 3.5) == .success else { return nil }
        let data = page.data
        guard data.count <= 65_536, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["id"] as? String ?? (object["device"] as? [String: Any])?["id"] as? String,
              validDeviceID(value) else { return nil }
        return value
    }

    /// Finds devices on the local network reporting this device ID: asks who is there with an
    /// SSDP search (UDP multicast to 239.255.255.250:1900), keeps answers from directly connected
    /// subnets only, then checks each one's info page. Returns every match, because anyone can
    /// copy the ID: the caller tries each with the pinned certificate.
    static func find(deviceID: String) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var wait = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = UInt16(1900).bigEndian
        target.sin_addr.s_addr = inet_addr("239.255.255.250")
        let search = Array(("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\n" +
                            "MX: 2\r\nST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n").utf8)
        for _ in 0..<2 {  // UDP can drop packets
            _ = withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, search, search.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        let subnets = localSubnets()
        var hosts: [String] = []
        let deadline = Date().addingTimeInterval(3)
        var buffer = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline, hosts.count < 16 {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
            }
            guard n > 0 else { continue }
            let sender = UInt32(bigEndian: from.sin_addr.s_addr)
            guard subnets.contains(where: { sender & $0.mask == $0.network }),
                  String(decoding: buffer[0..<min(n, 15)], as: UTF8.self).uppercased().hasPrefix("HTTP/1.1 200")
            else { continue }
            let host = String(cString: inet_ntoa(from.sin_addr))
            if !hosts.contains(host) { hosts.append(host) }
        }
        // At most about 15 more seconds of checking (12 s, plus the last page's 3.5 s limit).
        let checkUntil = Date().addingTimeInterval(12)
        return hosts.filter { Date() < checkUntil && SamsungRemote.deviceID(at: $0) == deviceID }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, space.host == host,
              let trust = space.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let fingerprint = hex(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
        certificate = fingerprint
        // The monitor's certificate is self-signed, so it is pinned at pairing instead of checked
        // against a certificate authority.
        if pinned == nil || pinned == fingerprint {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            log(searching ? "\(host): not the paired monitor (different certificate), skipped"
                          : "\(host): the monitor's certificate changed since pairing, refused. If you reset or replaced it, pair again, on a network you trust")
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// Opens the remote-control channel and waits (blocking, up to `timeout`) for the monitor
    /// to accept it. Returns the socket and the token the monitor sent, if any.
    func open(token: String?, timeout: TimeInterval) -> (socket: URLSessionWebSocketTask, session: URLSession, token: String?)? {
        var query = "name=" + Data("LogiSwitch".utf8).base64EncodedString()
        if let token = token { query += "&token=" + token }
        guard SamsungRemote.validHost(host),
              let url = URL(string: "wss://\(host):8002/api/v2/channels/samsung.remote.control?\(query)") else { return nil }
        let session = URLSession(configuration: SamsungRemote.directConfiguration(timeout: timeout + 5, lifetime: 120),
                                 delegate: self, delegateQueue: nil)
        let socket = session.webSocketTask(with: url)
        socket.resume()
        let deadline = Date().addingTimeInterval(timeout)
        while deadline.timeIntervalSinceNow > 0 {
            let done = DispatchSemaphore(value: 0)
            var text: String?, failed = false
            socket.receive { result in
                switch result {
                case .success(.string(let t)): text = t
                case .success: break
                case .failure: failed = true
                }
                done.signal()
            }
            if done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut || failed { break }
            guard let t = text, let object = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any],
                  let event = object["event"] as? String else { continue }
            if event == "ms.channel.connect" {
                return (socket, session, (object["data"] as? [String: Any])?["token"] as? String)
            }
            if event == "ms.channel.unauthorized" { log("\(host): the monitor refused LogiSwitch (pair again)"); break }
            if event == "ms.channel.timeOut" { log("\(host): Allow wasn't pressed on the monitor in time"); break }
        }
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        return nil
    }

    enum PressResult { case sent, notConnected, failed }

    /// Presses remote keys in order (blocking). Source opens a menu, so it gets a longer pause.
    func press(_ keys: [String], token: String, connectTimeout: TimeInterval = 5) -> PressResult {
        guard let link = open(token: token, timeout: connectTimeout) else { log("\(host): could not connect"); return .notConnected }
        if let sent = link.token, sent != token, (1...64).contains(sent.count),
           sent.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { newToken = sent }
        defer { link.socket.cancel(with: .normalClosure, reason: nil); link.session.finishTasksAndInvalidate() }
        for key in keys where SamsungRemote.validKey(key) {
            let message = #"{"method":"ms.remote.control","params":{"Cmd":"Click","DataOfCmd":"\#(key)","Option":"false","TypeOfRemote":"SendRemoteKey"}}"#
            let sent = DispatchSemaphore(value: 0)
            var error: Error?
            link.socket.send(.string(message)) { error = $0; sent.signal() }
            if sent.wait(timeout: .now() + 3) == .timedOut || error != nil { log("\(host): sending \(key) failed"); return .failed }
            Thread.sleep(forTimeInterval: key == "KEY_SOURCE" ? 1.5 : 0.8)
        }
        return .sent
    }

    /// Presses keys on the monitor paired as `configuredHost`, wherever it is now. If it can't be
    /// reached where it was last seen, it is looked for by device ID (no key was pressed yet, so
    /// trying again can't press anything twice). The pinned certificate is checked at every address.
    /// The monitor may stop accepting a saved token (after a reset or update, or when its device
    /// list changes) and then asks for Allow on every connection, sending a new token each time.
    /// Saving that token means it asks once, not every time.
    private static func keepNewToken(_ remote: SamsungRemote, _ credentials: inout Credentials, _ configuredHost: String) {
        guard let token = remote.newToken else { return }
        credentials.token = token
        if credentials.save(configuredHost) { log("\(configuredHost): the monitor gave a new token, saved it") }
    }

    static func press(_ keys: [String], configuredHost: String) -> Bool {
        guard var credentials = Credentials.load(configuredHost) else {
            log("\(configuredHost): not paired, run LogiSwitch --pair-samsung \(configuredHost)"); return false
        }
        let host = credentials.lastHost ?? configuredHost
        let first = SamsungRemote(host: host, pinned: credentials.certificate)
        let result = first.press(keys, token: credentials.token)
        if result == .sent {
            keepNewToken(first, &credentials, configuredHost)
            if credentials.deviceID == nil, let id = deviceID(at: host) {  // paired by an older version
                credentials.deviceID = id
                _ = credentials.save(configuredHost)
            }
            return true
        }
        guard result == .notConnected else { return false }
        guard let id = credentials.deviceID else {
            log("\(configuredHost): can't search for it, it was paired before LogiSwitch saved device IDs. Check its address or pair again")
            return false
        }
        log("\(configuredHost): not at \(host), looking for it on the network")
        // Only the device with the pinned certificate gets the token, so a fake answer can't
        // take it; trying each match means one fake answer can't hide the real monitor either.
        let giveUp = Date().addingTimeInterval(10)
        for found in find(deviceID: id).filter({ $0 != host }).prefix(3) where Date() < giveUp {
            let remote = SamsungRemote(host: found, pinned: credentials.certificate)
            remote.searching = true
            switch remote.press(keys, token: credentials.token, connectTimeout: 3) {
            case .sent:
                log("\(configuredHost): found at \(found)")
                keepNewToken(remote, &credentials, configuredHost)
                credentials.lastHost = found == configuredHost ? nil : found
                _ = credentials.save(configuredHost)
                return true
            case .failed: return false  // reached it, but a key press failed: don't press again
            case .notConnected: continue
            }
        }
        log("\(configuredHost): not found on the network")
        return false
    }
}

struct ScreenConfig {
    enum Input {
        case ddc(thisMac: UInt8, otherMac: UInt8)
        case samsung(host: String, toOtherMac: [String], toThisMac: [String])
        case manual
    }
    let name: String
    let vendor: Int
    /// Some monitors report a different model number on each input (e.g. HDMI and USB-C), so
    /// one screen can list several. Both Macs must list the same ones.
    let models: [Int]
    let input: Input
    /// Names the screen in messages between the Macs: vendor + lowest model number, so both
    /// Macs use the same name whichever input they see.
    var key: String { String(format: "%04x%04x", vendor & 0xFFFF, (models.min() ?? 0) & 0xFFFF) }

    static var file: URL { PairKey.directory.appendingPathComponent("screens.json") }

    /// Accepts 49, "49" or "0x31".
    private static func number(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        guard let s = (value as? String)?.lowercased() else { return nil }
        return s.hasPrefix("0x") ? Int(s.dropFirst(2), radix: 16) : Int(s)
    }

    /// Reads screens.json. Returns [] if there is none; logs and skips entries it can't use.
    static func load() -> [ScreenConfig] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["screens"] as? [[String: Any]] else {
            log("screens.json is not valid, screens are off"); return []
        }
        var screens: [ScreenConfig] = []
        for (index, entry) in list.prefix(9).enumerated() {
            // "model": 57501, or a list when the monitor reports different ones per input.
            let rawModels = entry["model"] as? [Any] ?? [entry["model"] as Any]
            let models = rawModels.prefix(8).compactMap { number($0) }
            guard let vendor = number(entry["vendor"]), (0...0xFFFF).contains(vendor),
                  !models.isEmpty, models.count == rawModels.count,
                  models.allSatisfy({ (0...0xFFFF).contains($0) }) else {
                log("screens.json: screen \(index + 1) needs a vendor and model number(s), skipped"); continue
            }
            let name = String((entry["name"] as? String ?? "Screen \(index + 1)").prefix(40))
            var input = Input.manual
            if let ddc = entry["ddc"] as? [String: Any] {
                guard let mine = number(ddc["thisMac"]), let other = number(ddc["otherMac"]),
                      (1...0xFF).contains(mine), (1...0xFF).contains(other) else {
                    log("screens.json: \(name): ddc needs thisMac and otherMac input codes, skipped"); continue
                }
                input = .ddc(thisMac: UInt8(mine), otherMac: UInt8(other))
            } else if let tv = entry["samsungTV"] as? [String: Any] {
                guard let host = tv["host"] as? String, SamsungRemote.validHost(host),
                      let toOther = tv["toOtherMac"] as? [String], let toThis = tv["toThisMac"] as? [String],
                      (1...10).contains(toOther.count), (1...10).contains(toThis.count),
                      (toOther + toThis).allSatisfy(SamsungRemote.validKey) else {
                    log("screens.json: \(name): samsungTV needs host, toOtherMac and toThisMac (KEY_… names), skipped"); continue
                }
                input = .samsung(host: host, toOtherMac: toOther, toThisMac: toThis)
            }
            let screen = ScreenConfig(name: name, vendor: vendor, models: models, input: input)
            if screens.contains(where: { $0.key == screen.key || ($0.vendor == vendor && !Set($0.models).isDisjoint(with: models)) }) {
                log("screens.json: \(name) has the same vendor and model as another screen, skipped (identical monitors aren't supported yet). Later screens' shortcuts move up by one")
                continue
            }
            screens.append(screen)
        }
        return screens
    }
}

/// Which screens this Mac turned off, kept on disk so a crash or restart doesn't forget them.
/// Display IDs only mean something within one login session; stale entries are dropped.
enum ScreensOff {
    static let defaultsKey = "screensOff"
    static func load() -> [String: CGDirectDisplayID] {
        let saved = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Int] ?? [:]
        let active = Set(Displays.active())
        return saved.compactMapValues { $0 > 0 && $0 <= Int(UInt32.max) ? CGDirectDisplayID($0) : nil }
            .filter { !active.contains($0.value) }  // on again (e.g. after logging out): forget it
    }
    static func save(_ off: [String: CGDirectDisplayID]) {
        UserDefaults.standard.set(off.mapValues { Int($0) }, forKey: defaultsKey)
    }
}

final class Screens {
    let configs: [ScreenConfig]
    var onAnnounce: ((String, Bool) -> Void)?  // screen key, true = the other Mac takes it
    private(set) var off: [String: CGDirectDisplayID]
    private var keptOn = Set<String>()  // given away, but left on: it was this Mac's last screen
    private var busy = Set<String>()
    private let work = DispatchQueue(label: "local.logiswitch.screens")  // DDC and network I/O

    enum State { case here(CGDirectDisplayID), away, missing }

    init(configs: [ScreenConfig]) {
        self.configs = configs
        off = ScreensOff.load()
        ScreensOff.save(off)
    }

    func state(_ screen: ScreenConfig) -> State {
        if let id = Displays.find(vendor: screen.vendor, models: screen.models) {
            return keptOn.contains(screen.key) ? .away : .here(id)
        }
        return off[screen.key] != nil ? .away : .missing
    }

    /// ⌥1, ⌥2…: give the screen away if it's here, take it back if this Mac turned it off.
    func toggle(_ index: Int) -> String {
        guard configs.indices.contains(index) else { return "No screen \(index + 1)" }
        let screen = configs[index]
        guard !busy.contains(screen.key) else { return "\(screen.name): still switching" }
        switch state(screen) {
        case .here(let id):
            handOver(screen, id)
            onAnnounce?(screen.key, true)
            return "\(screen.name) → other Mac"
        case .away:
            // If it can't be turned on here (e.g. its cable to this Mac was unplugged), say so and
            // leave the other Mac alone, so neither Mac ends up without it.
            guard turnOn(screen) else { return "\(screen.name): could not turn it on here" }
            busy.insert(screen.key)
            // The Mac where the key was pressed always switches the input: it works even if the
            // other Mac is off, asleep or out of date.
            switchInput(screen, toThisMac: true, after: 1.5) { self.busy.remove(screen.key) }
            onAnnounce?(screen.key, false)
            return "\(screen.name) → this Mac"
        case .missing:
            return "\(screen.name): not connected"
        }
    }

    /// The other Mac gave this screen to us (`ours`), or took it.
    func otherMac(changed key: String, ours: Bool) {
        guard let screen = configs.first(where: { $0.key == key }) else { return }
        if ours {
            if off[key] != nil || keptOn.contains(key) { log("\(screen.name): the other Mac gave it back"); turnOn(screen) }
        } else if case .here(let id) = state(screen), !busy.contains(key) {
            log("\(screen.name): the other Mac took it")
            // The other Mac switched the input. DDC is repeated (setting a value twice is harmless,
            // and it helps if the other Mac couldn't reach the monitor); Samsung key presses are
            // relative to the current input, so they must be sent exactly once.
            if case .ddc = screen.input { handOver(screen, id) } else { turnOff(screen, id) }
        }
    }

    /// Switches the monitor to the other Mac and turns it off here. DDC needs the screen on,
    /// so there the input is switched first; otherwise the screen goes off right away.
    private func handOver(_ screen: ScreenConfig, _ id: CGDirectDisplayID) {
        busy.insert(screen.key)
        if case .ddc = screen.input {
            switchInput(screen, toThisMac: false) {
                self.busy.remove(screen.key)
                if case .here(let current) = self.state(screen) { self.turnOff(screen, current) }
            }
        } else {
            turnOff(screen, id)
            switchInput(screen, toThisMac: false) { self.busy.remove(screen.key) }
        }
    }

    /// Menu: turn it off here without touching the monitor's input.
    func turnOffHereOnly(_ index: Int) {
        guard configs.indices.contains(index), case .here(let id) = state(configs[index]) else { return }
        turnOff(configs[index], id)
    }

    func turnAllOn() {
        for screen in configs where off[screen.key] != nil { turnOn(screen) }
        for (key, id) in off { if Displays.setEnabled(id, true) { off[key] = nil } }  // not in screens.json any more
        ScreensOff.save(off)
    }

    /// Screens this Mac could still use if `id` went off: active ones, minus any that were given
    /// away but left on (they show the other Mac).
    private func workingScreens(besides id: CGDirectDisplayID) -> Int {
        let givenAway = Set(configs.filter { keptOn.contains($0.key) }
                                   .compactMap { Displays.find(vendor: $0.vendor, models: $0.models) })
        return Displays.active().filter { $0 != id && !givenAway.contains($0) }.count
    }

    private func turnOff(_ screen: ScreenConfig, _ id: CGDirectDisplayID) {
        guard workingScreens(besides: id) > 0 else {
            keptOn.insert(screen.key)  // still counts as given away, so the next press takes it back
            log("\(screen.name): kept on here, it's this Mac's only working screen"); return
        }
        if Displays.setEnabled(id, false) {
            off[screen.key] = id
            ScreensOff.save(off)
            log("\(screen.name): turned off here")
        } else {
            log("\(screen.name): could not turn it off")
        }
    }

    @discardableResult
    private func turnOn(_ screen: ScreenConfig) -> Bool {
        keptOn.remove(screen.key)
        guard let id = off[screen.key] else { return Displays.find(vendor: screen.vendor, models: screen.models) != nil }
        if Displays.setEnabled(id, true) || Displays.find(vendor: screen.vendor, models: screen.models) != nil {
            off[screen.key] = nil
            ScreensOff.save(off)
            log("\(screen.name): turned on here")
            return true
        }
        log("\(screen.name): could not turn it on")
        return false
    }

    private func switchInput(_ screen: ScreenConfig, toThisMac: Bool, after delay: TimeInterval = 0,
                             done: @escaping () -> Void) {
        let finish = { DispatchQueue.main.async(execute: done) }
        switch screen.input {
        case .manual:
            finish()
        case .ddc(let mine, let other):
            let target = toThisMac ? mine : other
            work.asyncAfter(deadline: .now() + delay) {
                defer { finish() }
                // After turning a screen on, its DDC link can take a moment to come back.
                for attempt in 0..<5 {
                    if let service = DDC.service(vendor: screen.vendor, models: screen.models) {
                        if DDC.read(service, 0x60) == Int(target) { log("\(screen.name): input already set"); return }
                        let ok = DDC.write(service, 0x60, target)
                        log(String(format: "\(screen.name): input -> 0x%02x %@", target, ok ? "sent" : "failed"))
                        return
                    }
                    if attempt < 4 { Thread.sleep(forTimeInterval: 1) }
                }
                log("\(screen.name): no DDC connection found, press the monitor's input button")
            }
        case .samsung(let host, let toOther, let toThis):
            work.async {
                defer { finish() }
                let ok = SamsungRemote.press(toThisMac ? toThis : toOther, configuredHost: host)
                log("\(screen.name): input keys \(ok ? "sent" : "failed")")
            }
        }
    }
}

// MARK: - Command-line modes (used by install.sh)

if arguments.contains("--has-key") {
    PairKey.migrate()
    exit(PairKey.load() == nil ? 1 : 0)
}
if arguments.contains("--new-key") {
    guard let key = PairKey.generate(), PairKey.save(key) else {
        FileHandle.standardError.write("Could not save the pairing key.\n".data(using: .utf8)!); exit(1)
    }
    print(key)
    exit(0)
}
if arguments.contains("--set-key") {
    guard let line = readLine(), let key = PairKey.normalized(line) else {
        FileHandle.standardError.write("That does not look like a pairing key (32+ hex characters).\n".data(using: .utf8)!)
        exit(1)
    }
    guard PairKey.save(key) else {
        FileHandle.standardError.write("Could not save the pairing key.\n".data(using: .utf8)!); exit(1)
    }
    exit(0)
}
if arguments.contains("--list-screens") {
    let displays = Displays.active().filter { CGDisplayIsBuiltin($0) == 0 }
    if displays.isEmpty { print("No external monitors are on right now.") }
    for id in displays {
        let vendor = Int(CGDisplayVendorNumber(id)), model = Int(CGDisplayModelNumber(id))
        print("\(Displays.name(id))\n  \"vendor\": \(vendor), \"model\": \(model)")
        if let service = DDC.service(vendor: vendor, models: [model]), let input = DDC.read(service, 0x60) {
            print(String(format: "  DDC works. Showing input 0x%02x now (this Mac's input, if it's showing this Mac).", input))
        } else {
            print("  No DDC reply: use \"samsungTV\" if it's a Samsung Smart Monitor, otherwise leave input switching out.")
        }
    }
    print("\nSome monitors report a different model number on each input. If the other Mac shows a")
    print("different number for the same monitor, list both on both Macs: \"model\": [57501, 57504].")
    print("\nConfig file: \(ScreenConfig.file.path)  (see README → Screens)")
    exit(0)
}
if let flag = arguments.firstIndex(of: "--pair-samsung") {
    guard arguments.count > flag + 1, SamsungRemote.validHost(arguments[flag + 1]) else {
        print("Usage: LogiSwitch --pair-samsung <monitor's IP address>"); exit(1)
    }
    let host = arguments[flag + 1]
    print("Asking \(host) to allow LogiSwitch. Select Allow on the monitor within 30 seconds…")
    let remote = SamsungRemote(host: host, pinned: nil)
    guard let link = remote.open(token: nil, timeout: 40), let token = link.token, let cert = remote.certificate else {
        print("Pairing failed (no Allow, or not a Samsung Smart Monitor). Details: ~/Library/Logs/LogiSwitch.log")
        logQueue.sync {}; exit(1)
    }
    link.socket.cancel(with: .normalClosure, reason: nil)
    // The device ID lets LogiSwitch find the monitor again if its address changes.
    let id = SamsungRemote.deviceID(at: host)
    guard (1...64).contains(token.count), token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
          SamsungRemote.Credentials(token: token, certificate: cert, deviceID: id, lastHost: nil).save(host) else {
        print("Paired, but could not save the pairing."); exit(1)
    }
    print("Paired. Saved to \(SamsungRemote.Credentials.file(host).path) (readable only by you).")
    print("Monitor certificate (SHA-256): \(cert)")
    print("LogiSwitch will only talk to the device with this certificate. Pair on a network you trust.")
    print(id == nil ? "Couldn't read the monitor's device ID, so it can't be found again if its address changes."
                    : "If its address changes, LogiSwitch will find it again on your network.")
    exit(0)
}
if arguments.contains("--screens-on") {
    var off = ScreensOff.load()
    for (key, id) in off where Displays.setEnabled(id, true) { off[key] = nil }
    ScreensOff.save(off)
    print(off.isEmpty ? "All screens LogiSwitch turned off are on again." : "Some screens could not be turned on: \(off)")
    exit(off.isEmpty ? 0 : 1)
}

// MARK: - App (menu bar + global shortcut)

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: AppDelegate!
    var switcher: Switcher!
    var screens = Screens(configs: [])
    var statusItem: NSStatusItem!
    var lastResultItem = NSMenuItem(title: "Ready", action: nil, keyEquivalent: "")
    var hotKeyRefs: [EventHotKeyRef?] = []
    var screenItems: [NSMenuItem] = []
    var link: Link?
    var terminateSource: DispatchSourceSignal?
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
            if arguments.contains("--probe") { logQueue.sync {}; exit(1) }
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

        // pkill, launchctl and logout send SIGTERM, which skips applicationWillTerminate: turn it
        // into a normal quit so screens LogiSwitch turned off come back on.
        signal(SIGTERM, SIG_IGN)
        let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminate.setEventHandler { NSApp.terminate(nil) }
        terminate.resume()
        terminateSource = terminate

        switcher = Switcher()
        if arguments.contains("--probe") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.switcher.switchToOtherMac(dryRun: true)
                logQueue.sync {}  // write pending log lines before exiting
                exit(0)
            }
            return
        }

        PairKey.migrate()
        screens = Screens(configs: ScreenConfig.load())
        if !screens.configs.isEmpty {
            log("Screens: " + screens.configs.enumerated().map { "⌥\($0.offset + 1) \($0.element.name)" }.joined(separator: ", "))
        }
        if let pairKey = PairKey.load(), let link = Link(pairKey: pairKey) {
            screens.onAnnounce = { key, theirs in link.announce(screen: key, theirsNow: theirs) }
            link.onScreen = { [weak self] key, ours in self?.screens.otherMac(changed: key, ours: ours) }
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
            log("Sync is off: no pairing key (run install.sh) or the network is unavailable")
        }
        setUpMenu()
        registerHotKey()
        switcher.markReady()
    }

    func setUpMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "⇄"
        statusItem.button?.toolTip = "LogiSwitch: ⌥` moves mouse + keyboard to the other Mac"

        let menu = NSMenu()
        let switchItem = NSMenuItem(title: "Switch to Other Mac", action: #selector(switchNow), keyEquivalent: "`")
        switchItem.keyEquivalentModifierMask = [.option]
        switchItem.target = self
        menu.addItem(switchItem)
        menu.addItem(lastResultItem)
        syncItem.action = #selector(toggleSync)
        syncItem.target = self
        refreshSyncItem()
        menu.addItem(syncItem)
        if !screens.configs.isEmpty {
            menu.addItem(.separator())
            for index in screens.configs.indices {
                let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                let toggle = NSMenuItem(title: "", action: #selector(toggleScreen(_:)), keyEquivalent: "\(index + 1)")
                toggle.keyEquivalentModifierMask = [.option]
                let offOnly = NSMenuItem(title: "Turn Off Here Only (don't switch input)",
                                         action: #selector(turnOffHereOnly(_:)), keyEquivalent: "")
                for item in [toggle, offOnly] { item.tag = index; item.target = self; item.indentationLevel = 1 }
                screenItems += [header, toggle, offOnly]
                [header, toggle, offOnly].forEach(menu.addItem)
            }
            let allOn = NSMenuItem(title: "Turn All Screens Back On Here", action: #selector(turnAllScreensOn), keyEquivalent: "")
            allOn.target = self
            menu.addItem(allOn)
            menu.delegate = self
        }
        menu.addItem(.separator())
        let logItem = NSMenuItem(title: "Show Log", action: #selector(showLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)
        menu.addItem(NSMenuItem(title: "Quit LogiSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    func registerHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey) == noErr,
                  hotKey.signature == OSType(0x4C475357) else { return OSStatus(eventNotHandledErr) }
            let id = Int(hotKey.id)
            DispatchQueue.main.async {
                if id >= 10 { AppDelegate.shared.runScreen(id - 10) } else { AppDelegate.shared.switchNow() }
            }
            return noErr
        }, 1, &eventType, nil, nil)

        // id 1: ⌥`   id 10 + n: ⌥(n + 1) for screen n
        let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                         kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        var keys = [(kVK_ANSI_Grave, 1, "⌥`")]
        for index in screens.configs.indices { keys.append((digitKeys[index], 10 + index, "⌥\(index + 1)")) }
        for (keyCode, id, label) in keys {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(keyCode), UInt32(optionKey),
                                             EventHotKeyID(signature: OSType(0x4C475357), id: UInt32(id)),  // 'LGSW'
                                             GetApplicationEventTarget(), 0, &ref)
            hotKeyRefs.append(ref)
            log(status == noErr ? "Shortcut \(label) registered" : "Shortcut \(label) registration failed: \(status)")
        }
    }

    @objc func switchNow() {
        lastResultItem.title = "Last: " + switcher.switchToOtherMac()
    }

    func runScreen(_ index: Int) {
        lastResultItem.title = "Last: " + screens.toggle(index)
    }

    @objc func toggleScreen(_ sender: NSMenuItem) { runScreen(sender.tag) }

    @objc func turnOffHereOnly(_ sender: NSMenuItem) { screens.turnOffHereOnly(sender.tag) }

    @objc func turnAllScreensOn() { screens.turnAllOn() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for (index, screen) in screens.configs.enumerated() where screenItems.count >= 3 * (index + 1) {
            let header = screenItems[3 * index], toggle = screenItems[3 * index + 1], offOnly = screenItems[3 * index + 2]
            switch screens.state(screen) {
            case .here:
                header.title = "\(screen.name): on this Mac"
                toggle.title = "Give to Other Mac"; toggle.isHidden = false; offOnly.isHidden = false
            case .away:
                header.title = "\(screen.name): given to the other Mac"
                toggle.title = "Take Back"; toggle.isHidden = false; offOnly.isHidden = true
            case .missing:
                header.title = "\(screen.name): not connected"
                toggle.isHidden = true; offOnly.isHidden = true
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        screens.turnAllOn()  // quitting must never leave a screen off
        logQueue.sync {}
    }

    func refreshSyncItem() {
        if link == nil {
            syncItem.title = "Keep Mouse + Keyboard Together (not paired)"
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
