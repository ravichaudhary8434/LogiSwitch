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
// Command line (used by install.sh; none of these need Input Monitoring except --probe):
//   --probe     list devices and their channels, switch nothing
//   --has-key   exit 0 if a pairing key is stored (moves a key stored by older versions)
//   --new-key   create, store and print a new pairing key
//   --set-key   read a pairing key from stdin and store it

import AppKit
import Carbon
import IOKit.hid
import CryptoKit
import Security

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
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            // Write a private temp file, then rename it into place (atomic).
            let temp = directory.appendingPathComponent(".pairing-key.\(getpid())")
            try? files.removeItem(at: temp)
            guard files.createFile(atPath: temp.path, contents: Data((key + "\n").utf8),
                                   attributes: [.posixPermissions: 0o600]) else { return false }
            guard rename(temp.path, file.path) == 0 else { try? files.removeItem(at: temp); return false }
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
// Message:  LGSW2|<nonce>|<product id>|<unix time ms>|<hmac>
//   nonce:  16 random hex chars, new for every message (no stable ID to track a Mac by)
//   hmac:   HMAC-SHA256 over the first four fields, keyed with the pairing key
// Accepted only if: sent from a directly connected subnet, correctly signed, within 30 s of
// our clock, not seen before, and newer than the newest message ever accepted (persisted,
// so a recorded message cannot be replayed even after a restart).

final class Link {
    static let port: UInt16 = 47811
    var onDeviceArrived: ((Int) -> Void)?   // called on the main queue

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
        queue.async { [self] in
            refreshInterfaces()
            guard let nonceBytes = PairKey.generate() else { return }
            let nonce = String(nonceBytes.prefix(16))
            let body = "LGSW2|\(nonce)|\(pid)|\(nowMs())"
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
            log(String(format: "announced device 0x%04lx on %ld network(s)", pid, targets.count))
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
        guard parts.count == 5, parts[0] == "LGSW2",
              isLowerHex(parts[1], count: 16...16),
              (1...5).contains(parts[2].count), parts[2].allSatisfy(\.isASCII), parts[2].allSatisfy(\.isNumber),
              let pid = Int(parts[2]), pid <= 0xFFFF,
              (1...14).contains(parts[3].count), parts[3].allSatisfy(\.isASCII), parts[3].allSatisfy(\.isNumber),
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

        DispatchQueue.main.async { [weak self] in self?.onDeviceArrived?(pid) }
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
        if let pairKey = PairKey.load(), let link = Link(pairKey: pairKey) {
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
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_Grave), UInt32(optionKey),
                                         hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        log(status == noErr ? "Shortcut ⌥` registered" : "Shortcut registration failed: \(status)")
    }

    @objc func switchNow() {
        lastResultItem.title = "Last: " + switcher.switchToOtherMac()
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
