import Foundation

public enum MacSkinArchiveError: LocalizedError {
    case archiveExtractionFailed(String)
    case archiveCreationFailed(String)
    case invalidMacSkin(String)
    case fileNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .archiveExtractionFailed(let msg): return "Failed to extract archive: \(msg)"
        case .archiveCreationFailed(let msg): return "Failed to create .macskin archive: \(msg)"
        case .invalidMacSkin(let msg): return "Invalid .macskin package: \(msg)"
        case .fileNotFound(let msg): return "File not found: \(msg)"
        }
    }
}

public struct MacSkinArchive {
    public init() {}

    public func extractZip(at archiveURL: URL, to destinationDir: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: archiveURL.path) else {
            throw MacSkinArchiveError.fileNotFound(archiveURL.path)
        }
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let result = try runProcess(
            executable: "/usr/bin/unzip",
            arguments: ["-o", "-q", archiveURL.path, "-d", destinationDir.path],
            workingDirectory: nil
        )

        if result.exitCode != 0 && result.exitCode != 1 {

            if let strippedURL = try stripRMSkinFooterIfPresent(at: archiveURL) {
                defer { try? fm.removeItem(at: strippedURL) }
                let retry = try runProcess(
                    executable: "/usr/bin/unzip",
                    arguments: ["-o", "-q", strippedURL.path, "-d", destinationDir.path],
                    workingDirectory: nil
                )
                if retry.exitCode == 0 || retry.exitCode == 1 {
                    return
                }
            }
            throw MacSkinArchiveError.archiveExtractionFailed(result.stderr.isEmpty ? "unzip exit \(result.exitCode)" : result.stderr)
        }

        let extractedItems = (try? fm.contentsOfDirectory(atPath: destinationDir.path)) ?? []
        if extractedItems.isEmpty {
            throw MacSkinArchiveError.archiveExtractionFailed("Archive contained no extractable files.")
        }
    }

    public func createZip(from sourceDir: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let result = try runProcess(
            executable: "/usr/bin/zip",
            arguments: ["-r", "-q", destinationURL.path, "."],
            workingDirectory: sourceDir
        )
        if result.exitCode != 0 {
            throw MacSkinArchiveError.archiveCreationFailed(result.stderr.isEmpty ? "zip exit \(result.exitCode)" : result.stderr)
        }
    }

    public func loadManifest(from unpackedDir: URL) throws -> MacSkinManifest {
        let url = unpackedDir.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MacSkinArchiveError.invalidMacSkin("Missing manifest.json")
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MacSkinManifest.self, from: data)
    }

    public func loadCompatibilityReport(from unpackedDir: URL) -> CompatibilityReport? {
        let url = unpackedDir.appendingPathComponent("compatibility.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CompatibilityReport.self, from: data)
    }

    public func loadSkinDocument(from unpackedDir: URL, entry: MacSkinEntry) throws -> SkinDocument {
        let url = unpackedDir.appendingPathComponent(entry.documentPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MacSkinArchiveError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SkinDocument.self, from: data)
    }

    public func saveSkinDocument(_ doc: SkinDocument, in unpackedDir: URL, entry: MacSkinEntry) throws {
        let url = unpackedDir.appendingPathComponent(entry.documentPath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(doc)
        try data.write(to: url, options: .atomic)
    }

    private func stripRMSkinFooterIfPresent(at url: URL) throws -> URL? {
        let data = try Data(contentsOf: url)
        let marker = Data("RMSKIN\0".utf8)
        guard data.count > 16, data.suffix(marker.count) == marker else {
            return nil
        }
        let trimmed = data.dropLast(16)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rainmac_strip_\(UUID().uuidString).zip")
        try trimmed.write(to: tempURL)
        return tempURL
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        workingDirectory: URL?
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let wd = workingDirectory {
            process.currentDirectoryURL = wd
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        process.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
