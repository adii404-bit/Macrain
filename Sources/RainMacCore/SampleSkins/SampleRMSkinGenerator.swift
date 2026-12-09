import Foundation

public struct SampleRMSkinGenerator {
    private let archive = MacSkinArchive()

    public init() {}

    public func generateSampleRMSkin(to destinationURL: URL) throws -> URL {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("rainmac_sample_\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }

        let rmskinINI = """
        [rmskin]
        Name=Aurora Glass Suite
        Author=RainMac Showcase
        Version=1.0.0
        LoadType=Skin
        Load=AuroraGlass\\Clock\\Clock.ini
        Information=Complete multi-widget Rainmeter .rmskin suite demonstrating Clocks, System Telemetry, Graphs, Battery, Media Controls, and WebParser.
        """
        try rmskinINI.write(to: stage.appendingPathComponent("RMSKIN.ini"), atomically: true, encoding: .utf8)

        let suiteRoot = stage.appendingPathComponent("Skins/AuroraGlass")
        let resDir = suiteRoot.appendingPathComponent("@Resources")
        let clockDir = suiteRoot.appendingPathComponent("Clock")
        let sysDir = suiteRoot.appendingPathComponent("SystemMonitor")
        let mediaDir = suiteRoot.appendingPathComponent("MediaBattery")
        let infoDir = suiteRoot.appendingPathComponent("SysWeather")

        for dir in [resDir, clockDir, sysDir, mediaDir, infoDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let varsInc = """
        [Variables]
        FontMain=Segoe UI
        FontMono=Consolas
        ColorBG=18,22,32,215
        ColorBorder=255,255,255,38
        ColorAccent=94,234,212,255
        ColorAccent2=129,140,248,255
        ColorText=245,248,255,255
        ColorMuted=158,170,194,225
        """
        try varsInc.write(to: resDir.appendingPathComponent("Variables.inc"), atomically: true, encoding: .utf8)

        let clockINI = """
        [Rainmeter]
        Update=1000
        AccurateText=1
        DynamicWindowSize=1

        [Metadata]
        Name=Aurora Glass Clock
        Author=RainMac Showcase
        Information=Minimal translucent clock with live seconds ring and click-to-toggle 24h/12h format.
        Version=1.0

        [Variables]
        @Include=#@#Variables.inc
        Use24H=1

        [MeasureTime]
        Measure=Time
        Format=%H:%M

        [MeasureSeconds]
        Measure=Time
        Format=%S

        [MeasureDate]
        Measure=Time
        Format=%A, %B %d

        [MeasureSecondsCalc]
        Measure=Calc
        Formula=MeasureSeconds / 60
        MinValue=0
        MaxValue=1

        [MeterBackdrop]
        Meter=Shape
        X=0
        Y=0
        Shape=Rectangle 0,0,280,118,18 | Fill Color #ColorBG# | StrokeWidth 1.2 | Stroke Color #ColorBorder#

        [MeterRingBG]
        Meter=Roundline
        X=18
        Y=19
        W=80
        H=80
        StartAngle=4.71239
        RotationAngle=6.28318
        LineStart=31
        LineLength=37
        Solid=1
        LineColor=255,255,255,26
        AntiAlias=1

        [MeterRingSeconds]
        Meter=Roundline
        MeasureName=MeasureSecondsCalc
        X=18
        Y=19
        W=80
        H=80
        StartAngle=4.71239
        RotationAngle=6.28318
        LineStart=31
        LineLength=37
        Solid=1
        LineColor=#ColorAccent#
        AntiAlias=1

        [MeterSecondsText]
        Meter=String
        MeasureName=MeasureSeconds
        X=58
        Y=46
        FontFace=#FontMono#
        FontSize=18
        FontColor=#ColorAccent#
        StringAlign=Center
        AntiAlias=1

        [MeterClockText]
        Meter=String
        MeasureName=MeasureTime
        X=114
        Y=24
        FontFace=#FontMain#
        FontSize=34
        FontWeight=600
        FontColor=#ColorText#
        AntiAlias=1
        ToolTipText=Click to toggle 12h / 24h format
        LeftMouseUpAction=[!SetOption MeasureTime Format "%I:%M %p"][!UpdateMeasure MeasureTime][!UpdateMeter MeterClockText][!Redraw]

        [MeterDateText]
        Meter=String
        MeasureName=MeasureDate
        X=116
        Y=72
        FontFace=#FontMain#
        FontSize=12
        FontColor=#ColorMuted#
        AntiAlias=1
        """
        try clockINI.write(to: clockDir.appendingPathComponent("Clock.ini"), atomically: true, encoding: .utf8)

        let sysINI = """
        [Rainmeter]
        Update=1000
        AccurateText=1
        DynamicWindowSize=1

        [Metadata]
        Name=System Pulse Monitor
        Author=RainMac Showcase
        Information=Live CPU, Memory, Disk, and Network throughput with rolling histogram graph.
        Version=1.0

        [Variables]
        @Include=#@#Variables.inc

        [MeasureCPU]
        Measure=CPU
        AverageSize=2

        [MeasureRAM]
        Measure=PhysicalMemory

        [MeasureDisk]
        Measure=FreeDiskSpace
        Drive=C:
        InvertMeasure=1

        [MeasureNetIn]
        Measure=NetIn
        NetInSpeed=12500000

        [MeasureNetOut]
        Measure=NetOut
        NetOutSpeed=6250000

        [MeasureUptime]
        Measure=Uptime
        Format=%4!i!d %3!02i!h %2!02i!m

        [StyleLabel]
        FontFace=#FontMain#
        FontSize=11
        FontColor=#ColorMuted#
        AntiAlias=1

        [StyleValue]
        FontFace=#FontMono#
        FontSize=11
        FontColor=#ColorText#
        StringAlign=Right
        AntiAlias=1

        [MeterCard]
        Meter=Shape
        X=0
        Y=0
        Shape=Rectangle 0,0,290,234,18 | Fill Color #ColorBG# | StrokeWidth 1.2 | Stroke Color #ColorBorder#

        [MeterHeader]
        Meter=String
        X=18
        Y=14
        FontFace=#FontMain#
        FontSize=12
        FontWeight=700
        FontColor=#ColorAccent#
        Text=SYSTEM PULSE
        AntiAlias=1

        [MeterUptimeText]
        Meter=String
        MeasureName=MeasureUptime
        X=272
        Y=15
        FontFace=#FontMono#
        FontSize=10
        FontColor=#ColorMuted#
        StringAlign=Right
        Text=UP %1
        AntiAlias=1

        [MeterCPULabel]
        Meter=String
        MeterStyle=StyleLabel
        X=18
        Y=42
        Text=CPU Load

        [MeterCPUVal]
        Meter=String
        MeterStyle=StyleValue
        MeasureName=MeasureCPU
        X=272
        Y=42
        NumOfDecimals=1
        Text=%1%

        [MeterCPUBar]
        Meter=Bar
        MeasureName=MeasureCPU
        X=18
        Y=60
        W=254
        H=6
        BarColor=#ColorAccent#
        SolidColor=255,255,255,25
        BarOrientation=Horizontal

        [MeterCPUHistogram]
        Meter=Histogram
        MeasureName=MeasureCPU
        X=18
        Y=74
        W=254
        H=36
        PrimaryColor=94,234,212,150
        SolidColor=255,255,255,14
        AntiAlias=1

        [MeterRAMLabel]
        Meter=String
        MeterStyle=StyleLabel
        X=18
        Y=120
        Text=Memory

        [MeterRAMVal]
        Meter=String
        MeterStyle=StyleValue
        MeasureName=MeasureRAM
        X=272
        Y=120
        Percentual=1
        Text=%1%

        [MeterRAMBar]
        Meter=Bar
        MeasureName=MeasureRAM
        X=18
        Y=138
        W=254
        H=6
        BarColor=#ColorAccent2#
        SolidColor=255,255,255,25
        BarOrientation=Horizontal

        [MeterDiskLabel]
        Meter=String
        MeterStyle=StyleLabel
        X=18
        Y=156
        Text=Disk Used (/)

        [MeterDiskVal]
        Meter=String
        MeterStyle=StyleValue
        MeasureName=MeasureDisk
        X=272
        Y=156
        Percentual=1
        Text=%1%

        [MeterDiskBar]
        Meter=Bar
        MeasureName=MeasureDisk
        X=18
        Y=174
        W=254
        H=6
        BarColor=251,191,36,255
        SolidColor=255,255,255,25
        BarOrientation=Horizontal

        [MeterNetLabel]
        Meter=String
        MeterStyle=StyleLabel
        X=18
        Y=196
        MeasureName=MeasureNetIn
        MeasureName2=MeasureNetOut
        AutoScale=1
        Text=↓ %1B/s   ↑ %2B/s
        FontColor=#ColorText#
        """
        try sysINI.write(to: sysDir.appendingPathComponent("SystemPulse.ini"), atomically: true, encoding: .utf8)

        let mediaINI = """
        [Rainmeter]
        Update=1000
        AccurateText=1
        DynamicWindowSize=1

        [Metadata]
        Name=Media & Power Dock
        Author=RainMac Showcase
        Information=Apple Music / Spotify NowPlaying controller with macOS IOKit Battery ring and Trash count.
        Version=1.0

        [Variables]
        @Include=#@#Variables.inc

        [MeasureBattery]
        Measure=Plugin
        Plugin=PowerPlugin
        PowerState=Percent

        [MeasurePowerStatus]
        Measure=Plugin
        Plugin=PowerPlugin
        PowerState=Status

        [MeasureTrack]
        Measure=Plugin
        Plugin=NowPlaying
        PlayerName=Music
        PlayerType=TITLE

        [MeasureArtist]
        Measure=Plugin
        Plugin=NowPlaying
        PlayerName=Music
        PlayerType=ARTIST

        [MeasureProgress]
        Measure=Plugin
        Plugin=NowPlaying
        PlayerName=Music
        PlayerType=PROGRESS

        [MeasureTrash]
        Measure=Plugin
        Plugin=RecycleManager
        RecycleType=COUNT

        [MeterBG]
        Meter=Shape
        X=0
        Y=0
        Shape=Rectangle 0,0,300,136,18 | Fill Color #ColorBG# | StrokeWidth 1.2 | Stroke Color #ColorBorder#

        [MeterBattBG]
        Meter=Roundline
        X=16
        Y=24
        W=72
        H=72
        StartAngle=4.71239
        RotationAngle=6.28318
        LineStart=27
        LineLength=33
        Solid=1
        LineColor=255,255,255,24
        AntiAlias=1

        [MeterBattRing]
        Meter=Roundline
        MeasureName=MeasureBattery
        X=16
        Y=24
        W=72
        H=72
        StartAngle=4.71239
        RotationAngle=6.28318
        LineStart=27
        LineLength=33
        Solid=1
        LineColor=74,222,128,255
        AntiAlias=1

        [MeterBattText]
        Meter=String
        MeasureName=MeasureBattery
        X=52
        Y=51
        FontFace=#FontMono#
        FontSize=13
        FontWeight=700
        FontColor=#ColorText#
        StringAlign=Center
        Text=%1%
        AntiAlias=1

        [MeterBattStatus]
        Meter=String
        MeasureName=MeasurePowerStatus
        X=52
        Y=104
        FontFace=#FontMain#
        FontSize=10
        FontColor=#ColorMuted#
        StringAlign=Center
        AntiAlias=1

        [MeterTrackTitle]
        Meter=String
        MeasureName=MeasureTrack
        X=104
        Y=20
        W=182
        H=22
        ClipString=1
        FontFace=#FontMain#
        FontSize=14
        FontWeight=600
        FontColor=#ColorText#
        AntiAlias=1

        [MeterTrackArtist]
        Meter=String
        MeasureName=MeasureArtist
        X=104
        Y=42
        W=182
        H=18
        ClipString=1
        FontFace=#FontMain#
        FontSize=11
        FontColor=#ColorMuted#
        AntiAlias=1

        [MeterTrackProgress]
        Meter=Bar
        MeasureName=MeasureProgress
        X=104
        Y=68
        W=180
        H=4
        BarColor=#ColorAccent#
        SolidColor=255,255,255,28
        BarOrientation=Horizontal

        [MeterBtnPrev]
        Meter=String
        X=114
        Y=84
        W=40
        H=26
        FontFace=#FontMain#
        FontSize=15
        FontColor=#ColorText#
        Text=⏮
        AntiAlias=1
        LeftMouseUpAction=[!CommandMeasure MeasureTrack "Previous"]

        [MeterBtnPlay]
        Meter=String
        X=164
        Y=84
        W=44
        H=26
        FontFace=#FontMain#
        FontSize=15
        FontColor=#ColorAccent#
        Text=⏯
        AntiAlias=1
        LeftMouseUpAction=[!CommandMeasure MeasureTrack "PlayPause"]

        [MeterBtnNext]
        Meter=String
        X=214
        Y=84
        W=40
        H=26
        FontFace=#FontMain#
        FontSize=15
        FontColor=#ColorText#
        Text=⏭
        AntiAlias=1
        LeftMouseUpAction=[!CommandMeasure MeasureTrack "Next"]

        [MeterTrashInfo]
        Meter=String
        MeasureName=MeasureTrash
        X=284
        Y=108
        FontFace=#FontMono#
        FontSize=10
        FontColor=#ColorMuted#
        StringAlign=Right
        Text=Trash: %1
        AntiAlias=1
        LeftMouseUpAction=[!CommandMeasure MeasureTrash "OpenBin"]
        """
        try mediaINI.write(to: mediaDir.appendingPathComponent("MediaBattery.ini"), atomically: true, encoding: .utf8)

        let infoINI = """
        [Rainmeter]
        Update=5000
        AccurateText=1
        DynamicWindowSize=1

        [Metadata]
        Name=Mac Host & IP Strip
        Author=RainMac Showcase
        Information=Compact desktop pill displaying hostname, user, local IPv4, and quick Finder/Activity Monitor launchers.
        Version=1.0

        [Variables]
        @Include=#@#Variables.inc

        [MeasureHost]
        Measure=Plugin
        Plugin=SysInfo
        SysInfoType=HOST_NAME

        [MeasureIP]
        Measure=Plugin
        Plugin=SysInfo
        SysInfoType=IP_ADDRESS

        [MeasureUser]
        Measure=Plugin
        Plugin=SysInfo
        SysInfoType=USER_NAME

        [MeterPill]
        Meter=Shape
        X=0
        Y=0
        Shape=Rectangle 0,0,320,54,27 | Fill Color #ColorBG# | StrokeWidth 1.2 | Stroke Color #ColorBorder#

        [MeterDot]
        Meter=Shape
        X=16
        Y=21
        Shape=Ellipse 6,6,5,5 | Fill Color 74,222,128,255 | StrokeWidth 0

        [MeterInfoLine]
        Meter=String
        MeasureName=MeasureUser
        MeasureName2=MeasureHost
        X=34
        Y=10
        W=195
        H=18
        ClipString=1
        FontFace=#FontMain#
        FontSize=12
        FontWeight=600
        FontColor=#ColorText#
        Text=%1 @ %2
        AntiAlias=1

        [MeterIPLine]
        Meter=String
        MeasureName=MeasureIP
        X=34
        Y=29
        FontFace=#FontMono#
        FontSize=10
        FontColor=#ColorAccent#
        Text=IP %1
        AntiAlias=1

        [MeterLaunchMonitor]
        Meter=String
        X=246
        Y=17
        W=60
        H=22
        FontFace=#FontMain#
        FontSize=11
        FontWeight=600
        FontColor=#ColorAccent2#
        Text=Activity ↗
        AntiAlias=1
        LeftMouseUpAction=["taskmgr.exe"]
        """
        try infoINI.write(to: infoDir.appendingPathComponent("SysInfoStrip.ini"), atomically: true, encoding: .utf8)

        try archive.createZip(from: stage, to: destinationURL)
        return destinationURL
    }
}
