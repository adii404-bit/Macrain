import Foundation

public struct INIParser {
    public init() {}

    public static func readTextFile(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return decodeTextData(data)
    }

    public static func decodeTextData(_ data: Data) -> String {

        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if b0 == 0xFF && b1 == 0xFE {
                if let str = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
                    return str
                }
            } else if b0 == 0xFE && b1 == 0xFF {
                if let str = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
                    return str
                }
            }
        }
        if data.count >= 3 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            if b0 == 0xEF && b1 == 0xBB && b2 == 0xBF {
                if let str = String(data: data.dropFirst(3), encoding: .utf8) {
                    return str
                }
            }
        }

        if data.count >= 4 && data[data.startIndex + 1] == 0 && data[data.startIndex + 3] == 0 {
            if let str = String(data: data, encoding: .utf16LittleEndian) {
                return str
            }
        }
        if let str = String(data: data, encoding: .utf8) {
            return str
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    public func parseRawSections(from content: String) -> [SkinSection] {
        var sections: [SkinSection] = []
        var sectionIndexByLowerName: [String: Int] = [:]
        var currentIndex: Int? = nil

        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") {
                continue
            }

            if line.hasPrefix("[") && line.hasSuffix("]") && line.count >= 2 {
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                let lower = name.lowercased()
                if let existingIdx = sectionIndexByLowerName[lower] {
                    currentIndex = existingIdx
                } else {
                    let sec = SkinSection(name: name)
                    sections.append(sec)
                    let idx = sections.count - 1
                    sectionIndexByLowerName[lower] = idx
                    currentIndex = idx
                }
                continue
            }

            if let eqIdx = line.firstIndex(of: "="), let secIdx = currentIndex {
                let rawKey = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                let rawVal = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                if !rawKey.isEmpty {
                    let lowerKey = rawKey.lowercased()
                    sections[secIdx].options[lowerKey] = rawVal
                    sections[secIdx].originalKeys[lowerKey] = rawKey
                }
            }
        }

        return sections
    }

    public func parseSkin(
        at skinFileURL: URL,
        suiteRootURL: URL,
        relativePath: String
    ) throws -> SkinDocument {
        let content = try Self.readTextFile(at: skinFileURL)
        return parseSkin(
            content: content,
            skinFileURL: skinFileURL,
            suiteRootURL: suiteRootURL,
            relativePath: relativePath
        )
    }

    public func parseSkin(
        content: String,
        skinFileURL: URL?,
        suiteRootURL: URL?,
        relativePath: String
    ) -> SkinDocument {
        var visitedPaths = Set<String>()
        if let fileURL = skinFileURL {
            visitedPaths.insert(fileURL.standardizedFileURL.path.lowercased())
        }

        let mergedSections = parseWithIncludes(
            content: content,
            currentFileURL: skinFileURL,
            suiteRootURL: suiteRootURL,
            visited: &visitedPaths,
            depth: 0
        )

        return buildDocument(from: mergedSections, relativePath: relativePath)
    }

    private func parseWithIncludes(
        content: String,
        currentFileURL: URL?,
        suiteRootURL: URL?,
        visited: inout Set<String>,
        depth: Int
    ) -> [SkinSection] {
        guard depth < 12 else { return [] }

        let localSections = parseRawSections(from: content)
        var variables: [String: String] = [:]
        if let varSec = localSections.first(where: { $0.name.lowercased() == "variables" }) {
            for (k, v) in varSec.options {
                variables[k.lowercased()] = v
            }
        }

        var resultSections: [SkinSection] = []
        var sectionIndex: [String: Int] = [:]

        func merge(_ incoming: SkinSection) {
            let lower = incoming.name.lowercased()
            if let idx = sectionIndex[lower] {
                for (k, v) in incoming.options {
                    if !k.hasPrefix("@include") {
                        resultSections[idx].options[k] = v
                        resultSections[idx].originalKeys[k] = incoming.originalKeys[k] ?? k
                    }
                }
            } else {
                var filtered = incoming
                filtered.options = incoming.options.filter { !$0.key.hasPrefix("@include") }
                resultSections.append(filtered)
                sectionIndex[lower] = resultSections.count - 1
            }
        }

        for section in localSections {

            let includeKeys = section.options.keys
                .filter { $0.hasPrefix("@include") }
                .sorted()

            for incKey in includeKeys {
                guard let rawIncPath = section.options[incKey],
                      let resolvedURL = resolveIncludeURL(
                        rawPath: rawIncPath,
                        currentFileURL: currentFileURL,
                        suiteRootURL: suiteRootURL,
                        variables: variables
                      ) else {
                    continue
                }
                let canonical = resolvedURL.standardizedFileURL.path.lowercased()
                guard !visited.contains(canonical) else { continue }
                visited.insert(canonical)

                if let incText = try? Self.readTextFile(at: resolvedURL) {
                    let includedSections = parseWithIncludes(
                        content: incText,
                        currentFileURL: resolvedURL,
                        suiteRootURL: suiteRootURL,
                        visited: &visited,
                        depth: depth + 1
                    )
                    for incSec in includedSections {
                        merge(incSec)
                        if incSec.name.lowercased() == "variables" {
                            for (k, v) in incSec.options {
                                variables[k.lowercased()] = v
                            }
                        }
                    }
                }
            }

            merge(section)
        }

        return resultSections
    }

    private func resolveIncludeURL(
        rawPath: String,
        currentFileURL: URL?,
        suiteRootURL: URL?,
        variables: [String: String]
    ) -> URL? {
        guard let currentDir = currentFileURL?.deletingLastPathComponent() else { return nil }
        let rootDir = suiteRootURL ?? currentDir
        let resourcesDir = findResourcesDirectory(from: currentDir, upTo: rootDir)

        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        path = path.replacingOccurrences(of: "\"", with: "")

        let replacements: [(String, String)] = [
            ("#@#", resourcesDir.path + "/"),
            ("#currentpath#", currentDir.path + "/"),
            ("#rootconfigpath#", rootDir.path + "/"),
            ("#skinspath#", rootDir.deletingLastPathComponent().path + "/")
        ]
        for (token, value) in replacements {
            path = replaceCaseInsensitive(in: path, target: token, replacement: value)
        }

        for (k, v) in variables {
            path = replaceCaseInsensitive(in: path, target: "#\(k)#", replacement: v)
        }

        path = path.replacingOccurrences(of: "\\", with: "/")

        let candidate: URL
        if path.hasPrefix("/") {
            candidate = URL(fileURLWithPath: path)
        } else {
            candidate = currentDir.appendingPathComponent(path)
        }

        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }

        return caseInsensitiveFileMatch(for: candidate, rootDir: rootDir)
    }

    private func findResourcesDirectory(from startDir: URL, upTo rootDir: URL) -> URL {
        var dir = startDir
        let rootPath = rootDir.standardizedFileURL.path
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("@Resources")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            if dir.standardizedFileURL.path == rootPath {
                break
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        return rootDir.appendingPathComponent("@Resources")
    }

    private func caseInsensitiveFileMatch(for url: URL, rootDir: URL) -> URL? {
        let targetName = url.lastPathComponent.lowercased()
        let parentDir = url.deletingLastPathComponent()
        if let items = try? FileManager.default.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: nil) {
            if let match = items.first(where: { $0.lastPathComponent.lowercased() == targetName }) {
                return match
            }
        }

        if let enumerator = FileManager.default.enumerator(at: rootDir, includingPropertiesForKeys: nil) {
            while let file = enumerator.nextObject() as? URL {
                if file.lastPathComponent.lowercased() == targetName {
                    return file
                }
            }
        }
        return nil
    }

    private func replaceCaseInsensitive(in source: String, target: String, replacement: String) -> String {
        source.replacingOccurrences(of: target, with: replacement, options: .caseInsensitive)
    }

    private func buildDocument(from sections: [SkinSection], relativePath: String) -> SkinDocument {
        var rainmeter: [String: String] = [:]
        var metadata: [String: String] = [:]
        var variables: [String: String] = [:]
        var measures: [SkinSection] = []
        var rawMeters: [SkinSection] = []
        var styles: [String: [String: String]] = [:]

        for section in sections {
            let lowerName = section.name.lowercased()
            if lowerName == "rainmeter" {
                rainmeter = section.options
            } else if lowerName == "metadata" {
                metadata = section.options
            } else if lowerName == "variables" {
                variables = section.options
            } else if section.isMeasure {
                measures.append(section)
            } else if section.isMeter {
                rawMeters.append(section)
            } else {

                styles[lowerName] = section.options
            }
        }

        let resolvedMeters: [SkinSection] = rawMeters.map { meter in
            guard let styleList = meter["meterstyle"] else { return meter }
            var mergedOptions: [String: String] = [:]
            var mergedOriginalKeys: [String: String] = [:]

            let styleNames = styleList.split(separator: "|").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            for styleName in styleNames {
                if let styleOpts = styles[styleName] {
                    for (k, v) in styleOpts {
                        mergedOptions[k] = v
                        mergedOriginalKeys[k] = k
                    }
                }
            }

            for (k, v) in meter.options {
                mergedOptions[k] = v
                mergedOriginalKeys[k] = meter.originalKeys[k] ?? k
            }
            return SkinSection(name: meter.name, options: mergedOptions, originalKeys: mergedOriginalKeys)
        }

        let normalizedRel = relativePath.replacingOccurrences(of: "\\", with: "/")
        let filename = (normalizedRel as NSString).lastPathComponent
        let baseName = (filename as NSString).deletingPathExtension
        let folder = (normalizedRel as NSString).deletingLastPathComponent
        let displayName = metadata["name"].flatMap { $0.isEmpty ? nil : $0 } ?? baseName

        return SkinDocument(
            name: displayName,
            relativePath: normalizedRel,
            configFolder: folder,
            rainmeter: rainmeter,
            metadata: metadata,
            variables: variables,
            measures: measures,
            meters: resolvedMeters,
            styles: styles,
            rawSections: sections
        )
    }
}
