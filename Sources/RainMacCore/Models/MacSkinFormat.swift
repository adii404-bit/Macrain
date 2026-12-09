import Foundation

public struct MacSkinManifest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var formatVersion: String
    public var name: String
    public var author: String
    public var version: String
    public var description: String
    public var sourceFilename: String
    public var createdAt: Date
    public var skins: [MacSkinEntry]
    public var defaultLoadSkins: [String]
    public var resourcePaths: [String]
    public var compatibilityScore: Int

    public init(
        id: String = UUID().uuidString,
        formatVersion: String = "1.0",
        name: String,
        author: String = "Unknown",
        version: String = "1.0",
        description: String = "",
        sourceFilename: String = "",
        createdAt: Date = Date(),
        skins: [MacSkinEntry] = [],
        defaultLoadSkins: [String] = [],
        resourcePaths: [String] = [],
        compatibilityScore: Int = 100
    ) {
        self.id = id
        self.formatVersion = formatVersion
        self.name = name
        self.author = author
        self.version = version
        self.description = description
        self.sourceFilename = sourceFilename
        self.createdAt = createdAt
        self.skins = skins
        self.defaultLoadSkins = defaultLoadSkins
        self.resourcePaths = resourcePaths
        self.compatibilityScore = compatibilityScore
    }
}

public struct MacSkinEntry: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String { relativePath }

    public var relativePath: String

    public var displayName: String

    public var configFolder: String

    public var documentPath: String

    public var sourceINIPath: String
    public var author: String
    public var information: String
    public var version: String

    public init(
        relativePath: String,
        displayName: String,
        configFolder: String,
        documentPath: String,
        sourceINIPath: String,
        author: String = "",
        information: String = "",
        version: String = ""
    ) {
        self.relativePath = relativePath
        self.displayName = displayName
        self.configFolder = configFolder
        self.documentPath = documentPath
        self.sourceINIPath = sourceINIPath
        self.author = author
        self.information = information
        self.version = version
    }
}

public struct CompatibilityReport: Codable, Equatable, Sendable {
    public var score: Int
    public var totalMeasures: Int
    public var totalMeters: Int
    public var items: [CompatibilityItem]

    public init(score: Int = 100, totalMeasures: Int = 0, totalMeters: Int = 0, items: [CompatibilityItem] = []) {
        self.score = score
        self.totalMeasures = totalMeasures
        self.totalMeters = totalMeters
        self.items = items
    }
}

public struct CompatibilityItem: Codable, Equatable, Identifiable, Sendable {
    public enum Severity: String, Codable, Sendable {
        case mapped
        case warning
        case unsupported
    }

    public var id: String
    public var skinPath: String
    public var section: String
    public var severity: Severity
    public var message: String
    public var translation: String?

    public init(
        id: String = UUID().uuidString,
        skinPath: String,
        section: String,
        severity: Severity,
        message: String,
        translation: String? = nil
    ) {
        self.id = id
        self.skinPath = skinPath
        self.section = section
        self.severity = severity
        self.message = message
        self.translation = translation
    }
}

public struct SkinDocument: Codable, Equatable, Sendable {
    public var name: String
    public var relativePath: String
    public var configFolder: String
    public var rainmeter: [String: String]
    public var metadata: [String: String]
    public var variables: [String: String]
    public var measures: [SkinSection]
    public var meters: [SkinSection]
    public var styles: [String: [String: String]]
    public var rawSections: [SkinSection]

    public init(
        name: String,
        relativePath: String,
        configFolder: String,
        rainmeter: [String: String] = [:],
        metadata: [String: String] = [:],
        variables: [String: String] = [:],
        measures: [SkinSection] = [],
        meters: [SkinSection] = [],
        styles: [String: [String: String]] = [:],
        rawSections: [SkinSection] = []
    ) {
        self.name = name
        self.relativePath = relativePath
        self.configFolder = configFolder
        self.rainmeter = rainmeter
        self.metadata = metadata
        self.variables = variables
        self.measures = measures
        self.meters = meters
        self.styles = styles
        self.rawSections = rawSections
    }

    public var isStaticUpdate: Bool {
        let raw = rainmeter["update"] ?? "1000"
        return (Int(Double(raw) ?? 1000)) < 0
    }

    public var updateIntervalMs: Int {
        let raw = rainmeter["update"] ?? "1000"
        let val = Int(Double(raw) ?? 1000)
        if val < 0 { return -1 }
        return max(16, val)
    }

    public var dynamicWindowSize: Bool {
        let raw = rainmeter["dynamicwindowsize"] ?? "1"
        return raw != "0" && raw.lowercased() != "false"
    }

    public var accurateText: Bool {
        let raw = rainmeter["accuratetext"] ?? "1"
        return raw != "0"
    }
}

public struct SkinSection: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String

    public var options: [String: String]

    public var originalKeys: [String: String]

    public init(name: String, options: [String: String] = [:], originalKeys: [String: String] = [:]) {
        self.name = name
        self.options = options
        self.originalKeys = originalKeys
    }

    public subscript(key: String) -> String? {
        get { options[key.lowercased()] }
        set {
            let lower = key.lowercased()
            options[lower] = newValue
            if newValue != nil && originalKeys[lower] == nil {
                originalKeys[lower] = key
            }
        }
    }

    public var isMeasure: Bool {
        options["measure"] != nil
    }

    public var isMeter: Bool {
        options["meter"] != nil
    }
}

public enum WidgetZPosition: String, Codable, CaseIterable, Sendable {
    case onDesktop = "On Desktop"
    case bottom = "Bottom"
    case normal = "Normal"
    case stayTopmost = "Stay Topmost"
}

public struct ActiveWidgetConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(packageId)::\(skinRelativePath)" }
    public var packageId: String
    public var skinRelativePath: String
    public var x: Double
    public var y: Double
    public var zPosition: WidgetZPosition
    public var draggable: Bool
    public var clickThrough: Bool
    public var snapToEdges: Bool
    public var keepOnScreen: Bool
    public var opacity: Double
    public var scale: Double

    public init(
        packageId: String,
        skinRelativePath: String,
        x: Double = 80,
        y: Double = 120,
        zPosition: WidgetZPosition = .bottom,
        draggable: Bool = true,
        clickThrough: Bool = false,
        snapToEdges: Bool = true,
        keepOnScreen: Bool = true,
        opacity: Double = 1.0,
        scale: Double = 1.0
    ) {
        self.packageId = packageId
        self.skinRelativePath = skinRelativePath
        self.x = x
        self.y = y
        self.zPosition = zPosition
        self.draggable = draggable
        self.clickThrough = clickThrough
        self.snapToEdges = snapToEdges
        self.keepOnScreen = keepOnScreen
        self.opacity = opacity
        self.scale = scale
    }
}
