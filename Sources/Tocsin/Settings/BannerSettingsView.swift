import AppKit
import SwiftUI
import TocsinCore

/// The banner settings (SPEC 10.2): durations, the red blocking timeout and sound, how many show at once, where they
/// go (presets, Place, screen), their size with a live preview, and a color per level. Each change applies at once.
struct BannerSettingsView: View {
    let model: AppModel

    var body: some View {
        let localizer: Localizer = model.localizer
        let banners: BannerSettings = model.settings.banners
        let placer: BannerPlacer = model.placer
        Form {
            Section(localizer.tr("banners.durations")) {
                SecondsField(title: localizer.tr("banners.yellow"), value: seconds(\.yellowSeconds, range: BannerSettings.secondsRange),
                             unit: localizer.tr("banners.seconds"))
                SecondsField(title: localizer.tr("banners.orange"), value: seconds(\.orangeSeconds, range: BannerSettings.secondsRange),
                             unit: localizer.tr("banners.seconds"))
                Text(localizer.tr("banners.durations.hint")).font(.callout).foregroundStyle(.secondary)
                SecondsField(title: localizer.tr("banners.red-timeout"),
                             value: seconds(\.redTimeoutSeconds, range: 0...TocsinCore.Settings.maxRedTimeoutSeconds), unit: localizer.tr("banners.seconds"))
                Text(localizer.tr("banners.red-timeout.hint")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Toggle(localizer.tr("banners.sound"), isOn: Binding(
                        get: { model.settings.redSound },
                        set: { on in model.update { $0.redSound = on } }
                    ))
                    Spacer()
                    Button(localizer.tr("banners.sound.play")) { NSSound(named: "Sosumi")?.play() }
                }
            }
            Section(localizer.tr("banners.stack")) {
                Stepper(value: Binding(
                    get: { model.settings.banners.maxVisible },
                    set: { count in model.update { $0.banners.maxVisible = count.clamped(to: BannerSettings.maxVisibleRange) } }
                ), in: BannerSettingsView.maxVisibleRange) {
                    Text(localizer.tr("banners.max-visible", count: banners.maxVisible, banners.maxVisible))
                }
                Text(localizer.tr("banners.max-visible.hint")).font(.callout).foregroundStyle(.secondary)
            }
            Section(localizer.tr("banners.position")) {
                Picker(localizer.tr("banners.preset"), selection: Binding(
                    get: { model.settings.banners.position },
                    set: { position in model.update { $0.banners.position = position } }
                )) {
                    ForEach(BannerSettings.Position.allCases.filter { $0 != .custom || banners.position == .custom }, id: \.self) { position in
                        Text(positionName(position, localizer: localizer)).tag(position)
                    }
                }
                HStack(spacing: 10) {
                    if placer.isPlacing {
                        Text(localizer.tr("banners.place.hint")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(localizer.tr("banners.place.cancel")) { placer.cancel() }
                        Button(localizer.tr("banners.place.done")) { placer.confirm() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Text(localizer.tr("banners.place.about")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(localizer.tr("banners.place")) { placer.begin() }
                    }
                }
                if NSScreen.screens.count > 1 || banners.screen != nil {
                    Picker(localizer.tr("banners.screen"), selection: Binding(
                        get: { model.settings.banners.screen },
                        set: { name in model.update { $0.banners.screen = name } }
                    )) {
                        Text(localizer.tr("banners.screen.main")).tag(String?.none)
                        ForEach(screenNames(saved: banners.screen), id: \.self) { name in
                            Text(NSScreen.screens.contains { $0.localizedName == name } ? name : localizer.tr("banners.screen.absent", name))
                                .tag(Optional(name))
                        }
                    }
                }
            }
            Section(localizer.tr("banners.size")) {
                SizeSlider(title: localizer.tr("banners.width"), value: size(\.width, range: BannerSettings.widthRange),
                           range: BannerSettings.widthRange)
                SizeSlider(title: localizer.tr("banners.height"), value: size(\.height, range: BannerSettings.heightRange),
                           range: BannerSettings.heightRange)
                BannerPreview(center: placer.samples, banners: banners)
            }
            Section(localizer.tr("banners.colors")) {
                ColorPicker(localizer.tr("level.red"), selection: color(\.red), supportsOpacity: false)
                ColorPicker(localizer.tr("level.orange"), selection: color(\.orange), supportsOpacity: false)
                ColorPicker(localizer.tr("level.yellow"), selection: color(\.yellow), supportsOpacity: false)
                Button(localizer.tr("banners.colors.reset")) {
                    model.update { $0.banners.colors = TocsinCore.Settings.defaults.banners.colors }
                }
                .disabled(banners.colors == TocsinCore.Settings.defaults.banners.colors)
            }
        }
        .formStyle(.grouped)
        .onChange(of: banners.width) { placer.resize() }
        .onChange(of: banners.height) { placer.resize() }
        .onDisappear { placer.cancel() }
    }

    private static let maxVisibleRange: ClosedRange<Int> = BannerSettings.maxVisibleRange

    private func seconds(_ key: WritableKeyPath<BannerSettings, Int>, range: ClosedRange<Int>) -> Binding<Int> {
        Binding(get: { model.settings.banners[keyPath: key] },
                set: { value in model.update { $0.banners[keyPath: key] = value.clamped(to: range) } })
    }

    private func size(_ key: WritableKeyPath<BannerSettings, Int>, range: ClosedRange<Int>) -> Binding<Double> {
        Binding(get: { Double(model.settings.banners[keyPath: key]) },
                set: { value in model.update { $0.banners[keyPath: key] = Int(value.rounded()).clamped(to: range) } })
    }

    private func color(_ key: WritableKeyPath<LevelColors, String>) -> Binding<Color> {
        Binding(get: { Color(hex: model.settings.banners.colors[keyPath: key]) },
                set: { color in
                    guard let hex = color.hexString else { return }
                    model.update { $0.banners.colors[keyPath: key] = hex }
                })
    }

    /// The connected screens, and the saved one if it is not connected now.
    private func screenNames(saved: String?) -> [String] {
        var names: [String] = NSScreen.screens.map(\.localizedName)
        if let saved, !names.contains(saved) { names.append(saved) }
        return names
    }

    private func positionName(_ position: BannerSettings.Position, localizer: Localizer) -> String {
        switch position {
        case .topLeft: localizer.tr("banners.position.top-left")
        case .topCenter: localizer.tr("banners.position.top-center")
        case .topRight: localizer.tr("banners.position.top-right")
        case .bottomLeft: localizer.tr("banners.position.bottom-left")
        case .bottomCenter: localizer.tr("banners.position.bottom-center")
        case .bottomRight: localizer.tr("banners.position.bottom-right")
        case .custom: localizer.tr("banners.position.custom")
        }
    }
}

/// A number of seconds, typed.
private struct SecondsField: View {
    let title: String
    let value: Binding<Int>
    let unit: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}

/// A slider with its value in points.
private struct SizeSlider: View {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Int>

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: value, in: Double(range.lowerBound)...Double(range.upperBound))
                    .frame(minWidth: 220)
                Text(verbatim: "\(Int(value.wrappedValue)) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .trailing)
            }
        }
    }
}

/// The three samples at the chosen size and colors, scaled down when wider than the page.
private struct BannerPreview: View {
    let center: BannerCenter
    let banners: BannerSettings

    private static let maxWidth: Double = 520

    var body: some View {
        let width: Double = Double(banners.width)
        let height: Double = Double(banners.height)
        let scale: Double = min(1, BannerPreview.maxWidth / width)
        let ids: [String] = [BannerPlacer.red, BannerPlacer.orange, BannerPlacer.yellow]
        let total: Double = Double(ids.count) * height + Double(ids.count - 1) * BannerLayout.spacing
        VStack(spacing: BannerLayout.spacing) {
            ForEach(ids, id: \.self) { id in
                BannerView(id: id, center: center).frame(width: width, height: height)
            }
        }
        .allowsHitTesting(false)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: width * scale, height: total * scale, alignment: .topLeading)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

extension Color {
    /// `#RRGGBB` in sRGB, as the settings store colors.
    var hexString: String? {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let parts: [Int] = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()).clamped(to: 0...255) }
        return "#" + parts.map { String(format: "%02X", $0) }.joined()
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
