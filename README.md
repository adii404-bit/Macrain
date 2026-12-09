# Macrain — Rainmeter `.rmskin` Converter & Native macOS Widget Engine

**Macrain** is a native macOS desktop widget application (Swift / AppKit / SwiftUI / CoreGraphics / Accelerate) that imports Windows Rainmeter **`.rmskin`** packages, converts them into portable **`.macskin`** packages, and renders them directly on your macOS desktop with deep Rainmeter compatibility.

## Quick Start

1. Build `Macrain.app`:
   ```zsh
   ./scripts/build_app.sh
   ```
2. Launch the app:
   ```zsh
   open Macrain.app
   ```
3. Inside **Macrain Manager**:
   - Drag & drop any `.rmskin` file (or click **Import .rmskin / .macskin**) to convert it to `.macskin` and launch its widgets.
   - Or click **Load Sample .rmskin Suite** to generate a real multi-widget `AuroraGlassSuite.rmskin`, convert it into `Aurora_Glass_Suite.macskin`, and run 4 live widgets on your desktop.

## Portable `.macskin` File Format

When Macrain imports an `.rmskin` archive (or skin folder / `.ini`), it creates a self-contained portable `.macskin` ZIP package containing:
- `manifest.json` — Package metadata, widget catalog, default skins, compatibility score
- `compatibility.json` — Detailed Windows-to-macOS translation report
- `skins/*.json` — Pre-parsed and macOS-translated Rainmeter skin documents
- `source/*.ini` — Normalized UTF-8 INI source files for live hot-reload editing
- `resources/` — Bundled `@Resources`, images, custom `.ttf`/`.otf` fonts, and Lua scripts

## Supported Rainmeter Engine Capabilities

- **Embedded Lua 5.1 Engine (`Measure=Script`)**: Executes `Initialize()`, `Update()`, `GetStringValue()`, `SKIN:Bang`, `SKIN:GetVariable`, `SKIN:GetMeasure`, `SKIN:GetMeter`, `SKIN:ReplaceVariables`, `SKIN:ParseFormula`, `SELF:GetOption`, and `!CommandMeasure` Lua calls.
- **Measures & Native macOS Plugin Bridges**:
  - `Time`, `CPU`, `PhysicalMemory`/`SwapMemory`, `FreeDiskSpace` (auto-mapping `C:` → `/` and `D:`/`E:` → `/Volumes/*`), `NetIn`/`NetOut`/`NetTotal`, `Uptime`, `Calc`, `String`, `Loop`
  - `WebParser` with full PCRE `(?U)` ungreedy translation, chained multi-level parent/child RegExps, `DecodeCodePoints=1`, and custom `UserAgent`
  - `UsageMonitor` (CPU/GPU/RAM/Disk), `MSIAfterburner` (Apple Silicon / Metal `IOAccelerator` GPU %), `PowerPlugin` (IOKit Battery), `NowPlaying` / `WebNowPlaying` (Apple Music & Spotify + track seeking), `Win7AudioPlugin` (macOS System Volume), `AudioLevel` (Accelerate `vDSP` FFT + reactive fallback), `RecycleManager` (`~/.Trash`), `InputText` (native macOS input prompts), `FileView`, `Chameleon` (active wallpaper palette), `FrostedGlass` (`NSVisualEffectView` vibrancy blur), `RunCommand`, `ActionTimer`, `Process`, and `RainRGB4.exe` → native `NSColorPanel` color picker.
- **Meters & Windows Typography Parity**:
  - `String` (bundled `@Resources/Fonts` loader, 96-DPI scaling, Windows `OS/2` vs `hhea` vertical baseline compensation, vertical centering in fixed `H`, `InlineSetting` / `InlinePattern` `CharacterSpacing`, `Size`, `Color`, `Weight`, `Face`, `Case`, `Shadow`)
  - `Shape` (`Rectangle` incl. negative width/height, `Ellipse`, `Line`, `Arc`, `Curve`, `Path`, `Combine`, `LinearGradient`, `RadialGradient`, `StrokeDashes`, `Offset`, `Rotate`, `Scale`)
  - `Image` (`ImageTint` RGB multiply, `ImageCrop`, `ImageFlip`, `Greyscale`, `MaskImageName`, `Tile`, `PreserveAspectRatio=1/2`, `Path` + `MeasureName`), `Container` clipping, `Bar`, `Roundline`, `Histogram`, `Line`, `Rotator`, `Bitmap`, and 9-slice `Background`.

REMEMBER, SOME SKINS MIGHT NOT WORK BECAUSE OF UNFIXABLE COMPATIBILITY ISSUES !!!!