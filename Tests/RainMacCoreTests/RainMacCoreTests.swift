import XCTest
@testable import RainMacCore

final class RainMacCoreTests: XCTestCase {

    func testColorParser() {
        let c1 = RMColor.parse("255, 128, 0, 128")
        XCTAssertNotNil(c1)
        XCTAssertEqual(c1!.r, 1.0, accuracy: 0.01)
        XCTAssertEqual(c1!.g, 128.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(c1!.b, 0.0, accuracy: 0.01)
        XCTAssertEqual(c1!.a, 128.0 / 255.0, accuracy: 0.01)

        let c2 = RMColor.parse("5EEAD4")
        XCTAssertNotNil(c2)
        XCTAssertEqual(c2!.r, Double(0x5E) / 255.0, accuracy: 0.01)
        XCTAssertEqual(c2!.g, Double(0xEA) / 255.0, accuracy: 0.01)
        XCTAssertEqual(c2!.b, Double(0xD4) / 255.0, accuracy: 0.01)
        XCTAssertEqual(c2!.a, 1.0, accuracy: 0.01)

        let c3 = RMColor.parse("#FF000080")
        XCTAssertNotNil(c3)
        XCTAssertEqual(c3!.r, 1.0, accuracy: 0.01)
        XCTAssertEqual(c3!.a, Double(0x80) / 255.0, accuracy: 0.01)
    }

    func testExpressionEvaluator() {
        let eval = ExpressionEvaluator()
        XCTAssertEqual(eval.evaluate("2 + 3 * 4")!, 14, accuracy: 1e-6)
        XCTAssertEqual(eval.evaluate("(2 + 3) * 4")!, 20, accuracy: 1e-6)
        XCTAssertEqual(eval.evaluate("round(sqrt(16) + max(2, 9.4))")!, 13, accuracy: 1e-6)
        XCTAssertEqual(eval.evaluate("10 > 5 ? 42 : 0")!, 42, accuracy: 1e-6)
        XCTAssertEqual(eval.evaluate("2 ** 8")!, 256, accuracy: 1e-6)

        let withSym = eval.evaluate("MeasureCPU * 0.5 + 10") { sym in
            sym == "MeasureCPU" ? 50.0 : nil
        }
        XCTAssertEqual(withSym!, 35.0, accuracy: 1e-6)
    }

    func testINIParserUTF16AndMeterStyle() {
        let iniText = """
        [Rainmeter]
        Update=500

        [Variables]
        Accent=94,234,212,255

        [StyleBase]
        FontFace=Consolas
        FontSize=14
        FontColor=#Accent#

        [MeterTitle]
        Meter=String
        MeterStyle=StyleBase
        FontSize=20
        Text=Hello RainMac
        """

        var data = Data([0xFF, 0xFE])
        data.append(iniText.data(using: .utf16LittleEndian)!)
        let decoded = INIParser.decodeTextData(data)

        let parser = INIParser()
        let doc = parser.parseSkin(content: decoded, skinFileURL: nil, suiteRootURL: nil, relativePath: "Test/Test.ini")
        XCTAssertEqual(doc.updateIntervalMs, 500)
        XCTAssertEqual(doc.meters.count, 1)
        XCTAssertEqual(doc.meters[0]["fontface"], "Consolas")
        XCTAssertEqual(doc.meters[0]["fontsize"], "20")
        XCTAssertEqual(doc.meters[0]["fontcolor"], "#Accent#")
    }

    func testWebParserRegExpCapture() {
        let html = #"{"city":"San Francisco","temp":21.5,"cond":"Clear Sky"}"#
        let pattern = #"(?siU)"city":"(.*?)".*"temp":([0-9.]+).*"cond":"(.*?)""#
        let captures = WebParserCache.extractCaptures(body: html, pattern: pattern)
        XCTAssertEqual(captures.count, 4)
        XCTAssertEqual(captures[1], "San Francisco")
        XCTAssertEqual(captures[2], "21.5")
        XCTAssertEqual(captures[3], "Clear Sky")
    }

    func testRMSkinToMacSkinConversionAndReimportRoundTrip() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("rainmac_test_\(UUID().uuidString)")
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sampleRMSkin = tempRoot.appendingPathComponent("AuroraGlass.rmskin")
        let generator = SampleRMSkinGenerator()
        _ = try generator.generateSampleRMSkin(to: sampleRMSkin)
        XCTAssertTrue(fm.fileExists(atPath: sampleRMSkin.path))

        let installRoot1 = tempRoot.appendingPathComponent("Install1")
        let exportedMacSkin = tempRoot.appendingPathComponent("AuroraGlass.macskin")
        let converter = RMSkinConverter()
        let result = try converter.convert(
            inputURL: sampleRMSkin,
            installRoot: installRoot1,
            exportArchiveURL: exportedMacSkin
        )

        XCTAssertEqual(result.manifest.name, "Aurora Glass Suite")
        XCTAssertEqual(result.manifest.skins.count, 4)
        XCTAssertGreaterThanOrEqual(result.report.score, 90)
        XCTAssertTrue(fm.fileExists(atPath: exportedMacSkin.path))

        let archive = MacSkinArchive()
        let sysEntry = try XCTUnwrap(result.manifest.skins.first { $0.relativePath.contains("SystemPulse") })
        let sysDoc = try archive.loadSkinDocument(from: result.unpackedDirectory, entry: sysEntry)
        let diskMeasure = try XCTUnwrap(sysDoc.measures.first { $0.name == "MeasureDisk" })
        XCTAssertEqual(diskMeasure["drive"], "/")

        let infoEntry = try XCTUnwrap(result.manifest.skins.first { $0.relativePath.contains("SysInfoStrip") })
        let infoDoc = try archive.loadSkinDocument(from: result.unpackedDirectory, entry: infoEntry)
        let launchMeter = try XCTUnwrap(infoDoc.meters.first { $0.name == "MeterLaunchMonitor" })
        XCTAssertTrue((launchMeter["leftmouseupaction"] ?? "").contains("Activity Monitor"))

        let installRoot2 = tempRoot.appendingPathComponent("Install2")
        let reimported = try converter.convert(
            inputURL: exportedMacSkin,
            installRoot: installRoot2
        )
        XCTAssertEqual(reimported.manifest.id, result.manifest.id)
        XCTAssertEqual(reimported.manifest.skins.count, 4)

        let runtime = SkinRuntime(document: sysDoc, packageDirectory: reimported.unpackedDirectory)
        runtime.startInitialTick()
        XCTAssertGreaterThan(runtime.latestFrame.size.width, 200)
        XCTAssertGreaterThan(runtime.latestFrame.size.height, 200)
        XCTAssertFalse(runtime.latestFrame.meters.isEmpty)

        let bang = BangExecutor()
        bang.execute(actionString: "[!HideMeter MeterHeader][!SetVariable CustomVar 999][!Redraw]", on: runtime, hostDelegate: nil)
        let header = try XCTUnwrap(runtime.latestFrame.meters.first { $0.name == "MeterHeader" })
        XCTAssertTrue(header.hidden)
        XCTAssertEqual(runtime.resolveString("#CustomVar#"), "999")
    }
}
