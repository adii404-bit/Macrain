import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RainMacCore

@MainActor
public final class ManagerViewState: ObservableObject {
    public enum DetailTab: String, CaseIterable {
        case controls = "Widget Controls"
        case compatibility = "Conversion Report"
        case editor = "Live INI Editor"
        case active = "Active Widgets"
    }

    @Published public var selectedTab: DetailTab = .controls
    @Published public var isDropTargeted = false
    @Published public var editedINI: String = ""
    @Published public var showDeleteConfirm = false

    public init() {}
}

public struct ManagerView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var uiState: ManagerViewState

    private var selectedPackage: InstalledPackage? {
        store.packages.first { $0.id == store.selectedPackageId }
    }

    private var selectedSkin: MacSkinEntry? {
        guard let pkg = selectedPackage else { return nil }
        return pkg.manifest.skins.first { $0.relativePath == store.selectedSkinPath }
            ?? pkg.manifest.skins.first
    }

    public init(store: WorkspaceStore, uiState: ManagerViewState) {
        self.store = store
        self.uiState = uiState
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 360)
        } detail: {
            detailArea
        }
        .frame(minWidth: 880, minHeight: 560)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    openImportPanel()
                } label: {
                    Label("Import .rmskin / .macskin", systemImage: "square.and.arrow.down")
                }

                Button {
                    store.generateAndImportSampleSuite()
                } label: {
                    Label("Load Sample .rmskin Suite", systemImage: "sparkles")
                }

                Button {
                    store.refreshAllWidgets()
                } label: {
                    Label("Refresh All", systemImage: "arrow.clockwise")
                }
            }
        }
        .overlay(dropOverlay)
        .onDrop(of: [.fileURL], isTargeted: $uiState.isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .onChange(of: store.selectedSkinPath) { _ in
            reloadEditorText()
        }
        .onChange(of: store.selectedPackageId) { _ in
            reloadEditorText()
        }
        .onAppear {
            reloadEditorText()
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $store.selectedSkinPath) {
                if store.packages.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No Skins Imported Yet")
                            .font(.headline)
                        Text("Drag & drop any Windows Rainmeter `.rmskin` file here to convert it into a native `.macskin` package, or click \"Load Sample .rmskin Suite\" above.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                } else {
                    ForEach(store.packages) { pkg in
                        Section {
                            ForEach(pkg.manifest.skins) { entry in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(store.isWidgetLoaded(packageId: pkg.id, skinRelativePath: entry.relativePath) ? Color.green : Color.secondary.opacity(0.35))
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.displayName)
                                            .font(.system(size: 13, weight: .medium))
                                            .lineLimit(1)
                                        Text(entry.relativePath)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                                .tag(entry.relativePath)
                                .onTapGesture {
                                    store.selectedPackageId = pkg.id
                                    store.selectedSkinPath = entry.relativePath
                                }
                            }
                        } header: {
                            HStack {
                                Image(systemName: "shippingbox.fill")
                                    .foregroundStyle(.teal)
                                Text(pkg.manifest.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                compatibilityBadge(score: pkg.report.score)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()
            HStack(spacing: 8) {
                Circle()
                    .fill(store.activeWidgets.isEmpty ? Color.secondary : Color.green)
                    .frame(width: 8, height: 8)
                Text("\(store.activeWidgets.count) active on desktop")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !store.activeWidgets.isEmpty {
                    Button("Unload All") {
                        store.unloadAllWidgets()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var detailArea: some View {
        VStack(spacing: 0) {
            if let pkg = selectedPackage, let skin = selectedSkin {

                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(skin.displayName)
                                .font(.title2.bold())
                            Text(".macskin v\(pkg.manifest.formatVersion)")
                                .font(.caption.monospaced())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.teal.opacity(0.18))
                                .foregroundStyle(.teal)
                                .clipShape(Capsule())
                        }
                        Text("\(pkg.manifest.name) • Author: \(skin.author) • Converted from \(pkg.manifest.sourceFilename)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Button {
                        exportSelectedPackage(pkg)
                    } label: {
                        Label("Export .macskin", systemImage: "square.and.arrow.up")
                    }

                    let loaded = store.isWidgetLoaded(packageId: pkg.id, skinRelativePath: skin.relativePath)
                    Button {
                        if loaded {
                            store.unloadWidget(widgetId: "\(pkg.id)::\(skin.relativePath)")
                        } else {
                            store.loadWidget(packageId: pkg.id, skinRelativePath: skin.relativePath)
                        }
                    } label: {
                        Label(loaded ? "Unload Widget" : "Load on Desktop", systemImage: loaded ? "xmark.circle" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(loaded ? .red : .teal)
                }
                .padding(16)

                Picker("View", selection: $uiState.selectedTab) {
                    ForEach(ManagerViewState.DetailTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                Divider()

                switch uiState.selectedTab {
                case .controls:
                    widgetControlsTab(pkg: pkg, skin: skin)
                case .compatibility:
                    compatibilityTab(pkg: pkg)
                case .editor:
                    editorTab(pkg: pkg, skin: skin)
                case .active:
                    activeWidgetsTab
                }
            } else {
                emptyOnboardingView
            }

            Divider()
            statusBar
        }
    }

    private func widgetControlsTab(pkg: InstalledPackage, skin: MacSkinEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !skin.information.isEmpty {
                    GroupBox("About This Skin") {
                        Text(skin.information)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }
                }

                if let cfg = store.widgetConfig(packageId: pkg.id, skinRelativePath: skin.relativePath) {
                    GroupBox("Desktop Widget Settings") {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("Z-Position")
                                    .frame(width: 110, alignment: .leading)
                                Picker("", selection: Binding(
                                    get: { cfg.zPosition },
                                    set: { newPos in
                                        var copy = cfg; copy.zPosition = newPos
                                        store.updateWidgetConfig(copy)
                                    }
                                )) {
                                    ForEach(WidgetZPosition.allCases, id: \.self) { pos in
                                        Text(pos.rawValue).tag(pos)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 190)
                                Spacer()
                            }

                            HStack {
                                Text("Opacity")
                                    .frame(width: 110, alignment: .leading)
                                Slider(value: Binding(
                                    get: { cfg.opacity },
                                    set: { val in
                                        var copy = cfg; copy.opacity = val
                                        store.updateWidgetConfig(copy)
                                    }
                                ), in: 0.15...1.0)
                                Text("\(Int(cfg.opacity * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 44, alignment: .trailing)
                            }

                            HStack {
                                Text("Scale")
                                    .frame(width: 110, alignment: .leading)
                                Slider(value: Binding(
                                    get: { cfg.scale },
                                    set: { val in
                                        var copy = cfg; copy.scale = val
                                        store.updateWidgetConfig(copy)
                                    }
                                ), in: 0.5...2.0, step: 0.05)
                                Text("\(Int(cfg.scale * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 44, alignment: .trailing)
                            }

                            HStack(spacing: 24) {
                                Toggle("Draggable", isOn: Binding(
                                    get: { cfg.draggable },
                                    set: { v in var c = cfg; c.draggable = v; store.updateWidgetConfig(c) }
                                ))
                                Toggle("Click-Through", isOn: Binding(
                                    get: { cfg.clickThrough },
                                    set: { v in var c = cfg; c.clickThrough = v; store.updateWidgetConfig(c) }
                                ))
                                Toggle("Snap to Edges", isOn: Binding(
                                    get: { cfg.snapToEdges },
                                    set: { v in var c = cfg; c.snapToEdges = v; store.updateWidgetConfig(c) }
                                ))
                                Toggle("Keep on Screen", isOn: Binding(
                                    get: { cfg.keepOnScreen },
                                    set: { v in var c = cfg; c.keepOnScreen = v; store.updateWidgetConfig(c) }
                                ))
                            }

                            HStack {
                                Text("Coordinates:")
                                    .foregroundStyle(.secondary)
                                Text("X: \(Int(cfg.x)), Y: \(Int(cfg.y))")
                                    .font(.callout.monospacedDigit())
                                Spacer()
                                Text("Tip: Right-click any widget on your desktop for Rainmeter quick controls.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                    }
                } else {
                    GroupBox("Widget Status") {
                        HStack {
                            Image(systemName: "macwindow")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text("This widget is currently unloaded.")
                                    .font(.headline)
                                Text("Click 'Load on Desktop' above to launch it directly onto your macOS desktop.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(10)
                    }
                }

                GroupBox("Portable .macskin Package") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Package ID: \(pkg.manifest.id)")
                                .font(.caption.monospaced())
                            Text("Contains \(pkg.manifest.skins.count) widgets & \(pkg.manifest.resourcePaths.count) bundled resources")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let archiveURL = pkg.exportedArchiveURL {
                            Button("Reveal .macskin in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([archiveURL])
                            }
                        }
                        Button("Delete Package", role: .destructive) {
                            uiState.showDeleteConfirm = true
                        }
                    }
                    .padding(8)
                }
            }
            .padding(16)
        }
        .confirmationDialog("Delete '\(pkg.manifest.name)'?", isPresented: $uiState.showDeleteConfirm) {
            Button("Delete Package", role: .destructive) {
                store.deletePackage(packageId: pkg.id)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func compatibilityTab(pkg: InstalledPackage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    metricCard(title: "Compatibility Score", value: "\(pkg.report.score)%", color: scoreColor(pkg.report.score))
                    metricCard(title: "Converted Measures", value: "\(pkg.report.totalMeasures)", color: .teal)
                    metricCard(title: "Converted Meters", value: "\(pkg.report.totalMeters)", color: .indigo)
                    metricCard(title: "Translations", value: "\(pkg.report.items.count)", color: .orange)
                }

                if pkg.report.items.isEmpty {
                    Text("No Windows-specific adjustments were needed — 100% pure cross-platform Rainmeter syntax!")
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                } else {
                    ForEach(pkg.report.items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: icon(for: item.severity))
                                .foregroundStyle(color(for: item.severity))
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text("[\(item.section)]")
                                        .font(.caption.monospaced().bold())
                                    Text(item.skinPath)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.message)
                                    .font(.callout)
                                if let translation = item.translation {
                                    Text("→ \(translation)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.teal)
                                }
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(16)
        }
    }

    private func editorTab(pkg: InstalledPackage, skin: MacSkinEntry) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(skin.relativePath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Revert") {
                    reloadEditorText()
                }
                Button("Save & Hot-Reload Widget") {
                    store.saveEditedINI(packageId: pkg.id, skinRelativePath: skin.relativePath, content: uiState.editedINI)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            TextEditor(text: $uiState.editedINI)
                .font(.system(size: 12, design: .monospaced))
                .padding(8)
        }
    }

    private var activeWidgetsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if store.activeWidgets.isEmpty {
                    Text("No widgets are currently running on your desktop.")
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    ForEach(Array(store.activeWidgets.values).sorted(by: { $0.id < $1.id })) { cfg in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cfg.skinRelativePath)
                                    .font(.headline)
                                Text("Position: \(cfg.zPosition.rawValue) • (\(Int(cfg.x)), \(Int(cfg.y))) • Opacity \(Int(cfg.opacity * 100))% • Scale \(Int(cfg.scale * 100))%")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if cfg.clickThrough {
                                Button("Disable Click-Through") {
                                    var updated = cfg; updated.clickThrough = false
                                    store.updateWidgetConfig(updated)
                                }
                            }
                            Button("Unload", role: .destructive) {
                                store.unloadWidget(widgetId: cfg.id)
                            }
                        }
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(16)
        }
    }

    private var emptyOnboardingView: some View {
        VStack(spacing: 18) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 52))
                .foregroundStyle(.teal)
            Text("Macrain — Rainmeter Engine for macOS")
                .font(.title.bold())
            Text("Import any Windows `.rmskin` package to automatically convert it into a portable `.macskin` bundle with live macOS CPU, GPU, RAM, Disk, Network, Battery, Media, Lua Script, Audio FFT, Clock, and WebParser widgets.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 480)

            HStack(spacing: 12) {
                Button {
                    openImportPanel()
                } label: {
                    Label("Import .rmskin or .macskin", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .controlSize(.large)

                Button {
                    store.generateAndImportSampleSuite()
                } label: {
                    Label("Try Built-In Sample .rmskin Suite", systemImage: "sparkles")
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var statusBar: some View {
        HStack {
            if let err = store.lastError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.teal)
                Text(store.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var dropOverlay: some View {
        Group {
            if uiState.isDropTargeted {
                ZStack {
                    Color.teal.opacity(0.16)
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(.teal)
                        Text("Drop .rmskin or .macskin to Convert & Install")
                            .font(.title2.bold())
                    }
                    .padding(32)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .ignoresSafeArea()
            }
        }
    }

    private func metricCard(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func compatibilityBadge(score: Int) -> some View {
        Text("\(score)%")
            .font(.caption2.bold().monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(scoreColor(score).opacity(0.18))
            .foregroundStyle(scoreColor(score))
            .clipShape(Capsule())
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 85 { return .green }
        if score >= 60 { return .orange }
        return .red
    }

    private func icon(for severity: CompatibilityItem.Severity) -> String {
        switch severity {
        case .mapped: return "checkmark.seal.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .unsupported: return "xmark.octagon.fill"
        }
    }

    private func color(for severity: CompatibilityItem.Severity) -> Color {
        switch severity {
        case .mapped: return .green
        case .warning: return .orange
        case .unsupported: return .red
        }
    }

    private func reloadEditorText() {
        guard let pkgId = store.selectedPackageId, let skinPath = store.selectedSkinPath else {
            uiState.editedINI = ""
            return
        }
        uiState.editedINI = store.loadSourceINI(packageId: pkgId, skinRelativePath: skinPath)
    }

    private func openImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Rainmeter .rmskin, .macskin, Skin Folder, or .ini"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                store.importFile(at: url)
            }
        }
    }

    private func exportSelectedPackage(_ pkg: InstalledPackage) {
        let panel = NSSavePanel()
        panel.title = "Export Portable .macskin Package"
        panel.nameFieldStringValue = "\(pkg.manifest.name.replacingOccurrences(of: " ", with: "_")).macskin"
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try store.exportMacSkin(packageId: pkg.id, to: dest)
            } catch {
                store.lastError = error.localizedDescription
            }
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in
                        store.importFile(at: url)
                    }
                }
            }
        }
        return handled
    }
}
