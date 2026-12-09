import AppKit
import Foundation
import RainMacCore

public struct InstalledPackage: Identifiable, Sendable {
    public var id: String { manifest.id }
    public var manifest: MacSkinManifest
    public var report: CompatibilityReport
    public var directoryURL: URL
    public var exportedArchiveURL: URL?
}

private struct PersistedAppState: Codable {
    var activeWidgets: [ActiveWidgetConfig]
}

@MainActor
public final class WorkspaceStore: ObservableObject, SkinWindowControllerDelegate {
    public static let shared = WorkspaceStore()

    @Published public private(set) var packages: [InstalledPackage] = []
    @Published public private(set) var activeWidgets: [String: ActiveWidgetConfig] = [:]
    @Published public var selectedPackageId: String?
    @Published public var selectedSkinPath: String?
    @Published public var statusMessage: String = "Drop a .rmskin or .macskin file anywhere to convert and run widgets."
    @Published public var lastError: String?

    public let appSupportRoot: URL
    public let packagesRoot: URL
    public let exportsRoot: URL
    private let stateFileURL: URL

    private let converter = RMSkinConverter()
    private let archive = MacSkinArchive()
    private let iniParser = INIParser()
    private var controllers: [String: SkinWindowController] = [:]

    public var onRequestShowManager: (() -> Void)?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let legacyRoot = appSupport.appendingPathComponent("RainMac")
        let macrainRoot = appSupport.appendingPathComponent("Macrain")

        if !FileManager.default.fileExists(atPath: macrainRoot.path),
           FileManager.default.fileExists(atPath: legacyRoot.path) {
            try? FileManager.default.copyItem(at: legacyRoot, to: macrainRoot)
        }

        self.appSupportRoot = macrainRoot
        self.packagesRoot = appSupportRoot.appendingPathComponent("Packages")
        self.exportsRoot = appSupportRoot.appendingPathComponent("Exports")
        self.stateFileURL = appSupportRoot.appendingPathComponent("state.json")

        try? FileManager.default.createDirectory(at: packagesRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: exportsRoot, withIntermediateDirectories: true)

        reloadInstalledPackages()
        restoreActiveWidgets()
    }

    public func reloadInstalledPackages() {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: packagesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            packages = []
            return
        }

        var loaded: [InstalledPackage] = []
        for dir in dirs {
            if let manifest = try? archive.loadManifest(from: dir) {
                let report = archive.loadCompatibilityReport(from: dir) ?? CompatibilityReport(score: manifest.compatibilityScore)
                let candidateArchive = exportsRoot.appendingPathComponent("\(sanitize(manifest.name)).macskin")
                let existingArchive = fm.fileExists(atPath: candidateArchive.path) ? candidateArchive : nil
                loaded.append(InstalledPackage(
                    manifest: manifest,
                    report: report,
                    directoryURL: dir,
                    exportedArchiveURL: existingArchive
                ))
            }
        }
        packages = loaded.sorted { $0.manifest.createdAt > $1.manifest.createdAt }

        if selectedPackageId == nil, let first = packages.first {
            selectedPackageId = first.id
            selectedSkinPath = first.manifest.skins.first?.relativePath
        }
    }

    public func importFile(at url: URL, autoLoadDefault: Bool = true) {
        lastError = nil
        do {
            let suggestedExport = exportsRoot.appendingPathComponent(
                "\(sanitize(url.deletingPathExtension().lastPathComponent)).macskin"
            )
            let result = try converter.convert(
                inputURL: url,
                installRoot: packagesRoot,
                exportArchiveURL: suggestedExport
            )
            reloadInstalledPackages()
            selectedPackageId = result.manifest.id
            selectedSkinPath = result.manifest.defaultLoadSkins.first ?? result.manifest.skins.first?.relativePath
            statusMessage = "Converted '\(result.manifest.name)' → \(result.macskinFileURL.lastPathComponent) (\(result.manifest.skins.count) widgets, \(result.report.score)% compatibility)."

            if autoLoadDefault {
                for skinRel in result.manifest.defaultLoadSkins {
                    loadWidget(packageId: result.manifest.id, skinRelativePath: skinRel)
                }
            }
        } catch {
            lastError = error.localizedDescription
            statusMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    public func generateAndImportSampleSuite() {
        lastError = nil
        do {
            let sampleRMSkinURL = appSupportRoot.appendingPathComponent("AuroraGlassSuite.rmskin")
            let generator = SampleRMSkinGenerator()
            _ = try generator.generateSampleRMSkin(to: sampleRMSkinURL)

            let exportURL = exportsRoot.appendingPathComponent("Aurora_Glass_Suite.macskin")
            let result = try converter.convert(
                inputURL: sampleRMSkinURL,
                installRoot: packagesRoot,
                exportArchiveURL: exportURL
            )
            reloadInstalledPackages()
            selectedPackageId = result.manifest.id
            selectedSkinPath = result.manifest.skins.first?.relativePath

            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let rightX = Double(visible.maxX - 336)
            var currentY = Double(visible.maxY - 150)

            for entry in result.manifest.skins {
                let cfg = ActiveWidgetConfig(
                    packageId: result.manifest.id,
                    skinRelativePath: entry.relativePath,
                    x: rightX,
                    y: max(Double(visible.minY + 40), currentY),
                    zPosition: .bottom,
                    draggable: true,
                    clickThrough: false,
                    snapToEdges: true,
                    keepOnScreen: true,
                    opacity: 0.98,
                    scale: 1.0
                )
                loadWidget(with: cfg)
                currentY -= 165
            }

            statusMessage = "Generated AuroraGlassSuite.rmskin → converted to Aurora_Glass_Suite.macskin and loaded \(result.manifest.skins.count) live widgets!"
        } catch {
            lastError = error.localizedDescription
            statusMessage = "Failed to create sample suite: \(error.localizedDescription)"
        }
    }

    public func exportMacSkin(packageId: String, to destinationURL: URL) throws {
        guard let pkg = packages.first(where: { $0.id == packageId }) else {
            throw MacSkinArchiveError.fileNotFound("Package not found")
        }
        try archive.createZip(from: pkg.directoryURL, to: destinationURL)
        statusMessage = "Exported portable package to \(destinationURL.lastPathComponent)"
    }

    public func deletePackage(packageId: String) {

        let toUnload = activeWidgets.values.filter { $0.packageId == packageId }.map(\.id)
        for id in toUnload {
            unloadWidget(widgetId: id)
        }
        if let pkg = packages.first(where: { $0.id == packageId }) {
            try? FileManager.default.removeItem(at: pkg.directoryURL)
        }
        if selectedPackageId == packageId {
            selectedPackageId = nil
            selectedSkinPath = nil
        }
        reloadInstalledPackages()
        statusMessage = "Removed package."
    }

    public func isWidgetLoaded(packageId: String, skinRelativePath: String) -> Bool {
        activeWidgets["\(packageId)::\(skinRelativePath)"] != nil
    }

    public func widgetConfig(packageId: String, skinRelativePath: String) -> ActiveWidgetConfig? {
        activeWidgets["\(packageId)::\(skinRelativePath)"]
    }

    public func loadWidget(packageId: String, skinRelativePath: String) {
        let widgetId = "\(packageId)::\(skinRelativePath)"
        if let existing = activeWidgets[widgetId] {
            loadWidget(with: existing)
            return
        }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let offset = Double(activeWidgets.count * 28)
        let cfg = ActiveWidgetConfig(
            packageId: packageId,
            skinRelativePath: skinRelativePath,
            x: Double(visible.maxX - 360) - offset,
            y: Double(visible.maxY - 220) - offset
        )
        loadWidget(with: cfg)
    }

    public func loadWidget(with config: ActiveWidgetConfig) {
        guard let pkg = packages.first(where: { $0.id == config.packageId }),
              let entry = pkg.manifest.skins.first(where: { $0.relativePath == config.skinRelativePath }) else {
            return
        }
        do {
            let doc = try archive.loadSkinDocument(from: pkg.directoryURL, entry: entry)

            if let old = controllers[config.id] {
                old.stop()
                controllers.removeValue(forKey: config.id)
            }
            let controller = SkinWindowController(
                config: config,
                document: doc,
                packageDirectory: pkg.directoryURL
            )
            controller.delegate = self
            controllers[config.id] = controller
            activeWidgets[config.id] = config
            controller.start()
            saveState()
        } catch {
            lastError = "Failed to load widget '\(entry.displayName)': \(error.localizedDescription)"
        }
    }

    public func unloadWidget(widgetId: String) {
        if let ctrl = controllers.removeValue(forKey: widgetId) {
            ctrl.stop()
        }
        activeWidgets.removeValue(forKey: widgetId)
        saveState()
    }

    public func unloadAllWidgets() {
        for (_, ctrl) in controllers {
            ctrl.stop()
        }
        controllers.removeAll()
        activeWidgets.removeAll()
        saveState()
        statusMessage = "Unloaded all active widgets."
    }

    public func refreshAllWidgets() {
        for (_, ctrl) in controllers {
            ctrl.runtime.startInitialTick()
        }
        statusMessage = "Refreshed \(controllers.count) active widget(s)."
    }

    public func updateWidgetConfig(_ updated: ActiveWidgetConfig) {
        activeWidgets[updated.id] = updated
        controllers[updated.id]?.applyConfig(updated)
        saveState()
    }

    public func loadSourceINI(packageId: String, skinRelativePath: String) -> String {
        guard let pkg = packages.first(where: { $0.id == packageId }),
              let entry = pkg.manifest.skins.first(where: { $0.relativePath == skinRelativePath }) else {
            return ""
        }
        let url = pkg.directoryURL.appendingPathComponent(entry.sourceINIPath)
        return (try? INIParser.readTextFile(at: url)) ?? ""
    }

    public func saveEditedINI(packageId: String, skinRelativePath: String, content: String) {
        guard let pkg = packages.first(where: { $0.id == packageId }),
              let entry = pkg.manifest.skins.first(where: { $0.relativePath == skinRelativePath }) else {
            return
        }
        do {
            let srcURL = pkg.directoryURL.appendingPathComponent(entry.sourceINIPath)
            try content.write(to: srcURL, atomically: true, encoding: .utf8)

            let resFileURL = pkg.directoryURL.appendingPathComponent("resources").appendingPathComponent(entry.relativePath)
            let suiteRoot = pkg.directoryURL.appendingPathComponent("resources")
            try? content.write(to: resFileURL, atomically: true, encoding: .utf8)

            let parsedDoc = iniParser.parseSkin(
                content: content,
                skinFileURL: resFileURL,
                suiteRootURL: suiteRoot,
                relativePath: entry.relativePath
            )
            try archive.saveSkinDocument(parsedDoc, in: pkg.directoryURL, entry: entry)

            if let exportURL = pkg.exportedArchiveURL {
                try? archive.createZip(from: pkg.directoryURL, to: exportURL)
            }

            let wid = "\(packageId)::\(skinRelativePath)"
            if let cfg = activeWidgets[wid] {
                loadWidget(with: cfg)
            }
            statusMessage = "Saved & hot-reloaded '\(entry.displayName)'."
        } catch {
            lastError = "Failed to save INI: \(error.localizedDescription)"
        }
    }

    private func saveState() {
        let state = PersistedAppState(activeWidgets: Array(activeWidgets.values))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(state) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    private func restoreActiveWidgets() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let state = try? JSONDecoder().decode(PersistedAppState.self, from: data) else {
            return
        }
        for cfg in state.activeWidgets {
            loadWidget(with: cfg)
        }
    }

    nonisolated public func skinWindowDidUpdateConfig(_ config: ActiveWidgetConfig) {
        Task { @MainActor in
            self.activeWidgets[config.id] = config
            self.saveState()
        }
    }

    nonisolated public func skinWindowDidRequestUnload(widgetId: String) {
        Task { @MainActor in
            self.unloadWidget(widgetId: widgetId)
        }
    }

    nonisolated public func skinWindowDidRequestOpenManager(packageId: String, skinPath: String) {
        Task { @MainActor in
            self.selectedPackageId = packageId
            self.selectedSkinPath = skinPath
            self.onRequestShowManager?()
        }
    }

    nonisolated public func skinWindowDidRequestActivate(packageId: String, relativePath: String) {
        Task { @MainActor in
            if let pkg = self.packages.first(where: { $0.id == packageId }),
               let match = pkg.manifest.skins.first(where: {
                   $0.relativePath.lowercased().contains(relativePath.replacingOccurrences(of: "\\", with: "/").lowercased())
               }) {
                self.loadWidget(packageId: packageId, skinRelativePath: match.relativePath)
            }
        }
    }

    nonisolated public func skinWindowDidRequestToggle(packageId: String, relativePath: String) {
        Task { @MainActor in
            let normalized = relativePath.replacingOccurrences(of: "\\", with: "/").lowercased()
            if let pkg = self.packages.first(where: { $0.id == packageId }),
               let match = pkg.manifest.skins.first(where: {
                   $0.relativePath.lowercased() == normalized ||
                   $0.relativePath.lowercased().hasSuffix(normalized) ||
                   $0.relativePath.lowercased().contains(normalized)
               }) {
                let wid = "\(packageId)::\(match.relativePath)"
                if self.activeWidgets[wid] != nil {
                    self.unloadWidget(widgetId: wid)
                } else {
                    self.loadWidget(packageId: packageId, skinRelativePath: match.relativePath)
                }
            }
        }
    }

    nonisolated public func skinWindowDidRequestRefresh(packageId: String, selfWidgetId: String, targetConfig: String?) {
        Task { @MainActor in
            guard let pkg = self.packages.first(where: { $0.id == packageId }) else { return }

            if targetConfig == nil {
                if let cfg = self.activeWidgets[selfWidgetId] {
                    self.reparseAndReloadWidget(pkg: pkg, config: cfg)
                }
                return
            }

            let target = targetConfig!.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if target == "*" {
                for cfg in self.activeWidgets.values where cfg.packageId == packageId {
                    self.reparseAndReloadWidget(pkg: pkg, config: cfg)
                }
                return
            }

            let normalized = target.replacingOccurrences(of: "\\", with: "/").lowercased()
            for cfg in self.activeWidgets.values where cfg.packageId == packageId {
                let rel = cfg.skinRelativePath.lowercased()
                let folder = (rel as NSString).deletingLastPathComponent
                if rel == normalized || folder == normalized || rel.contains(normalized) || folder.hasSuffix(normalized) {
                    self.reparseAndReloadWidget(pkg: pkg, config: cfg)
                }
            }
        }
    }

    nonisolated public func skinWindowDidRequestWriteKeyValue(
        packageId: String,
        selfSkinPath: String,
        section: String,
        key: String,
        value: String,
        filePath: String?
    ) {
        Task { @MainActor in
            guard let pkg = self.packages.first(where: { $0.id == packageId }) else { return }
            let targetURL: URL
            if let rawFile = filePath, !rawFile.isEmpty {
                let cleaned = rawFile.replacingOccurrences(of: "\\", with: "/")
                if FileManager.default.fileExists(atPath: cleaned) {
                    targetURL = URL(fileURLWithPath: cleaned)
                } else {
                    let candidate = pkg.directoryURL.appendingPathComponent("resources").appendingPathComponent(cleaned)
                    targetURL = candidate
                }
            } else {
                targetURL = pkg.directoryURL.appendingPathComponent("resources").appendingPathComponent(selfSkinPath)
            }

            self.writeINIKeyValue(at: targetURL, section: section, key: key, value: value)

            if filePath == nil {
                let srcURL = pkg.directoryURL.appendingPathComponent("source").appendingPathComponent(selfSkinPath)
                if FileManager.default.fileExists(atPath: srcURL.path) {
                    self.writeINIKeyValue(at: srcURL, section: section, key: key, value: value)
                }
            }
        }
    }

    private func reparseAndReloadWidget(pkg: InstalledPackage, config: ActiveWidgetConfig) {
        guard let entry = pkg.manifest.skins.first(where: { $0.relativePath == config.skinRelativePath }) else { return }
        let resFile = pkg.directoryURL.appendingPathComponent("resources").appendingPathComponent(entry.relativePath)
        let suiteRoot = pkg.directoryURL.appendingPathComponent("resources")
        if FileManager.default.fileExists(atPath: resFile.path),
           let doc = try? iniParser.parseSkin(at: resFile, suiteRootURL: suiteRoot, relativePath: entry.relativePath) {
            try? archive.saveSkinDocument(doc, in: pkg.directoryURL, entry: entry)
        }
        loadWidget(with: config)
    }

    private func writeINIKeyValue(at url: URL, section: String, key: String, value: String) {
        guard FileManager.default.fileExists(atPath: url.path),
              let content = try? INIParser.readTextFile(at: url) else {
            return
        }

        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        let targetSection = section.lowercased()
        let targetKey = key.lowercased()

        var inSection = false
        var sectionHeaderLine: Int? = nil
        var replaced = false

        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let secName = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
                if inSection && !replaced {
                    lines.insert("\(key)=\(value)", at: i)
                    replaced = true
                    break
                }
                inSection = (secName == targetSection)
                if inSection { sectionHeaderLine = i }
                continue
            }
            if inSection, let eq = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces).lowercased()
                if k == targetKey {
                    let origKey = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                    lines[i] = "\(origKey)=\(value)"
                    replaced = true
                    break
                }
            }
        }

        if !replaced {
            if let headerIdx = sectionHeaderLine {
                lines.insert("\(key)=\(value)", at: headerIdx + 1)
            } else {
                lines.append("[\(section)]")
                lines.append("\(key)=\(value)")
            }
        }

        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func sanitize(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}
