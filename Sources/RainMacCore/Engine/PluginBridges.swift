import Accelerate
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

public final class AudioSpectrumEngine {
    public static let shared = AudioSpectrumEngine()

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var isCapturing = false
    private var captureAttempted = false
    private var latestBands: [Double] = Array(repeating: 0, count: 64)
    private var smoothedBands: [Double] = Array(repeating: 0, count: 64)
    private var latestRMS: Double = 0
    private var phase: Double = 0

    private init() {}

    public func ensureStarted() {
        lock.lock()
        let already = captureAttempted
        captureAttempted = true
        lock.unlock()
        guard !already else { return }

        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            startLiveAudioTap()
        }
    }

    private func startLiveAudioTap() {
        let eng = AVAudioEngine()
        let input = eng.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.channelCount > 0 && fmt.sampleRate > 0 else { return }

        let fftSize = 1024
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return }

        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fftSize), format: fmt) { [weak self] buffer, _ in
            guard let self = self, let chData = buffer.floatChannelData?[0] else { return }
            let count = min(fftSize, Int(buffer.frameLength))
            guard count >= 64 else { return }

            var samples = [Float](repeating: 0, count: fftSize)
            for i in 0..<count { samples[i] = chData[i] }

            var rmsVal: Float = 0
            vDSP_rmsqv(samples, 1, &rmsVal, vDSP_Length(count))

            var window = [Float](repeating: 0, count: fftSize)
            vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
            vDSP_vmul(samples, 1, window, 1, &samples, 1, vDSP_Length(fftSize))

            let halfN = fftSize / 2
            var realp = [Float](repeating: 0, count: halfN)
            var imagp = [Float](repeating: 0, count: halfN)
            var mags = [Float](repeating: 0, count: halfN)

            realp.withUnsafeMutableBufferPointer { rPtr in
                imagp.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    samples.withUnsafeBytes { rawBuf in
                        let typed = rawBuf.bindMemory(to: DSPComplex.self)
                        vDSP_ctoz(typed.baseAddress!, 2, &split, 1, vDSP_Length(halfN))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(halfN))
                }
            }

            var bands = [Double](repeating: 0, count: 64)
            for b in 0..<64 {
                let lo = Int(pow(Double(halfN), Double(b) / 64.0))
                let hi = max(lo + 1, Int(pow(Double(halfN), Double(b + 1) / 64.0)))
                var sum: Float = 0
                for k in lo..<min(hi, halfN) { sum += sqrt(max(0, mags[k])) }
                let avg = Double(sum) / Double(max(1, hi - lo))
                let db = 20.0 * log10(max(1e-5, avg / Double(fftSize) * 40.0))
                bands[b] = max(0, min(1, (db + 55.0) / 55.0))
            }

            self.lock.lock()
            self.latestRMS = min(1.0, Double(rmsVal) * 4.0)
            self.latestBands = bands
            self.isCapturing = true
            self.lock.unlock()
        }

        do {
            try eng.start()
            lock.lock()
            self.engine = eng
            lock.unlock()
        } catch {

        }
    }

    public func sample(type: String, bandIndex: Int, totalBands: Int, sensitivity: Double = 35) -> Double {
        ensureStarted()
        lock.lock()
        let live = isCapturing
        let rms = latestRMS
        let rawBands = latestBands
        phase += 0.045
        let currentPhase = phase
        lock.unlock()

        let lower = type.lowercased()
        if live {
            if lower == "rms" || lower == "peak" {
                return rms
            }
            let clampedTotal = max(1, totalBands)
            let mappedIdx = min(63, max(0, Int((Double(bandIndex) / Double(clampedTotal)) * 64.0)))
            let target = rawBands[mappedIdx]
            lock.lock()
            let prev = smoothedBands[mappedIdx]
            let smoothed = target > prev ? (prev * 0.4 + target * 0.6) : (prev * 0.72 + target * 0.28)
            smoothedBands[mappedIdx] = smoothed
            lock.unlock()
            return smoothed
        }

        let np = SystemMetricsCollector.shared.currentNowPlaying()
        let boost = (np.state == 1) ? 0.88 : 0.14
        let normIdx = Double(bandIndex) / Double(max(1, totalBands))
        let bassEnvelope = 1.0 - normIdx * 0.45
        let wave = 0.5 + 0.5 * sin(currentPhase * 2.1 + Double(bandIndex) * 0.48) * cos(currentPhase * 0.85 - Double(bandIndex) * 0.22)
        if lower == "rms" || lower == "peak" {
            return max(0.02, min(1.0, (0.35 + 0.45 * abs(sin(currentPhase))) * boost))
        }
        return max(0.02, min(1.0, wave * bassEnvelope * boost))
    }
}

public final class FileViewStore {
    public struct FileItem {
        public var name: String
        public var fullPath: String
        public var size: UInt64
        public var modifiedDate: Date
        public var isDirectory: Bool
    }

    public struct DirectoryState {
        public var path: String
        public var items: [FileItem] = []
        public var fileCount: Int = 0
        public var folderCount: Int = 0
        public var pageOffset: Int = 0
        public var lastScan: Date = .distantPast
    }

    private let lock = NSLock()
    private var states: [String: DirectoryState] = [:]

    public init() {}

    public func state(
        for key: String,
        path: String,
        showFile: Bool,
        showFolder: Bool,
        showHidden: Bool,
        sortType: String,
        ascending: Bool
    ) -> DirectoryState {
        let resolvedPath = normalizeMacPath(path)
        lock.lock()
        let existing = states[key]
        let needsScan = existing == nil || existing!.path != resolvedPath || Date().timeIntervalSince(existing!.lastScan) > 5.0
        lock.unlock()

        if !needsScan, let existing = existing {
            return existing
        }

        let scanned = scan(
            path: resolvedPath,
            showFile: showFile,
            showFolder: showFolder,
            showHidden: showHidden,
            sortType: sortType,
            ascending: ascending,
            keepOffset: existing?.path == resolvedPath ? (existing?.pageOffset ?? 0) : 0
        )

        lock.lock()
        states[key] = scanned
        lock.unlock()
        return scanned
    }

    public func command(key: String, command: String, pageSize: Int = 5) {
        lock.lock()
        defer { lock.unlock() }
        guard var st = states[key] else { return }
        let lower = command.lowercased().trimmingCharacters(in: .whitespaces)
        if lower == "nextpage" || lower == "pagedown" {
            st.pageOffset = min(max(0, st.items.count - 1), st.pageOffset + max(1, pageSize))
        } else if lower == "previouspage" || lower == "pageup" {
            st.pageOffset = max(0, st.pageOffset - max(1, pageSize))
        } else if lower == "update" {
            st.lastScan = .distantPast
        } else if lower == "previousfolder" {
            st.path = (st.path as NSString).deletingLastPathComponent
            st.pageOffset = 0
            st.lastScan = .distantPast
        }
        states[key] = st
    }

    private func scan(
        path: String,
        showFile: Bool,
        showFolder: Bool,
        showHidden: Bool,
        sortType: String,
        ascending: Bool,
        keepOffset: Int
    ) -> DirectoryState {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { opts.insert(.skipsHiddenFiles) }

        var items: [FileItem] = []
        var fileCount = 0
        var folderCount = 0

        if let urls = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: opts
        ) {
            for u in urls {
                let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                let isDir = vals?.isDirectory ?? false
                if isDir { folderCount += 1 } else { fileCount += 1 }
                if isDir && !showFolder { continue }
                if !isDir && !showFile { continue }
                items.append(FileItem(
                    name: u.lastPathComponent,
                    fullPath: u.path,
                    size: UInt64(vals?.fileSize ?? 0),
                    modifiedDate: vals?.contentModificationDate ?? .distantPast,
                    isDirectory: isDir
                ))
            }
        }

        switch sortType.lowercased() {
        case "size":
            items.sort { ascending ? $0.size < $1.size : $0.size > $1.size }
        case "date":
            items.sort { ascending ? $0.modifiedDate < $1.modifiedDate : $0.modifiedDate > $1.modifiedDate }
        default:
            items.sort {
                let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
                return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
        }

        return DirectoryState(
            path: path,
            items: items,
            fileCount: fileCount,
            folderCount: folderCount,
            pageOffset: keepOffset,
            lastScan: Date()
        )
    }

    private func normalizeMacPath(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned.uppercased().hasPrefix("C:") {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        return (cleaned as NSString).expandingTildeInPath
    }
}

public final class ChameleonExtractor {
    public static let shared = ChameleonExtractor()

    private let lock = NSLock()
    private var cache: [String: (bg1: RMColor, bg2: RMColor, fg1: RMColor, fg2: RMColor)] = [:]

    private init() {}

    public func color(forImagePath path: String?, type: String, format: String) -> String {
        let key = path ?? "__desktop__"
        lock.lock()
        let cached = cache[key]
        lock.unlock()

        let palette: (bg1: RMColor, bg2: RMColor, fg1: RMColor, fg2: RMColor)
        if let c = cached {
            palette = c
        } else {
            let computed = extractPalette(fromPath: path)
            lock.lock()
            cache[key] = computed
            lock.unlock()
            palette = computed
        }

        let lower = type.lowercased()
        let chosen: RMColor
        if lower.contains("bg2") || lower.contains("dark") { chosen = palette.bg2 }
        else if lower.contains("bg") { chosen = palette.bg1 }
        else if lower.contains("fg2") || lower.contains("light") { chosen = palette.fg2 }
        else { chosen = palette.fg1 }

        let r = Int((chosen.r * 255).rounded())
        let g = Int((chosen.g * 255).rounded())
        let b = Int((chosen.b * 255).rounded())
        if format.lowercased() == "hex" {
            return String(format: "%02X%02X%02X", r, g, b)
        }
        return "\(r),\(g),\(b)"
    }

    private func extractPalette(fromPath path: String?) -> (RMColor, RMColor, RMColor, RMColor) {
        let defaultPalette = (
            RMColor(r: 0.08, g: 0.12, b: 0.20, a: 1),
            RMColor(r: 0.14, g: 0.19, b: 0.30, a: 1),
            RMColor(r: 0.94, g: 0.97, b: 1.00, a: 1),
            RMColor(r: 0.37, g: 0.92, b: 0.83, a: 1)
        )
        guard let path = path, !path.isEmpty,
              let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return defaultPalette
        }

        let w = 16, h = 16
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return defaultPalette
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var rSum: Double = 0, gSum: Double = 0, bSum: Double = 0
        var maxSatColor = RMColor(r: 0.37, g: 0.92, b: 0.83, a: 1)
        var bestSat: Double = -1

        for idx in 0..<(w * h) {
            let r = Double(pixels[idx * 4]) / 255.0
            let g = Double(pixels[idx * 4 + 1]) / 255.0
            let b = Double(pixels[idx * 4 + 2]) / 255.0
            rSum += r; gSum += g; bSum += b
            let hi = max(r, max(g, b))
            let lo = min(r, min(g, b))
            let sat = hi > 0 ? (hi - lo) / hi : 0
            if sat > bestSat && hi > 0.25 {
                bestSat = sat
                maxSatColor = RMColor(r: r, g: g, b: b, a: 1)
            }
        }
        let count = Double(w * h)
        let bg1 = RMColor(r: rSum / count, g: gSum / count, b: bSum / count, a: 1)
        let bg2 = RMColor(r: bg1.r * 0.65, g: bg1.g * 0.65, b: bg1.b * 0.65, a: 1)
        let lum = 0.299 * bg1.r + 0.587 * bg1.g + 0.114 * bg1.b
        let fg1 = lum > 0.55 ? RMColor(r: 0.1, g: 0.12, b: 0.16, a: 1) : RMColor(r: 0.96, g: 0.98, b: 1.0, a: 1)
        return (bg1, bg2, fg1, maxSatColor)
    }
}

public final class RunCommandStore {
    private let lock = NSLock()
    private var outputs: [String: String] = [:]
    private var pendingFinish: Set<String> = []
    private var running: Set<String> = []

    public init() {}

    public func output(for key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return outputs[key] ?? ""
    }

    public func consumeFinish(for key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingFinish.remove(key) != nil
    }

    public func run(key: String, program: String, parameter: String, onComplete: @escaping () -> Void) {
        lock.lock()
        if running.contains(key) {
            lock.unlock()
            return
        }
        running.insert(key)
        lock.unlock()

        let lowerProg = program.lowercased()
        if lowerProg.contains("powershell") || lowerProg.contains("cmd.exe") || lowerProg.contains("wmic") {
            lock.lock()
            running.remove(key)
            lock.unlock()
            return
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            let cmd = parameter.isEmpty ? program : "\(program) \(parameter)"
            proc.arguments = ["-c", cmd]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            var outStr = ""
            do {
                try proc.run()
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                outStr = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                outStr = ""
            }
            self.lock.lock()
            self.outputs[key] = outStr
            self.pendingFinish.insert(key)
            self.running.remove(key)
            self.lock.unlock()
            onComplete()
        }
    }
}
