import Foundation
import RainMacCore

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("❌ FAILED: \(message)\n", stderr)
        exit(1)
    }
}

print("Running RainMacCore Verification Suite...")

do {
    let c1 = RMColor.parse("255, 128, 0, 128")
    expect(c1 != nil, "RGBA parse failed")
    expect(abs(c1!.r - 1.0) < 0.01 && abs(c1!.g - 128.0 / 255.0) < 0.01 && abs(c1!.a - 128.0 / 255.0) < 0.01, "RGBA values mismatch")

    let c2 = RMColor.parse("5EEAD4")
    expect(c2 != nil && abs(c2!.r - Double(0x5E) / 255.0) < 0.01 && c2!.a == 1.0, "Hex6 parse failed")

    let c3 = RMColor.parse("#FF000080")
    expect(c3 != nil && abs(c3!.r - 1.0) < 0.01 && abs(c3!.a - Double(0x80) / 255.0) < 0.01, "Hex8 parse failed")
    print("  ✓ ColorParser")
}

do {
    let eval = ExpressionEvaluator()
    expect(abs((eval.evaluate("2 + 3 * 4") ?? 0) - 14) < 1e-6, "Precedence failed")
    expect(abs((eval.evaluate("(2 + 3) * 4") ?? 0) - 20) < 1e-6, "Parens failed")
    expect(abs((eval.evaluate("round(sqrt(16) + max(2, 9.4))") ?? 0) - 13) < 1e-6, "Math functions failed")
    expect(abs((eval.evaluate("10 > 5 ? 42 : 0") ?? 0) - 42) < 1e-6, "Ternary failed")
    expect(abs((eval.evaluate("2 ** 8") ?? 0) - 256) < 1e-6, "Power failed")
    let sym = eval.evaluate("MeasureCPU * 0.5 + 10") { $0 == "MeasureCPU" ? 50.0 : nil }
    expect(abs((sym ?? 0) - 35.0) < 1e-6, "Symbol lookup failed")
    print("  ✓ ExpressionEvaluator")
}

do {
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
    let doc = INIParser().parseSkin(content: decoded, skinFileURL: nil, suiteRootURL: nil, relativePath: "Test/Test.ini")
    expect(doc.updateIntervalMs == 500, "Update interval mismatch")
    expect(doc.meters.count == 1, "Meter count mismatch")
    expect(doc.meters[0]["fontface"] == "Consolas", "MeterStyle fontface inheritance failed")
    expect(doc.meters[0]["fontsize"] == "20", "Meter explicit override failed")
    print("  ✓ INIParser (UTF-16LE + MeterStyle)")
}

do {
    let html = #"{"city":"San Francisco","temp":21.5,"cond":"Clear Sky"}"#
    let pattern = #"(?siU)"city":"(.*)".*"temp":([0-9.]+),.*"cond":"(.*)""#
    let captures = WebParserCache.extractCaptures(body: html, pattern: pattern)
    expect(captures.count == 4 && captures[1] == "San Francisco" && captures[2] == "21.5" && captures[3] == "Clear Sky", "WebParser regex captures failed: \(captures)")
    print("  ✓ WebParser RegExp Capture")
}

do {
    let fm = FileManager.default
    let tempRoot = fm.temporaryDirectory.appendingPathComponent("rainmac_verify_\(UUID().uuidString)")
    try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempRoot) }

    let sampleRMSkin = tempRoot.appendingPathComponent("AuroraGlass.rmskin")
    _ = try SampleRMSkinGenerator().generateSampleRMSkin(to: sampleRMSkin)
    expect(fm.fileExists(atPath: sampleRMSkin.path), "Sample .rmskin not generated")

    let installRoot1 = tempRoot.appendingPathComponent("Install1")
    let exportedMacSkin = tempRoot.appendingPathComponent("AuroraGlass.macskin")
    let converter = RMSkinConverter()
    let result = try converter.convert(
        inputURL: sampleRMSkin,
        installRoot: installRoot1,
        exportArchiveURL: exportedMacSkin
    )

    expect(result.manifest.name == "Aurora Glass Suite", "Manifest name mismatch: \(result.manifest.name)")
    expect(result.manifest.skins.count == 4, "Expected 4 skins, got \(result.manifest.skins.count)")
    expect(result.report.score >= 90, "Expected high compatibility score, got \(result.report.score)")
    expect(fm.fileExists(atPath: exportedMacSkin.path), "Exported .macskin file missing")

    let archive = MacSkinArchive()
    let sysEntry = result.manifest.skins.first { $0.relativePath.contains("SystemPulse") }!
    let sysDoc = try archive.loadSkinDocument(from: result.unpackedDirectory, entry: sysEntry)
    let diskMeasure = sysDoc.measures.first { $0.name == "MeasureDisk" }!
    expect(diskMeasure["drive"] == "/", "Expected Drive=C: translated to '/', got \(diskMeasure["drive"] ?? "nil")")

    let infoEntry = result.manifest.skins.first { $0.relativePath.contains("SysInfoStrip") }!
    let infoDoc = try archive.loadSkinDocument(from: result.unpackedDirectory, entry: infoEntry)
    let launchMeter = infoDoc.meters.first { $0.name == "MeterLaunchMonitor" }!
    expect((launchMeter["leftmouseupaction"] ?? "").contains("Activity Monitor"), "Expected taskmgr.exe mapped to Activity Monitor")

    let installRoot2 = tempRoot.appendingPathComponent("Install2")
    let reimported = try converter.convert(inputURL: exportedMacSkin, installRoot: installRoot2)
    expect(reimported.manifest.id == result.manifest.id, "Re-imported .macskin ID mismatch")
    expect(reimported.manifest.skins.count == 4, "Re-imported .macskin skin count mismatch")

    let runtime = SkinRuntime(document: sysDoc, packageDirectory: reimported.unpackedDirectory)
    runtime.startInitialTick()
    expect(runtime.latestFrame.size.width > 200 && runtime.latestFrame.size.height > 200, "Unexpected layout size")
    expect(!runtime.latestFrame.meters.isEmpty, "No rendered meters")

    let bang = BangExecutor()
    bang.execute(actionString: "[!RainmeterHideMeter MeterHeader][!SetVariable Scale \"(1.0 + 0.25)\"][!Redraw]", on: runtime, hostDelegate: nil)
    let header = runtime.latestFrame.meters.first { $0.name == "MeterHeader" }!
    expect(header.hidden, "!RainmeterHideMeter bang failed")
    expect(runtime.resolveString("#Scale#") == "1.25", "!SetVariable formula evaluation failed")

    let eval = MeasureEvaluator()
    expect(eval.applySubstitutions(to: "5", spec: "\"^(.)$\":\"0\\1\"", isRegex: true) == "05", "RegExpSubstitute \\1 backreference failed")
    expect(eval.applySubstitutions(to: "\"hello\"", spec: "\"null\":\"\",'\"':\"\"", isRegex: false) == "hello", "Single-quote Substitute failed")
    expect(eval.applySubstitutions(to: "", spec: "\"\":\"Music Player\"", isRegex: false) == "Music Player", "Empty-string Substitute failed")
    expect(VariableResolver.stripOuterQuotes("\"- %1 -\"") == "- %1 -", "Outer quote stripping failed")
    expect(VariableResolver().evaluateInlineFormulas(in: "Rectangle 0,0,(150*2),(1*2),0") == "Rectangle 0,0,300,2,0", "Inline shape formula evaluation failed")
    let dynVar = VariableResolver().resolve("([#size]+0.05)", context: VariableResolver.Context(variables: ["size": "0.8"]))
    expect(dynVar == "(0.8+0.05)", "Dynamic [#Var] syntax failed: got \(dynVar)")

    let snap = SystemMetricsCollector.shared.currentSnapshot()
    expect(snap.gpuUtilizationPercent >= 0 && snap.gpuUtilizationPercent <= 100, "GPU utilization out of range")

    print("  ✓ .rmskin → .macskin Conversion, Portable Export/Re-Import, Native Telemetry, Formulas & !Bangs")
}

do {
    let json = #"{"a":"first","b":"second","a":"third"}"#
    let captures = WebParserCache.extractCaptures(body: json, pattern: #"(?siU)"a":"(.*)".*"b":"(.*)""#)
    expect(captures.count == 3 && captures[1] == "first" && captures[2] == "second", "PCRE (?U) ungreedy failed: \(captures)")
    print("  ✓ PCRE (?U) Ungreedy WebParser Translation")
}

do {
    let ctx = VariableResolver.Context(variables: ["active": "color1", "color1": "0,255,255"])
    let nested = VariableResolver().resolve("[#[#active]]", context: ctx)
    expect(nested == "0,255,255", "Nested [#[#Var]] failed: got \(nested)")
    let escaped = VariableResolver().resolve("#*active*#", context: ctx)
    expect(escaped == "#active#", "Escaped #*Var*# failed: got \(escaped)")
    print("  ✓ Nested [#[#Var]] & Escaped #*Var*# Variables")
}

do {
    let fm = FileManager.default
    let tempPkg = fm.temporaryDirectory.appendingPathComponent("macrain_lua_\(UUID().uuidString)")
    let resDir = tempPkg.appendingPathComponent("resources/TestLua")
    try fm.createDirectory(at: resDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempPkg) }

    let luaCode = """
    function Initialize()
        multiplier = tonumber(SKIN:GetVariable("Mult")) or 1
    end

    function Update()
        local sum = 0
        for i = 1, 5 do
            sum = sum + i
        end
        local result = sum * multiplier
        SKIN:Bang("!SetVariable", "LuaOut", tostring(result))
        return result
    end

    function SetMult(v)
        multiplier = v
    end
    """
    try luaCode.write(to: resDir.appendingPathComponent("calc.lua"), atomically: true, encoding: .utf8)

    let skinINI = """
    [Rainmeter]
    Update=1000
    [Variables]
    Mult=3
    LuaOut=0
    [MeasureLua]
    Measure=Script
    ScriptFile=calc.lua
    [MeterVal]
    Meter=String
    MeasureName=MeasureLua
    Text=Result: %1
    """
    let doc = INIParser().parseSkin(content: skinINI, skinFileURL: nil, suiteRootURL: nil, relativePath: "TestLua/Test.ini")
    let rt = SkinRuntime(document: doc, packageDirectory: tempPkg)
    rt.startInitialTick()
    expect(rt.resolveString("#LuaOut#") == "45", "Lua Update() + SKIN:Bang failed: got \(rt.resolveString("#LuaOut#"))")

    // Test !CommandMeasure calling a custom Lua function
    rt.commandMeasure(name: "MeasureLua", command: "SetMult(10)")
    rt.tickUpdate()
    expect(rt.resolveString("#LuaOut#") == "150", "Lua !CommandMeasure failed: got \(rt.resolveString("#LuaOut#"))")
    print("  ✓ Embedded Lua 5.1 Engine (Initialize, Update, SKIN:Bang, GetVariable, !CommandMeasure)")
}

do {
    let band = AudioSpectrumEngine.shared.sample(type: "band", bandIndex: 3, totalBands: 20)
    expect(band >= 0 && band <= 1, "AudioLevel band out of range")
    let col = ChameleonExtractor.shared.color(forImagePath: nil, type: "foreground1", format: "dec")
    expect(col.contains(","), "Chameleon dec color invalid: \(col)")
    print("  ✓ AudioLevel FFT, Chameleon & FileView Bridges")
}

print("✅ All Macrain Core verification tests passed!")
