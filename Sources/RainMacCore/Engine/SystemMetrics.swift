import Foundation
import Darwin
import IOKit
import IOKit.ps

public struct SystemSnapshot: Sendable {
    public var cpuTotalPercent: Double = 0
    public var cpuCorePercents: [Double] = []
    public var gpuUtilizationPercent: Double = 0
    public var memoryTotalBytes: UInt64 = 0
    public var memoryUsedBytes: UInt64 = 0
    public var memoryFreeBytes: UInt64 = 0
    public var swapTotalBytes: UInt64 = 0
    public var swapUsedBytes: UInt64 = 0
    public var netInBytesPerSec: Double = 0
    public var netOutBytesPerSec: Double = 0
    public var netTotalInBytes: UInt64 = 0
    public var netTotalOutBytes: UInt64 = 0
    public var batteryPercent: Double = 100
    public var batteryACConnected: Bool = true
    public var batteryCharging: Bool = false
    public var batteryMinutesRemaining: Int = -1
    public var uptimeSeconds: Double = 0
    public var hostname: String = ""
    public var username: String = ""
    public var osVersion: String = ""
    public var localIPAddress: String = "127.0.0.1"
    public var trashItemCount: Int = 0
    public var trashTotalBytes: UInt64 = 0
    public var systemVolumePercent: Double = 50
    public var systemVolumeMuted: Bool = false
}

public struct NowPlayingSnapshot: Sendable {
    public var playerName: String = "Music"
    public var title: String = "Not Playing"
    public var artist: String = ""
    public var album: String = ""
    public var state: Int = 0
    public var durationSeconds: Double = 0
    public var positionSeconds: Double = 0
    public var volume: Double = 50

    public var progressPercent: Double {
        guard durationSeconds > 0 else { return 0 }
        return max(0, min(100, (positionSeconds / durationSeconds) * 100.0))
    }

    public var statusString: String {
        switch state {
        case 1: return "Playing"
        case 2: return "Paused"
        default: return "Stopped"
        }
    }
}

public final class SystemMetricsCollector {
    public static let shared = SystemMetricsCollector()

    private let lock = NSLock()
    private var prevCPUTicks: [(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)] = []
    private var prevNetIn: UInt64 = 0
    private var prevNetOut: UInt64 = 0
    private var prevNetTimestamp: Date?
    private var lastSnapshotTime: Date = .distantPast
    private var cachedSnapshot = SystemSnapshot()

    private var lastTrashScan: Date = .distantPast
    private var cachedTrashCount: Int = 0
    private var cachedTrashBytes: UInt64 = 0

    private var lastNowPlayingPoll: Date = .distantPast
    private var isPollingNowPlaying = false
    private var cachedNowPlaying = NowPlayingSnapshot()

    private var lastVolumePoll: Date = .distantPast
    private var isPollingVolume = false
    private var cachedVolumePercent: Double = 50
    private var cachedVolumeMuted: Bool = false

    private init() {
        cachedSnapshot.hostname = ProcessInfo.processInfo.hostName
        cachedSnapshot.username = NSUserName()
        cachedSnapshot.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        cachedSnapshot.memoryTotalBytes = ProcessInfo.processInfo.physicalMemory
        _ = sampleCPU()
    }

    public func currentSnapshot(includeTrash: Bool = false) -> SystemSnapshot {
        lock.lock()
        let now = Date()
        if now.timeIntervalSince(lastSnapshotTime) < 0.25 {
            let snap = cachedSnapshot
            lock.unlock()
            if includeTrash {
                refreshTrashIfNeeded()
            }
            return snap
        }
        lastSnapshotTime = now
        lock.unlock()

        let (totalCPU, coresCPU) = sampleCPU()
        let gpuPct = sampleGPUUtilization()
        let mem = sampleMemory()
        let swap = sampleSwap()
        let net = sampleNetwork(now: now)
        let batt = sampleBattery()
        let ip = sampleLocalIP()

        if includeTrash {
            refreshTrashIfNeeded()
        }

        lock.lock()
        cachedSnapshot.cpuTotalPercent = totalCPU
        cachedSnapshot.cpuCorePercents = coresCPU
        cachedSnapshot.gpuUtilizationPercent = gpuPct
        cachedSnapshot.memoryTotalBytes = mem.total
        cachedSnapshot.memoryUsedBytes = mem.used
        cachedSnapshot.memoryFreeBytes = mem.free
        cachedSnapshot.swapTotalBytes = swap.total
        cachedSnapshot.swapUsedBytes = swap.used
        cachedSnapshot.netInBytesPerSec = net.inPerSec
        cachedSnapshot.netOutBytesPerSec = net.outPerSec
        cachedSnapshot.netTotalInBytes = net.totalIn
        cachedSnapshot.netTotalOutBytes = net.totalOut
        cachedSnapshot.batteryPercent = batt.percent
        cachedSnapshot.batteryACConnected = batt.acConnected
        cachedSnapshot.batteryCharging = batt.charging
        cachedSnapshot.batteryMinutesRemaining = batt.minutesRemaining
        cachedSnapshot.uptimeSeconds = ProcessInfo.processInfo.systemUptime
        cachedSnapshot.localIPAddress = ip
        cachedSnapshot.trashItemCount = cachedTrashCount
        cachedSnapshot.trashTotalBytes = cachedTrashBytes
        cachedSnapshot.systemVolumePercent = cachedVolumePercent
        cachedSnapshot.systemVolumeMuted = cachedVolumeMuted
        let result = cachedSnapshot
        lock.unlock()
        return result
    }

    public func diskSpace(forPath path: String) -> (free: UInt64, used: UInt64, total: UInt64) {
        let resolvedPath = resolveMacDiskMountPath(path)
        var stat = statfs()
        if statfs(resolvedPath, &stat) == 0 {
            let blockSize = UInt64(stat.f_bsize)
            let total = UInt64(stat.f_blocks) * blockSize
            let free = UInt64(stat.f_bavail) * blockSize
            let used = total > free ? total - free : 0
            return (free, used, total)
        }
        return (0, 0, 0)
    }

    private func resolveMacDiskMountPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        if trimmed.hasPrefix("/") { return trimmed }
        let upper = trimmed.uppercased()
        if upper.hasPrefix("C:") || upper == "C" {
            return "/"
        }

        if upper.count >= 1, let firstScalar = upper.unicodeScalars.first, firstScalar >= "D" && firstScalar <= "Z" {
            let index = Int(firstScalar.value - UnicodeScalar("D").value)
            if let vols = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
                let external = vols.filter { $0 != "Macintosh HD" && !$0.hasPrefix(".") }.sorted()
                if index < external.count {
                    return "/Volumes/\(external[index])"
                }
            }
            return "/"
        }
        return "/"
    }

    public func currentSystemVolume() -> (percent: Double, muted: Bool) {
        lock.lock()
        let now = Date()
        let shouldPoll = now.timeIntervalSince(lastVolumePoll) >= 1.5 && !isPollingVolume
        if shouldPoll {
            isPollingVolume = true
            lastVolumePoll = now
        }
        let result = (cachedVolumePercent, cachedVolumeMuted)
        lock.unlock()

        if shouldPoll {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self = self else { return }
                let out = self.runAppleScriptSync("set vs to get volume settings\nreturn (output volume of vs as string) & \"|\" & (output muted of vs as string)")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = out.components(separatedBy: "|")
                if parts.count == 2, let vol = Double(parts[0]) {
                    let muted = parts[1].lowercased() == "true"
                    self.lock.lock()
                    self.cachedVolumePercent = max(0, min(100, vol))
                    self.cachedVolumeMuted = muted
                    self.isPollingVolume = false
                    self.lock.unlock()
                } else {
                    self.lock.lock()
                    self.isPollingVolume = false
                    self.lock.unlock()
                }
            }
        }
        return result
    }

    public func handleSystemVolumeCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower == "togglemute" {
            lock.lock()
            let newMute = !cachedVolumeMuted
            cachedVolumeMuted = newMute
            lock.unlock()
            runAppleScriptAsync("set volume output muted \(newMute ? "true" : "false")")
            return
        }

        if lower.hasPrefix("changevolume ") {
            let arg = trimmed.dropFirst("changevolume ".count).trimmingCharacters(in: .whitespaces)
            if let delta = Double(arg) {
                lock.lock()
                let next = max(0, min(100, cachedVolumePercent + delta))
                cachedVolumePercent = next
                lock.unlock()
                runAppleScriptAsync("set volume output volume \(Int(next.rounded()))")
            }
            return
        }

        if lower.hasPrefix("setvolume ") {
            let arg = trimmed.dropFirst("setvolume ".count).trimmingCharacters(in: .whitespaces)
            if let val = Double(arg) {
                let clamped = max(0, min(100, val))
                lock.lock()
                cachedVolumePercent = clamped
                lock.unlock()
                runAppleScriptAsync("set volume output volume \(Int(clamped.rounded()))")
            }
        }
    }

    public func isProcessRunning(_ name: String) -> Bool {
        let clean = name.replacingOccurrences(of: ".exe", with: "", options: .caseInsensitive)
        guard !clean.isEmpty else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-if", clean]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    public func emptyTrash() {
        let script = "tell application \"Finder\" to empty the trash"
        runAppleScriptAsync(script)
    }

    public func currentNowPlaying(preferredPlayer: String? = nil) -> NowPlayingSnapshot {
        lock.lock()
        let now = Date()
        let shouldPoll = now.timeIntervalSince(lastNowPlayingPoll) >= 2.0 && !isPollingNowPlaying
        if shouldPoll {
            isPollingNowPlaying = true
            lastNowPlayingPoll = now
        }
        let snap = cachedNowPlaying
        lock.unlock()

        if shouldPoll {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self = self else { return }
                let updated = self.queryNowPlayingSync(preferred: preferredPlayer)
                self.lock.lock()
                self.cachedNowPlaying = updated
                self.isPollingNowPlaying = false
                self.lock.unlock()
            }
        }

        return snap
    }

    public func sendNowPlayingCommand(_ command: String, preferredPlayer: String? = nil) {
        let lower = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetApp: String
        lock.lock()
        let currentPlayer = cachedNowPlaying.playerName
        lock.unlock()

        if let pref = preferredPlayer?.lowercased(), pref.contains("spotify") {
            targetApp = "Spotify"
        } else if currentPlayer == "Spotify" {
            targetApp = "Spotify"
        } else {
            targetApp = "Music"
        }

        let verb: String
        switch lower {
        case "playpause": verb = "playpause"
        case "play": verb = "play"
        case "pause": verb = "pause"
        case "stop": verb = "stop"
        case "next": verb = "next track"
        case "previous": verb = "previous track"
        default:
            if lower.hasPrefix("setvolume ") {
                let val = lower.replacingOccurrences(of: "setvolume ", with: "")
                runAppleScriptAsync("if application \"\(targetApp)\" is running then tell application \"\(targetApp)\" to set sound volume to \(val)")
            } else if lower.hasPrefix("setposition ") {
                let arg = lower.replacingOccurrences(of: "setposition ", with: "").trimmingCharacters(in: .whitespaces)
                if let pct = Double(arg) {
                    let clamped = max(0, min(100, pct))
                    lock.lock()
                    let dur = cachedNowPlaying.durationSeconds
                    lock.unlock()
                    if dur > 0 {
                        let targetSec = dur * (clamped / 100.0)
                        runAppleScriptAsync("if application \"\(targetApp)\" is running then tell application \"\(targetApp)\" to set player position to \(targetSec)")
                    }
                }
            }
            return
        }

        runAppleScriptAsync("if application \"\(targetApp)\" is running then tell application \"\(targetApp)\" to \(verb)")

        lock.lock()
        lastNowPlayingPoll = .distantPast
        lock.unlock()
    }

    private func queryNowPlayingSync(preferred: String?) -> NowPlayingSnapshot {
        let script = """
        set outText to ""
        if application "Spotify" is running then
            tell application "Spotify"
                set st to player state as string
                if st is "playing" or st is "paused" then
                    set tName to name of current track
                    set tArtist to artist of current track
                    set tAlbum to album of current track
                    set tDur to (duration of current track) / 1000
                    set tPos to player position
                    set tVol to sound volume
                    return "Spotify||" & st & "||" & tName & "||" & tArtist & "||" & tAlbum & "||" & tDur & "||" & tPos & "||" & tVol
                end if
            end tell
        end if
        if application "Music" is running then
            tell application "Music"
                set st to player state as string
                if st is "playing" or st is "paused" then
                    set tName to name of current track
                    set tArtist to artist of current track
                    set tAlbum to album of current track
                    set tDur to duration of current track
                    set tPos to player position
                    set tVol to sound volume
                    return "Music||" & st & "||" & tName & "||" & tArtist & "||" & tAlbum & "||" & tDur & "||" & tPos & "||" & tVol
                end if
            end tell
        end if
        return ""
        """

        let output = runAppleScriptSync(script).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            return NowPlayingSnapshot()
        }
        let parts = output.components(separatedBy: "||")
        guard parts.count >= 8 else { return NowPlayingSnapshot() }

        let stateStr = parts[1].lowercased()
        let stateCode = stateStr == "playing" ? 1 : (stateStr == "paused" ? 2 : 0)

        return NowPlayingSnapshot(
            playerName: parts[0],
            title: parts[2],
            artist: parts[3],
            album: parts[4],
            state: stateCode,
            durationSeconds: floor(Double(parts[5]) ?? 0),
            positionSeconds: floor(Double(parts[6]) ?? 0),
            volume: Double(parts[7]) ?? 50
        )
    }

    private func runAppleScriptSync(_ source: String) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    private func runAppleScriptAsync(_ source: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = self?.runAppleScriptSync(source)
        }
    }

    private func sampleGPUUtilization() -> Double {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return 0
        }
        defer { IOObjectRelease(iterator) }

        var maxUtil: Double = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = propsRef?.takeRetainedValue() as? [String: Any],
               let stats = dict["PerformanceStatistics"] as? [String: Any] {
                if let devUtil = stats["Device Utilization %"] as? NSNumber {
                    maxUtil = max(maxUtil, devUtil.doubleValue)
                } else if let rendUtil = stats["Renderer Utilization %"] as? NSNumber {
                    maxUtil = max(maxUtil, rendUtil.doubleValue)
                } else if let gpuAct = stats["GPU Activity(%)"] as? NSNumber {
                    maxUtil = max(maxUtil, gpuAct.doubleValue)
                }
            }
        }
        return max(0, min(100, maxUtil))
    }

    private func sampleCPU() -> (total: Double, cores: [Double]) {
        var numCPUsU: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUsU,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return (0, [])
        }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        let coreCount = Int(numCPUsU)
        var currentTicks: [(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)] = []
        currentTicks.reserveCapacity(coreCount)

        for i in 0..<coreCount {
            let base = i * Int(CPU_STATE_MAX)
            let user = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])
            let system = UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])
            let idle = UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])
            let nice = UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            currentTicks.append((user, system, idle, nice))
        }

        lock.lock()
        let prev = prevCPUTicks
        prevCPUTicks = currentTicks
        lock.unlock()

        guard prev.count == currentTicks.count else {
            return (0, Array(repeating: 0, count: coreCount))
        }

        var coreUsages: [Double] = []
        var totalUsed: Double = 0
        var totalAll: Double = 0

        for i in 0..<coreCount {
            let du = Double(currentTicks[i].user &- prev[i].user)
            let ds = Double(currentTicks[i].system &- prev[i].system)
            let di = Double(currentTicks[i].idle &- prev[i].idle)
            let dn = Double(currentTicks[i].nice &- prev[i].nice)
            let used = du + ds + dn
            let all = used + di
            let pct = all > 0 ? (used / all) * 100.0 : 0
            coreUsages.append(max(0, min(100, pct)))
            totalUsed += used
            totalAll += all
        }

        let totalPct = totalAll > 0 ? (totalUsed / totalAll) * 100.0 : 0
        return (max(0, min(100, totalPct)), coreUsages)
    }

    private func sampleMemory() -> (total: UInt64, used: UInt64, free: UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return (total, 0, total)
        }

        let pageSize = UInt64(vm_kernel_page_size)
        let active = UInt64(vmStat.active_count) * pageSize
        let wired = UInt64(vmStat.wire_count) * pageSize
        let compressed = UInt64(vmStat.compressor_page_count) * pageSize
        let used = min(total, active + wired + compressed)
        let free = total > used ? total - used : 0
        return (total, used, free)
    }

    private func sampleSwap() -> (total: UInt64, used: UInt64) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            return (swap.xsu_total, swap.xsu_used)
        }
        return (0, 0)
    }

    private func sampleNetwork(now: Date) -> (inPerSec: Double, outPerSec: Double, totalIn: UInt64, totalOut: UInt64) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return (0, 0, 0, 0)
        }
        defer { freeifaddrs(ifaddr) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK) {
                if let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                    totalIn &+= UInt64(data.pointee.ifi_ibytes)
                    totalOut &+= UInt64(data.pointee.ifi_obytes)
                }
            }
            ptr = current.pointee.ifa_next
        }

        lock.lock()
        let oldIn = prevNetIn
        let oldOut = prevNetOut
        let oldTime = prevNetTimestamp
        prevNetIn = totalIn
        prevNetOut = totalOut
        prevNetTimestamp = now
        lock.unlock()

        guard let prevTime = oldTime else {
            return (0, 0, totalIn, totalOut)
        }
        let dt = now.timeIntervalSince(prevTime)
        guard dt > 0.05 else {
            return (0, 0, totalIn, totalOut)
        }

        let dIn = totalIn >= oldIn ? Double(totalIn - oldIn) : 0
        let dOut = totalOut >= oldOut ? Double(totalOut - oldOut) : 0
        return (dIn / dt, dOut / dt, totalIn, totalOut)
    }

    private func sampleBattery() -> (percent: Double, acConnected: Bool, charging: Bool, minutesRemaining: Int) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return (100, true, false, -1)
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let currentCap = desc[kIOPSCurrentCapacityKey as String] as? Double ?? 100
            let maxCap = desc[kIOPSMaxCapacityKey as String] as? Double ?? 100
            let pct = maxCap > 0 ? (currentCap / maxCap) * 100.0 : 100.0
            let powerState = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            let isAC = (powerState == kIOPSACPowerValue)
            let isCharging = desc[kIOPSIsChargingKey as String] as? Bool ?? false
            let timeToEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int ?? -1
            let timeToFull = desc[kIOPSTimeToFullChargeKey as String] as? Int ?? -1
            let mins = isCharging ? timeToFull : timeToEmpty
            return (max(0, min(100, pct)), isAC, isCharging, mins)
        }

        return (100, true, false, -1)
    }

    private func sampleLocalIP() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254.") {
                        return ip
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return "127.0.0.1"
    }

    private func refreshTrashIfNeeded() {
        lock.lock()
        let now = Date()
        if now.timeIntervalSince(lastTrashScan) < 5.0 {
            lock.unlock()
            return
        }
        lastTrashScan = now
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            var count = 0
            var totalBytes: UInt64 = 0
            if let items = try? FileManager.default.contentsOfDirectory(
                at: trashURL,
                includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                count = items.count
                for item in items {
                    if let vals = try? item.resourceValues(forKeys: [.fileSizeKey]) {
                        totalBytes += UInt64(vals.fileSize ?? 0)
                    }
                }
            }
            self.lock.lock()
            self.cachedTrashCount = count
            self.cachedTrashBytes = totalBytes
            self.lock.unlock()
        }
    }
}
