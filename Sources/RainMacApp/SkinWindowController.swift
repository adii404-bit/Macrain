import AppKit
import Foundation
import RainMacCore

public protocol SkinWindowControllerDelegate: AnyObject {
    func skinWindowDidUpdateConfig(_ config: ActiveWidgetConfig)
    func skinWindowDidRequestUnload(widgetId: String)
    func skinWindowDidRequestOpenManager(packageId: String, skinPath: String)
    func skinWindowDidRequestActivate(packageId: String, relativePath: String)
    func skinWindowDidRequestToggle(packageId: String, relativePath: String)
    func skinWindowDidRequestRefresh(packageId: String, selfWidgetId: String, targetConfig: String?)
    func skinWindowDidRequestWriteKeyValue(
        packageId: String,
        selfSkinPath: String,
        section: String,
        key: String,
        value: String,
        filePath: String?
    )
}

public final class SkinWindowController: NSObject, SkinCanvasViewDelegate, SkinBangHostDelegate {
    public var config: ActiveWidgetConfig
    public let packageDirectory: URL
    public let runtime: SkinRuntime
    public weak var delegate: SkinWindowControllerDelegate?

    private let window: NSWindow
    private let containerView: NSView
    private let blurView: NSVisualEffectView
    private let canvasView: SkinCanvasView
    private var updateTimer: Timer?
    private var activeColorPickerTarget: (varName: String, fileName: String?, refreshConfig: String?)?

    public init(
        config: ActiveWidgetConfig,
        document: SkinDocument,
        packageDirectory: URL
    ) {
        self.config = config
        self.packageDirectory = packageDirectory
        self.runtime = SkinRuntime(document: document, packageDirectory: packageDirectory)
        self.containerView = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        self.blurView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        self.canvasView = SkinCanvasView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))

        self.window = NSWindow(
            contentRect: NSRect(x: config.x, y: config.y, width: 240, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        super.init()

        FontLoader.shared.registerPackageFonts(in: packageDirectory)

        blurView.blendingMode = .behindWindow
        blurView.material = .hudWindow
        blurView.state = .active
        blurView.wantsLayer = true
        blurView.layer?.cornerRadius = 12
        blurView.layer?.masksToBounds = true
        blurView.isHidden = true
        blurView.autoresizingMask = [.width, .height]
        canvasView.autoresizingMask = [.width, .height]
        containerView.addSubview(blurView)
        containerView.addSubview(canvasView)

        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentView = containerView
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        canvasView.runtime = runtime
        canvasView.canvasDelegate = self
        runtime.hostDelegate = self
        runtime.metricsProvider = canvasView
        runtime.wallpaperPathProvider = {
            if let screen = NSScreen.main {
                return NSWorkspace.shared.desktopImageURL(for: screen)?.path
            }
            return nil
        }

        runtime.onFrameUpdated = { [weak self] renderFrame in
            self?.applyRenderFrame(renderFrame)
        }

        applyWindowSettings()
    }

    public func start() {
        runtime.startInitialTick()
        window.orderFront(nil)
        startTimer()
    }

    public func stop() {
        updateTimer?.invalidate()
        updateTimer = nil
        window.orderOut(nil)
        window.close()
    }

    public func applyConfig(_ newConfig: ActiveWidgetConfig) {
        self.config = newConfig
        applyWindowSettings()
        applyRenderFrame(runtime.latestFrame)
    }

    private func startTimer() {
        updateTimer?.invalidate()
        updateTimer = nil

        guard !runtime.document.isStaticUpdate else { return }
        let interval = max(0.05, Double(runtime.document.updateIntervalMs) / 1000.0)
        updateTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.runtime.tickUpdate()
        }
        if let timer = updateTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func applyWindowSettings() {
        window.level = windowLevel(for: config.zPosition)
        window.alphaValue = CGFloat(config.opacity)
        window.ignoresMouseEvents = config.clickThrough
        canvasView.isDraggable = config.draggable
        canvasView.renderScale = CGFloat(config.scale)
    }

    private func windowLevel(for zPos: WidgetZPosition) -> NSWindow.Level {
        switch zPos {
        case .onDesktop:
            return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .bottom:
            return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) - 1)
        case .normal:
            return .normal
        case .stayTopmost:
            return .floating
        }
    }

    private func applyRenderFrame(_ renderFrame: SkinRenderFrame) {
        let scaledW = max(24, ceil(renderFrame.size.width * CGFloat(config.scale)))
        let scaledH = max(24, ceil(renderFrame.size.height * CGFloat(config.scale)))
        let currentFrame = window.frame
        if abs(currentFrame.width - scaledW) > 1 || abs(currentFrame.height - scaledH) > 1 {

            let topY = currentFrame.maxY
            let newRect = NSRect(x: currentFrame.origin.x, y: topY - scaledH, width: scaledW, height: scaledH)
            window.setFrame(newRect, display: true)
            containerView.frame = NSRect(origin: .zero, size: newRect.size)
            blurView.frame = NSRect(origin: .zero, size: newRect.size)
            canvasView.frame = NSRect(origin: .zero, size: newRect.size)
        }
        blurView.isHidden = !renderFrame.frostedGlass
        canvasView.updateFrame(renderFrame)
    }

    public func canvasDidRequestDragWindow(by delta: CGPoint) {
        var newOrigin = CGPoint(x: window.frame.origin.x + delta.x, y: window.frame.origin.y + delta.y)

        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            let w = window.frame.width
            let h = window.frame.height

            if config.snapToEdges {
                let snap: CGFloat = 12
                if abs(newOrigin.x - visible.minX) < snap { newOrigin.x = visible.minX }
                if abs((newOrigin.x + w) - visible.maxX) < snap { newOrigin.x = visible.maxX - w }
                if abs(newOrigin.y - visible.minY) < snap { newOrigin.y = visible.minY }
                if abs((newOrigin.y + h) - visible.maxY) < snap { newOrigin.y = visible.maxY - h }
            }

            if config.keepOnScreen {
                newOrigin.x = max(visible.minX, min(visible.maxX - w, newOrigin.x))
                newOrigin.y = max(visible.minY, min(visible.maxY - h, newOrigin.y))
            }
        }

        window.setFrameOrigin(newOrigin)
        config.x = Double(newOrigin.x)
        config.y = Double(newOrigin.y)
    }

    public func canvasDidFinishDraggingWindow() {
        delegate?.skinWindowDidUpdateConfig(config)
    }

    public func canvasContextMenu() -> NSMenu {
        let menu = NSMenu(title: runtime.document.name)

        let titleItem = NSMenuItem(title: runtime.document.name, action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh Skin", action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let manageItem = NSMenuItem(title: "Inspect & Edit in Macrain...", action: #selector(menuOpenManager), keyEquivalent: "")
        manageItem.target = self
        menu.addItem(manageItem)

        menu.addItem(.separator())

        let settingsMenu = NSMenu(title: "Settings")
        settingsMenu.addItem(makeToggleItem("Draggable", on: config.draggable, action: #selector(toggleDraggable)))
        settingsMenu.addItem(makeToggleItem("Click Through", on: config.clickThrough, action: #selector(toggleClickThrough)))
        settingsMenu.addItem(makeToggleItem("Snap to Edges", on: config.snapToEdges, action: #selector(toggleSnap)))
        settingsMenu.addItem(makeToggleItem("Keep on Screen", on: config.keepOnScreen, action: #selector(toggleKeepOnScreen)))

        let posMenu = NSMenu(title: "Position")
        for pos in WidgetZPosition.allCases {
            let item = NSMenuItem(title: pos.rawValue, action: #selector(selectPosition(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pos.rawValue
            item.state = (config.zPosition == pos) ? .on : .off
            posMenu.addItem(item)
        }
        let posParent = NSMenuItem(title: "Position", action: nil, keyEquivalent: "")
        posParent.submenu = posMenu
        settingsMenu.addItem(.separator())
        settingsMenu.addItem(posParent)

        let alphaMenu = NSMenu(title: "Transparency")
        for pct in [100, 90, 80, 70, 50, 30] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(selectOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            item.state = abs(config.opacity * 100.0 - Double(pct)) < 4 ? .on : .off
            alphaMenu.addItem(item)
        }
        let alphaParent = NSMenuItem(title: "Transparency", action: nil, keyEquivalent: "")
        alphaParent.submenu = alphaMenu
        settingsMenu.addItem(alphaParent)

        let scaleMenu = NSMenu(title: "Scale")
        for pct in [75, 100, 125, 150] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(selectScale(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            item.state = abs(config.scale * 100.0 - Double(pct)) < 4 ? .on : .off
            scaleMenu.addItem(item)
        }
        let scaleParent = NSMenuItem(title: "Scale", action: nil, keyEquivalent: "")
        scaleParent.submenu = scaleMenu
        settingsMenu.addItem(scaleParent)

        let settingsParent = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settingsParent.submenu = settingsMenu
        menu.addItem(settingsParent)

        menu.addItem(.separator())

        let unloadItem = NSMenuItem(title: "Unload Skin", action: #selector(menuUnload), keyEquivalent: "")
        unloadItem.target = self
        menu.addItem(unloadItem)

        return menu
    }

    private func makeToggleItem(_ title: String, on: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func menuRefresh() {
        runtime.startInitialTick()
    }

    @objc private func menuOpenManager() {
        delegate?.skinWindowDidRequestOpenManager(packageId: config.packageId, skinPath: config.skinRelativePath)
    }

    @objc private func toggleDraggable() {
        config.draggable.toggle()
        applyWindowSettings()
        delegate?.skinWindowDidUpdateConfig(config)
    }

    @objc private func toggleClickThrough() {
        config.clickThrough.toggle()
        applyWindowSettings()
        delegate?.skinWindowDidUpdateConfig(config)
    }

    @objc private func toggleSnap() {
        config.snapToEdges.toggle()
        delegate?.skinWindowDidUpdateConfig(config)
    }

    @objc private func toggleKeepOnScreen() {
        config.keepOnScreen.toggle()
        delegate?.skinWindowDidUpdateConfig(config)
    }

    @objc private func selectPosition(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let pos = WidgetZPosition(rawValue: raw) {
            config.zPosition = pos
            applyWindowSettings()
            delegate?.skinWindowDidUpdateConfig(config)
        }
    }

    @objc private func selectOpacity(_ sender: NSMenuItem) {
        config.opacity = Double(sender.tag) / 100.0
        applyWindowSettings()
        delegate?.skinWindowDidUpdateConfig(config)
    }

    @objc private func selectScale(_ sender: NSMenuItem) {
        config.scale = Double(sender.tag) / 100.0
        applyWindowSettings()
        applyRenderFrame(runtime.latestFrame)
        delegate?.skinWindowDidUpdateConfig(config)
    }

    @objc private func menuUnload() {
        delegate?.skinWindowDidRequestUnload(widgetId: config.id)
    }

    public func skinDidRequestRefresh(targetConfig: String?) {
        if let target = targetConfig, !target.isEmpty {
            delegate?.skinWindowDidRequestRefresh(packageId: config.packageId, selfWidgetId: config.id, targetConfig: target)
        } else {
            delegate?.skinWindowDidRequestRefresh(packageId: config.packageId, selfWidgetId: config.id, targetConfig: nil)
        }
    }

    public func skinDidRequestWriteKeyValue(section: String, key: String, value: String, filePath: String?) {
        delegate?.skinWindowDidRequestWriteKeyValue(
            packageId: config.packageId,
            selfSkinPath: config.skinRelativePath,
            section: section,
            key: key,
            value: value,
            filePath: filePath
        )
    }

    public func skinDidRequestInputText(prompt: String, defaultValue: String, completion: @escaping (String?) -> Void) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = prompt
            alert.informativeText = "Enter a new value and press OK (or Return):"
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.stringValue = defaultValue
            alert.accessoryView = field
            alert.window.initialFirstResponder = field

            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                completion(field.stringValue)
            } else {
                completion(nil)
            }
        }
    }

    public func skinDidRequestMove(x: Double, y: Double) {
        config.x = x
        config.y = y
        window.setFrameOrigin(CGPoint(x: x, y: y))
        delegate?.skinWindowDidUpdateConfig(config)
    }

    public func skinDidRequestOpacity(_ opacity: Double) {
        config.opacity = opacity
        applyWindowSettings()
        delegate?.skinWindowDidUpdateConfig(config)
    }

    public func skinDidRequestActivateConfig(_ configPath: String) {
        delegate?.skinWindowDidRequestActivate(packageId: config.packageId, relativePath: configPath)
    }

    public func skinDidRequestDeactivateConfig(_ configPath: String) {
        delegate?.skinWindowDidRequestUnload(widgetId: config.id)
    }

    public func skinDidRequestToggleConfig(_ configPath: String) {
        delegate?.skinWindowDidRequestToggle(packageId: config.packageId, relativePath: configPath)
    }

    public func skinDidRequestOpenTarget(_ target: String) {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.lowercased().contains("rainrgb4.exe") {
            launchNativeColorPicker(forRainRGBCommand: trimmed)
            return
        }

        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("x-apple.systempreferences:") {
            if let url = URL(string: trimmed) {
                NSWorkspace.shared.open(url)
            }
            return
        }
        if trimmed.hasPrefix("open ") {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-c", trimmed]
            try? proc.run()
            return
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
    }

    private func launchNativeColorPicker(forRainRGBCommand command: String) {
        func extractParam(_ key: String) -> String? {
            let pattern = #"(?i)"# + key + #"=(?:\"([^\"]+)\"|([^\s]+))"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)) else {
                return nil
            }
            let ns = command as NSString
            if m.range(at: 1).location != NSNotFound { return ns.substring(with: m.range(at: 1)) }
            if m.range(at: 2).location != NSNotFound { return ns.substring(with: m.range(at: 2)) }
            return nil
        }

        guard let varName = extractParam("VarName") else { return }
        let fileName = extractParam("FileName")
        let refreshCfg = extractParam("RefreshConfig")
        activeColorPickerTarget = (varName, fileName, refreshCfg)

        DispatchQueue.main.async {
            let panel = NSColorPanel.shared
            panel.showsAlpha = true
            panel.setTarget(self)
            panel.setAction(#selector(self.colorPanelDidChange(_:)))
            if let currentRaw = self.runtime.luaGetVariable(varName),
               let currentColor = RMColor.parse(currentRaw) {
                panel.color = NSColor(calibratedRed: currentColor.r, green: currentColor.g, blue: currentColor.b, alpha: currentColor.a)
            }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func colorPanelDidChange(_ sender: NSColorPanel) {
        guard let target = activeColorPickerTarget,
              let rgb = sender.color.usingColorSpace(.sRGB) else { return }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        let a = Int((rgb.alphaComponent * 255).rounded())
        let valueStr = a < 255 ? "\(r),\(g),\(b),\(a)" : "\(r),\(g),\(b)"

        delegate?.skinWindowDidRequestWriteKeyValue(
            packageId: config.packageId,
            selfSkinPath: config.skinRelativePath,
            section: "Variables",
            key: target.varName,
            value: valueStr,
            filePath: target.fileName
        )
        delegate?.skinWindowDidRequestRefresh(
            packageId: config.packageId,
            selfWidgetId: config.id,
            targetConfig: target.refreshConfig ?? "*"
        )
    }
}
