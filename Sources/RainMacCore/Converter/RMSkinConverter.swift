import Foundation

public struct ConversionResult: Sendable {
    public var manifest: MacSkinManifest
    public var report: CompatibilityReport
    public var unpackedDirectory: URL
    public var macskinFileURL: URL
}

public struct RMSkinConverter {
    private let archive = MacSkinArchive()
    private let iniParser = INIParser()

    public init() {}

    public func convert(
        inputURL: URL,
        installRoot: URL,
        exportArchiveURL: URL? = nil
    ) throws -> ConversionResult {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("rainmac_stage_\(UUID().uuidString)")
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: inputURL.path, isDirectory: &isDir)
        guard exists else {
            throw MacSkinArchiveError.fileNotFound(inputURL.path)
        }

        let ext = inputURL.pathExtension.lowercased()

        if ext == "macskin" && !isDir.boolValue {
            let tempUnpack = stagingDir.appendingPathComponent("unpacked")
            try archive.extractZip(at: inputURL, to: tempUnpack)
            let manifest = try archive.loadManifest(from: tempUnpack)
            let report = archive.loadCompatibilityReport(from: tempUnpack) ?? CompatibilityReport(score: manifest.compatibilityScore)

            let targetDir = installRoot.appendingPathComponent(manifest.id)
            if fm.fileExists(atPath: targetDir.path) {
                try fm.removeItem(at: targetDir)
            }
            try fm.createDirectory(at: installRoot, withIntermediateDirectories: true)
            try fm.copyItem(at: tempUnpack, to: targetDir)

            let finalArchive = exportArchiveURL ?? targetDir.appendingPathComponent("\(sanitizeFilename(manifest.name)).macskin")
            if finalArchive.standardizedFileURL != inputURL.standardizedFileURL {
                try? fm.removeItem(at: finalArchive)
                try fm.copyItem(at: inputURL, to: finalArchive)
            }
            return ConversionResult(
                manifest: manifest,
                report: report,
                unpackedDirectory: targetDir,
                macskinFileURL: finalArchive
            )
        }

        let extractedRoot = stagingDir.appendingPathComponent("extracted")
        try fm.createDirectory(at: extractedRoot, withIntermediateDirectories: true)

        if isDir.boolValue {
            let dest = extractedRoot.appendingPathComponent("Skins").appendingPathComponent(inputURL.lastPathComponent)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: inputURL, to: dest)
        } else if ext == "ini" {
            let base = inputURL.deletingPathExtension().lastPathComponent
            let dest = extractedRoot.appendingPathComponent("Skins").appendingPathComponent(base).appendingPathComponent(inputURL.lastPathComponent)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: inputURL, to: dest)
        } else {

            try archive.extractZip(at: inputURL, to: extractedRoot)
        }

        let unwrappedRoot = unwrapSingleContainerDirectory(in: extractedRoot)

        let rmskinMeta = parseRMSkinMetadata(in: unwrappedRoot)
        let suiteName = rmskinMeta.name
            ?? findTopLevelSkinFolderName(in: unwrappedRoot)
            ?? inputURL.deletingPathExtension().lastPathComponent

        let packageId = "\(sanitizeFilename(suiteName).lowercased())-\(UUID().uuidString.prefix(8))"
        let buildDir = stagingDir.appendingPathComponent("macskin_build")
        let skinsOutDir = buildDir.appendingPathComponent("skins")
        let sourceOutDir = buildDir.appendingPathComponent("source")
        let resourcesOutDir = buildDir.appendingPathComponent("resources")

        try fm.createDirectory(at: skinsOutDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: sourceOutDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesOutDir, withIntermediateDirectories: true)

        let skinsSearchRoot = findCaseInsensitiveSubdir(named: "Skins", in: unwrappedRoot) ?? unwrappedRoot

        var resourcePaths: [String] = []
        var detectedDLLs: [String] = []
        var candidateINIs: [(url: URL, relativePath: String)] = []

        if let enumerator = fm.enumerator(
            at: skinsSearchRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            while let fileURL = enumerator.nextObject() as? URL {
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                      vals.isRegularFile == true else { continue }

                let rel = relativePath(of: fileURL, from: skinsSearchRoot)
                let fileExt = fileURL.pathExtension.lowercased()

                let resDest = resourcesOutDir.appendingPathComponent(rel)
                try fm.createDirectory(at: resDest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: resDest.path) {
                    try fm.removeItem(at: resDest)
                }
                try fm.copyItem(at: fileURL, to: resDest)
                resourcePaths.append(rel)

                if fileExt == "ini" {

                    if !rel.lowercased().contains("@resources/") {
                        candidateINIs.append((fileURL, rel))
                    }
                }
            }
        }

        if let pluginsDir = findCaseInsensitiveSubdir(named: "Plugins", in: unwrappedRoot),
           let enumerator = fm.enumerator(at: pluginsDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            while let fileURL = enumerator.nextObject() as? URL {
                if fileURL.pathExtension.lowercased() == "dll" {
                    detectedDLLs.append(fileURL.lastPathComponent)
                }
            }
        }

        var skinEntries: [MacSkinEntry] = []
        var compatibilityItems: [CompatibilityItem] = []
        var totalMeasures = 0
        var totalMeters = 0

        for dll in Set(detectedDLLs).sorted() {
            let lower = dll.lowercased()
            if isSupportedBuiltinPlugin(lower) {
                compatibilityItems.append(CompatibilityItem(
                    skinPath: "Plugins/\(dll)",
                    section: "Plugin",
                    severity: .mapped,
                    message: "Windows plugin \(dll) replaced with native macOS engine module.",
                    translation: nativePluginDescription(lower)
                ))
            } else {
                compatibilityItems.append(CompatibilityItem(
                    skinPath: "Plugins/\(dll)",
                    section: "Plugin",
                    severity: .warning,
                    message: "Bundled Windows DLL plugin '\(dll)' cannot execute natively on macOS.",
                    translation: "Fallback stub provided; skin will continue rendering other meters."
                ))
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        for candidate in candidateINIs.sorted(by: { $0.relativePath < $1.relativePath }) {
            let suiteRoot = findSuiteRoot(for: candidate.url, within: skinsSearchRoot)
            guard var doc = try? iniParser.parseSkin(
                at: candidate.url,
                suiteRootURL: suiteRoot,
                relativePath: candidate.relativePath
            ) else {
                continue
            }

            if doc.meters.isEmpty && doc.rainmeter.isEmpty {
                continue
            }

            let items = translateDocumentToMacOS(&doc)
            compatibilityItems.append(contentsOf: items)
            totalMeasures += doc.measures.count
            totalMeters += doc.meters.count

            let safeDocName = candidate.relativePath
                .replacingOccurrences(of: "/", with: "__")
                .replacingOccurrences(of: ".ini", with: "", options: .caseInsensitive)
                + ".json"
            let docRelPath = "skins/\(safeDocName)"
            let docURL = buildDir.appendingPathComponent(docRelPath)
            let docData = try encoder.encode(doc)
            try docData.write(to: docURL)

            let srcRelPath = "source/\(candidate.relativePath)"
            let srcURL = buildDir.appendingPathComponent(srcRelPath)
            try fm.createDirectory(at: srcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let text = try? INIParser.readTextFile(at: candidate.url) {
                try text.write(to: srcURL, atomically: true, encoding: .utf8)
            }

            skinEntries.append(MacSkinEntry(
                relativePath: candidate.relativePath,
                displayName: doc.name,
                configFolder: doc.configFolder,
                documentPath: docRelPath,
                sourceINIPath: srcRelPath,
                author: doc.metadata["author"] ?? rmskinMeta.author ?? "Unknown",
                information: doc.metadata["information"] ?? "",
                version: doc.metadata["version"] ?? rmskinMeta.version ?? "1.0"
            ))
        }

        guard !skinEntries.isEmpty else {
            throw MacSkinArchiveError.invalidMacSkin("No valid Rainmeter skin (.ini) widgets were found inside this package.")
        }

        let warningCount = compatibilityItems.filter { $0.severity == .warning }.count
        let unsupportedCount = compatibilityItems.filter { $0.severity == .unsupported }.count
        let penalty = warningCount * 6 + unsupportedCount * 15
        let score = max(25, min(100, 100 - penalty))

        let report = CompatibilityReport(
            score: score,
            totalMeasures: totalMeasures,
            totalMeters: totalMeters,
            items: compatibilityItems
        )

        var defaultLoads: [String] = []
        if let loadRaw = rmskinMeta.load, !loadRaw.isEmpty {
            let normalizedLoad = loadRaw.replacingOccurrences(of: "\\", with: "/").lowercased()
            if let matched = skinEntries.first(where: {
                $0.relativePath.lowercased() == normalizedLoad ||
                $0.relativePath.lowercased().hasSuffix(normalizedLoad)
            }) {
                defaultLoads.append(matched.relativePath)
            }
        }
        if defaultLoads.isEmpty, let first = skinEntries.first {
            defaultLoads.append(first.relativePath)
        }

        let manifest = MacSkinManifest(
            id: packageId,
            formatVersion: "1.0",
            name: suiteName,
            author: rmskinMeta.author ?? skinEntries.first?.author ?? "Unknown",
            version: rmskinMeta.version ?? skinEntries.first?.version ?? "1.0",
            description: rmskinMeta.information ?? "Converted from \(inputURL.lastPathComponent)",
            sourceFilename: inputURL.lastPathComponent,
            createdAt: Date(),
            skins: skinEntries,
            defaultLoadSkins: defaultLoads,
            resourcePaths: resourcePaths,
            compatibilityScore: score
        )

        try encoder.encode(manifest).write(to: buildDir.appendingPathComponent("manifest.json"))
        try encoder.encode(report).write(to: buildDir.appendingPathComponent("compatibility.json"))

        let installedDir = installRoot.appendingPathComponent(packageId)
        try fm.createDirectory(at: installRoot, withIntermediateDirectories: true)
        if fm.fileExists(atPath: installedDir.path) {
            try fm.removeItem(at: installedDir)
        }
        try fm.copyItem(at: buildDir, to: installedDir)

        let macskinURL = exportArchiveURL
            ?? installedDir.deletingLastPathComponent()
                .appendingPathComponent("Exports")
                .appendingPathComponent("\(sanitizeFilename(suiteName)).macskin")
        try archive.createZip(from: buildDir, to: macskinURL)

        return ConversionResult(
            manifest: manifest,
            report: report,
            unpackedDirectory: installedDir,
            macskinFileURL: macskinURL
        )
    }

    private func translateDocumentToMacOS(_ doc: inout SkinDocument) -> [CompatibilityItem] {
        var items: [CompatibilityItem] = []

        for (k, v) in doc.variables {
            var translated = v
            if translated.contains("\\") && !translated.contains("\\n") && !translated.contains("\\d") && !translated.contains("\\s") && !translated.contains("\\u") && !translated.contains("\\1") {
                translated = translated.replacingOccurrences(of: "\\", with: "/")
            }
            doc.variables[k] = translated
        }

        for i in doc.measures.indices {
            var measure = doc.measures[i]
            let measureType = (measure["measure"] ?? "").lowercased()

            if measureType == "freediskspace" {
                if let drive = measure["drive"] {
                    let cleanDrive = drive.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if cleanDrive.hasPrefix("C:") || cleanDrive == "C" {
                        measure["drive"] = "/"
                        items.append(CompatibilityItem(
                            skinPath: doc.relativePath,
                            section: measure.name,
                            severity: .mapped,
                            message: "Mapped Windows drive '\(drive)' to macOS root volume.",
                            translation: "Drive=/"
                        ))
                    } else if cleanDrive.count >= 2 && cleanDrive.dropFirst().hasPrefix(":") {
                        measure["drive"] = "/"
                        items.append(CompatibilityItem(
                            skinPath: doc.relativePath,
                            section: measure.name,
                            severity: .warning,
                            message: "Mapped secondary Windows drive '\(drive)' to macOS root volume '/'.",
                            translation: "Edit Drive=/Volumes/<YourDisk> in skin settings if targeting an external volume."
                        ))
                    }
                } else {
                    measure["drive"] = "/"
                }
            }

            if measureType == "plugin" {
                let rawPlugin = (measure["plugin"] ?? "").replacingOccurrences(of: ".dll", with: "", options: .caseInsensitive)
                let lowerPlugin = rawPlugin.lowercased()

                switch lowerPlugin {
                case "powerplugin", "power":
                    measure["plugin"] = "PowerPlugin"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=PowerPlugin to macOS IOKit Power Sources.",
                        translation: "Native Battery/AC Percent, Lifetime, and Charging Status."
                    ))
                case "sysinfo":
                    measure["plugin"] = "SysInfo"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=SysInfo to macOS Host & Network Information.",
                        translation: "Native OS version, hostname, IPv4, username, screen size."
                    ))
                case "nowplaying", "webnowplaying", "cad", "itunesplugin", "spotifyplugin":
                    measure["plugin"] = "NowPlaying"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=\(rawPlugin) to macOS Music/Spotify Media Bridge.",
                        translation: "Controls & reads track, artist, album, position, and play state."
                    ))
                case "recyclemanager":
                    measure["plugin"] = "RecycleManager"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=RecycleManager to macOS ~/.Trash.",
                        translation: "Live item count, byte size, and Empty Trash action."
                    ))
                case "webparser":
                    measure["measure"] = "WebParser"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Upgraded legacy Plugin=WebParser to native URLSession WebParser.",
                        translation: "Async HTTP/HTTPS fetching with RegExp capture groups."
                    ))
                case "actiontimer":
                    measure["plugin"] = "ActionTimer"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=ActionTimer to native Swift dispatch timer.",
                        translation: "Timed action sequences & animations."
                    ))
                case "process":
                    measure["plugin"] = "Process"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=Process to macOS running application monitor.",
                        translation: "Checks active macOS processes via NSWorkspace / pgrep."
                    ))
                case "audiolevel":
                    measure["plugin"] = "AudioLevel"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=AudioLevel to native Accelerate vDSP FFT audio spectrum engine.",
                        translation: "Live audio FFT when permitted + NowPlaying-reactive spectrum fallback."
                    ))
                case "frostedglass":
                    measure["plugin"] = "FrostedGlass"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=FrostedGlass to macOS NSVisualEffectView vibrancy blur.",
                        translation: "Native translucent glass blur behind desktop widget."
                    ))
                case "chameleon":
                    measure["plugin"] = "Chameleon"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=Chameleon to macOS wallpaper color extractor.",
                        translation: "Extracts live BG/FG palette from active macOS desktop wallpaper."
                    ))
                case "runcommand":
                    measure["plugin"] = "RunCommand"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .warning,
                        message: "Mapped Plugin=RunCommand to macOS zsh runner (Windows PowerShell/cmd commands skipped).",
                        translation: "Executes cross-platform commands asynchronously."
                    ))
                case "usagemonitor":
                    measure["plugin"] = "UsageMonitor"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=UsageMonitor to native macOS CPU/GPU/RAM/Disk monitor.",
                        translation: "Live Mach & IOKit hardware utilization."
                    ))
                case "msiafterburner":
                    measure["plugin"] = "MSIAfterburner"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=MSIAfterburner to macOS IOAccelerator GPU telemetry.",
                        translation: "Live Apple Silicon / Metal GPU utilization %."
                    ))
                case "win7audioplugin", "win7audio":
                    measure["plugin"] = "Win7AudioPlugin"
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=Win7AudioPlugin to macOS CoreAudio system volume.",
                        translation: "Live system volume read & ChangeVolume +/- control."
                    ))
                case "fileview", "folderinfo", "pingplugin", "wifistatus", "inputtext":
                    items.append(CompatibilityItem(
                        skinPath: doc.relativePath,
                        section: measure.name,
                        severity: .mapped,
                        message: "Mapped Plugin=\(rawPlugin) to native macOS handler.",
                        translation: "Supported natively in RainMac."
                    ))
                default:

                    if rawPlugin.contains("#") {
                        items.append(CompatibilityItem(
                            skinPath: doc.relativePath,
                            section: measure.name,
                            severity: .mapped,
                            message: "Dynamic plugin reference '\(rawPlugin)' resolved at runtime.",
                            translation: "Evaluated dynamically via Variables."
                        ))
                    } else {
                        items.append(CompatibilityItem(
                            skinPath: doc.relativePath,
                            section: measure.name,
                            severity: .unsupported,
                            message: "Third-party Windows DLL plugin '\(rawPlugin)' is not natively available on macOS.",
                            translation: "Measure returns fallback value 0 / empty string without crashing the widget."
                        ))
                    }
                }
            }

            if measureType == "registry" {
                items.append(CompatibilityItem(
                    skinPath: doc.relativePath,
                    section: measure.name,
                    severity: .unsupported,
                    message: "Windows Registry measure has no macOS equivalent.",
                    translation: "Returns default empty value."
                ))
            }

            if measureType == "script" {
                items.append(CompatibilityItem(
                    skinPath: doc.relativePath,
                    section: measure.name,
                    severity: .mapped,
                    message: "Mapped Lua Script measure (\(measure["scriptfile"] ?? "script.lua")) to embedded Lua 5.1 runtime.",
                    translation: "Executes Initialize(), Update(), SKIN:Bang, GetVariable, GetMeasure, and GetMeter natively."
                ))
            }

            translateActions(in: &measure, skinPath: doc.relativePath, items: &items)
            doc.measures[i] = measure
        }

        for i in doc.meters.indices {
            var meter = doc.meters[i]

            for pathKey in ["imagename", "barimage", "maskimagename", "bitmapimage", "imagepath"] {
                if let val = meter[pathKey], val.contains("\\") {
                    meter[pathKey] = val.replacingOccurrences(of: "\\", with: "/")
                }
            }

            if let fontFace = meter["fontface"], let mapped = mapWindowsFontName(fontFace) {

                meter["rainmac_fallbackfont"] = mapped
            }

            translateActions(in: &meter, skinPath: doc.relativePath, items: &items)
            doc.meters[i] = meter
        }

        return items
    }

    private func translateActions(in section: inout SkinSection, skinPath: String, items: inout [CompatibilityItem]) {
        let actionKeys = [
            "leftmouseupaction", "leftmousedownaction", "leftmousedoubleclickaction",
            "rightmouseupaction", "rightmousedownaction", "middlemouseupaction",
            "mouseoveraction", "mouseleaveaction", "mousescrollupaction", "mousescrolldownaction",
            "iftrueaction", "iffalseaction", "ifaboveaction", "ifbelowaction", "ifequalaction",
            "ifmatchaction", "ifnotmatchaction", "finishaction"
        ]
        let appMap: [(String, String)] = [
            ("explorer.exe", "open -a Finder"),
            ("explorer", "open -a Finder"),
            ("calc.exe", "open -a Calculator"),
            ("notepad.exe", "open -a TextEdit"),
            ("taskmgr.exe", "open -a 'Activity Monitor'"),
            ("cmd.exe", "open -a Terminal"),
            ("powershell.exe", "open -a Terminal"),
            ("control.exe", "open -a 'System Settings'"),
            ("ms-settings:", "open 'x-apple.systempreferences:'")
        ]

        for key in actionKeys {
            guard var action = section[key], !action.isEmpty else { continue }
            var changed = false
            for (winCmd, macCmd) in appMap {
                if action.lowercased().contains(winCmd) {
                    action = action.replacingOccurrences(of: winCmd, with: macCmd, options: .caseInsensitive)
                    changed = true
                }
            }
            if changed {
                section[key] = action
                items.append(CompatibilityItem(
                    skinPath: skinPath,
                    section: section.name,
                    severity: .mapped,
                    message: "Translated Windows app command in \(key) to macOS equivalent.",
                    translation: action
                ))
            }
        }
    }

    private func mapWindowsFontName(_ font: String) -> String? {
        let clean = font.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch clean {
        case "segoe ui": return "SF Pro Text"
        case "segoe ui light": return "Helvetica Neue Light"
        case "segoe ui semibold": return "Helvetica Neue Medium"
        case "segoe ui bold": return "Helvetica Neue Bold"
        case "consolas": return "Menlo"
        case "calibri": return "Helvetica Neue"
        case "cambria": return "Georgia"
        case "tahoma": return "Lucida Grande"
        case "century gothic": return "Futura"
        default: return nil
        }
    }

    private func isSupportedBuiltinPlugin(_ lowerDLL: String) -> Bool {
        let supported = [
            "powerplugin.dll", "sysinfo.dll", "nowplaying.dll", "webnowplaying.dll",
            "recyclemanager.dll", "webparser.dll", "actiontimer.dll", "process.dll",
            "audiolevel.dll", "inputtext.dll", "pingplugin.dll", "wifistatus.dll",
            "usagemonitor.dll", "msiafterburner.dll", "win7audioplugin.dll",
            "frostedglass.dll", "chameleon.dll", "fileview.dll", "runcommand.dll"
        ]
        return supported.contains(lowerDLL)
    }

    private func nativePluginDescription(_ lowerDLL: String) -> String {
        switch lowerDLL {
        case "powerplugin.dll": return "macOS IOKit Battery & Power Adapter monitor"
        case "sysinfo.dll": return "macOS System/Host/Network Info provider"
        case "nowplaying.dll", "webnowplaying.dll": return "macOS Apple Music / Spotify NowPlaying bridge"
        case "recyclemanager.dll": return "macOS ~/.Trash monitor & cleaner"
        case "webparser.dll": return "Native URLSession HTTP + RegExp parser"
        case "actiontimer.dll": return "Native Swift ActionTimer"
        case "process.dll": return "macOS Running Process monitor"
        case "usagemonitor.dll": return "Native macOS CPU/GPU/RAM/Disk UsageMonitor"
        case "msiafterburner.dll": return "Native macOS IOAccelerator GPU telemetry"
        case "win7audioplugin.dll": return "Native macOS CoreAudio system volume control"
        case "inputtext.dll": return "Native macOS interactive InputText prompt"
        default: return "Native RainMac built-in module"
        }
    }

    private func unwrapSingleContainerDirectory(in rootDir: URL) -> URL {
        var current = rootDir
        for _ in 0..<4 {
            if findCaseInsensitiveSubdir(named: "Skins", in: current) != nil {
                return current
            }
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { break }
            let realChildren = children.filter { $0.lastPathComponent != "__MACOSX" }
            if realChildren.count == 1,
               let only = realChildren.first,
               ((try? only.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) {
                current = only
            } else {
                break
            }
        }
        return current
    }

    private struct RMSkinMeta {
        var name: String?
        var author: String?
        var version: String?
        var load: String?
        var information: String?
    }

    private func parseRMSkinMetadata(in rootDir: URL) -> RMSkinMeta {
        guard let items = try? FileManager.default.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil),
              let rmskinINI = items.first(where: { $0.lastPathComponent.lowercased() == "rmskin.ini" }),
              let text = try? INIParser.readTextFile(at: rmskinINI) else {
            return RMSkinMeta()
        }
        let sections = iniParser.parseRawSections(from: text)
        guard let sec = sections.first(where: { $0.name.lowercased() == "rmskin" }) else {
            return RMSkinMeta()
        }
        return RMSkinMeta(
            name: sec["name"],
            author: sec["author"],
            version: sec["version"],
            load: sec["load"],
            information: sec["information"]
        )
    }

    private func findTopLevelSkinFolderName(in extractedRoot: URL) -> String? {
        let skinsDir = findCaseInsensitiveSubdir(named: "Skins", in: extractedRoot) ?? extractedRoot
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: skinsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return children.first(where: {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        })?.lastPathComponent
    }

    private func findCaseInsensitiveSubdir(named name: String, in dir: URL) -> URL? {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return children.first {
            $0.lastPathComponent.lowercased() == name.lowercased() &&
            ((try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
        }
    }

    private func findSuiteRoot(for fileURL: URL, within skinsRoot: URL) -> URL {
        let rel = relativePath(of: fileURL, from: skinsRoot)
        if let firstComp = rel.split(separator: "/").first {
            let candidate = skinsRoot.appendingPathComponent(String(firstComp))
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                return candidate
            }
        }
        return skinsRoot
    }

    private func relativePath(of fileURL: URL, from rootURL: URL) -> String {
        let filePath = fileURL.standardizedFileURL.path
        let rootPath = rootURL.standardizedFileURL.path
        if filePath.hasPrefix(rootPath) {
            var rel = String(filePath.dropFirst(rootPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            return rel
        }
        return fileURL.lastPathComponent
    }

    private func sanitizeFilename(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filtered = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(filtered).trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? "ConvertedSkin" : str.replacingOccurrences(of: " ", with: "_")
    }
}
