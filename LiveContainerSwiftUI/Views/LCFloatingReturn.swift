//
//  LCFloatingReturn.swift
//  Built-in floating return button: preferences, settings page and the
//  optional host-UI overlay. The guest-side button lives in
//  LiveContainer/LCFloatingReturn.m (LiveContainerShared, installed from
//  invokeAppMain — no TweakLoader injection) and reads the same keys.
//

import SwiftUI

enum LCFloatingReturnPrefs {
    static let enabledKey = "LCFloatingReturnEnabled"
    static let showInHostKey = "LCFloatingReturnShowInHost"
    static let styleKey = "LCFloatingReturnStyle"
    static let appearanceKey = "LCFloatingReturnAppearance"
    static let scaleKey = "LCFloatingReturnScale"
    static let opacityKey = "LCFloatingReturnOpacity"
    static let rightSideKey = "LCFloatingReturnRightSide"
    static let yRatioKey = "LCFloatingReturnYRatio"
    static let hiddenAppsKey = "LCFloatingReturnHiddenApps"

    static func resetToDefaults() {
        let defaults = LCUtils.appGroupUserDefault
        for key in [enabledKey, showInHostKey, styleKey, appearanceKey,
                    scaleKey, opacityKey, rightSideKey, yRatioKey, hiddenAppsKey] {
            defaults.removeObject(forKey: key)
        }
    }
}

enum LCFloatingReturnStyle: Int, CaseIterable, Identifiable {
    case capsule = 0
    case droplet = 1
    case circle = 2
    var id: Int { rawValue }
    var displayName: String {
        switch self {
        case .capsule: return "lc.floatingReturn.style.capsule".loc
        case .droplet: return "lc.floatingReturn.style.droplet".loc
        case .circle: return "lc.floatingReturn.style.circle".loc
        }
    }
    func size(scale: Double) -> CGSize {
        switch self {
        case .capsule: return CGSize(width: (22 * scale).rounded(), height: (66 * scale).rounded())
        case .droplet: return CGSize(width: (30 * scale).rounded(), height: (54 * scale).rounded())
        case .circle: return CGSize(width: (46 * scale).rounded(), height: (46 * scale).rounded())
        }
    }
    var edgeMargin: CGFloat {
        switch self {
        case .capsule: return 5
        case .droplet: return 0
        case .circle: return 10
        }
    }
}

enum LCFloatingReturnAppearance: Int, CaseIterable, Identifiable {
    case system = 0
    case light = 1
    case dark = 2
    var id: Int { rawValue }
    var displayName: String {
        switch self {
        case .system: return "lc.floatingReturn.appearance.system".loc
        case .light: return "lc.floatingReturn.appearance.light".loc
        case .dark: return "lc.floatingReturn.appearance.dark".loc
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// The button's visual, shared by the settings preview and the host overlay
/// and matched by the guest-side UIKit implementation: chrome material,
/// continuous corners, hairline border, soft shadow.
struct LCFloatingReturnButtonView: View {
    let style: LCFloatingReturnStyle
    let scale: Double
    let rightSide: Bool

    var body: some View {
        let size = style.size(scale: scale)
        let cornerRadius = style == .droplet ? size.width * 0.62 : size.width * 0.5
        let icon = Image(systemName: style == .circle ? "house.fill"
                          : (rightSide ? "chevron.left" : "chevron.right"))
            .font(.system(size: min(27, max(10, (style == .circle ? 19 : 13) * scale)),
                          weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size.width, height: size.height)
        Group {
            if #available(iOS 16.0, *) {
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: style == .droplet && !rightSide ? 0 : cornerRadius,
                    bottomLeadingRadius: style == .droplet && !rightSide ? 0 : cornerRadius,
                    bottomTrailingRadius: style == .droplet && rightSide ? 0 : cornerRadius,
                    topTrailingRadius: style == .droplet && rightSide ? 0 : cornerRadius,
                    style: .continuous
                )
                icon
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(shape.stroke(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5))
                    .contentShape(shape)
            } else {
                // iOS 15 has no uneven corners; the droplet falls back to
                // a fully rounded capsule there.
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                icon
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(shape.stroke(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5))
                    .contentShape(shape)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }
}

// MARK: - Host UI overlay

/// Optional button over LiveContainer's own UI (off by default). Tap goes
/// to the apps tab; drag repositions and snaps to an edge, sharing the
/// position with the guest-side button.
struct LCFloatingReturnHostOverlay: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage(LCFloatingReturnPrefs.enabledKey, store: LCUtils.appGroupUserDefault)
    private var enabled = true
    @AppStorage(LCFloatingReturnPrefs.showInHostKey, store: LCUtils.appGroupUserDefault)
    private var showInHost = false
    @AppStorage(LCFloatingReturnPrefs.styleKey, store: LCUtils.appGroupUserDefault)
    private var styleRaw = 0
    @AppStorage(LCFloatingReturnPrefs.appearanceKey, store: LCUtils.appGroupUserDefault)
    private var appearanceRaw = 0
    @AppStorage(LCFloatingReturnPrefs.scaleKey, store: LCUtils.appGroupUserDefault)
    private var scale = 1.0
    @AppStorage(LCFloatingReturnPrefs.opacityKey, store: LCUtils.appGroupUserDefault)
    private var opacity = 0.78
    @AppStorage(LCFloatingReturnPrefs.rightSideKey, store: LCUtils.appGroupUserDefault)
    private var rightSide = true
    @AppStorage(LCFloatingReturnPrefs.yRatioKey, store: LCUtils.appGroupUserDefault)
    private var yRatio = 0.48

    @State private var dragOffset: CGSize = .zero
    @State private var dragging = false

    var body: some View {
        if enabled && showInHost {
            GeometryReader { geometry in
                let style = LCFloatingReturnStyle(rawValue: styleRaw) ?? .capsule
                let size = style.size(scale: scale)
                let margin = style.edgeMargin
                let x = rightSide
                    ? geometry.size.width - size.width / 2 - margin
                    : size.width / 2 + margin
                let minY = geometry.safeAreaInsets.top + size.height / 2 + 12
                let maxY = max(minY, geometry.size.height
                               - geometry.safeAreaInsets.bottom - size.height / 2 - 12)
                let y = min(max(geometry.size.height * yRatio, minY), maxY)
                LCFloatingReturnButtonView(style: style, scale: scale, rightSide: rightSide)
                    .opacity(opacity)
                    .environment(\.colorScheme,
                                 (LCFloatingReturnAppearance(rawValue: appearanceRaw) ?? .system)
                                    .colorScheme ?? colorScheme)
                    .position(x: x + dragOffset.width, y: y + dragOffset.height)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if hypot(value.translation.width, value.translation.height) > 8 {
                                    dragging = true
                                }
                                if dragging {
                                    dragOffset = value.translation
                                }
                            }
                            .onEnded { value in
                                if dragging {
                                    let centerX = x + value.translation.width
                                    rightSide = centerX >= geometry.size.width / 2
                                    yRatio = min(0.92, max(0.08,
                                        (y + value.translation.height) / geometry.size.height))
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                        dragOffset = .zero
                                    }
                                } else {
                                    sharedModel.selectedTab = .apps
                                }
                                dragging = false
                            }
                    )
            }
            .ignoresSafeArea()
        }
    }

    @Environment(\.colorScheme) private var colorScheme
}

// MARK: - Settings page

struct LCFloatingReturnSettingsView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage(LCFloatingReturnPrefs.enabledKey, store: LCUtils.appGroupUserDefault)
    private var enabled = true
    @AppStorage(LCFloatingReturnPrefs.showInHostKey, store: LCUtils.appGroupUserDefault)
    private var showInHost = false
    @AppStorage(LCFloatingReturnPrefs.styleKey, store: LCUtils.appGroupUserDefault)
    private var styleRaw = 0
    @AppStorage(LCFloatingReturnPrefs.appearanceKey, store: LCUtils.appGroupUserDefault)
    private var appearanceRaw = 0
    @AppStorage(LCFloatingReturnPrefs.scaleKey, store: LCUtils.appGroupUserDefault)
    private var scale = 1.0
    @AppStorage(LCFloatingReturnPrefs.opacityKey, store: LCUtils.appGroupUserDefault)
    private var opacity = 0.78
    @AppStorage(LCFloatingReturnPrefs.rightSideKey, store: LCUtils.appGroupUserDefault)
    private var rightSide = true
    @State private var hiddenApps: Set<String> = []
    @State private var showResetConfirmation = false

    private var style: LCFloatingReturnStyle {
        LCFloatingReturnStyle(rawValue: styleRaw) ?? .capsule
    }
    private var appearance: LCFloatingReturnAppearance {
        LCFloatingReturnAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    Text("lc.floatingReturn.enabled".loc)
                }
                Toggle(isOn: $showInHost) {
                    Text("lc.floatingReturn.showInHost".loc)
                }
                .disabled(!enabled)
            } footer: {
                Text("lc.floatingReturn.desc".loc)
            }

            Section {
                HStack {
                    Spacer()
                    LCFloatingReturnButtonView(style: style, scale: scale, rightSide: rightSide)
                        .opacity(opacity)
                        .environment(\.colorScheme, appearance.colorScheme ?? colorScheme)
                    Spacer()
                }
                .listRowBackground(Color.clear)
                Picker(selection: $styleRaw) {
                    ForEach(LCFloatingReturnStyle.allCases) { style in
                        Text(style.displayName).tag(style.rawValue)
                    }
                } label: {
                    Text("lc.floatingReturn.style".loc)
                }
                .pickerStyle(.segmented)
                Picker(selection: $appearanceRaw) {
                    ForEach(LCFloatingReturnAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance.rawValue)
                    }
                } label: {
                    Text("lc.floatingReturn.appearance".loc)
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("lc.floatingReturn.size".loc)
                    Slider(value: $scale, in: 0.6...1.8)
                    Text(String(format: "%.2fx", scale))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Text("lc.floatingReturn.opacity".loc)
                    Slider(value: $opacity, in: 0.25...1.0)
                    Text("\(Int((opacity * 100).rounded()))%")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            } header: {
                Text("lc.floatingReturn.appearanceSection".loc)
            }
            .disabled(!enabled)

            Section {
                ForEach(visibleApps, id: \.appInfo.relativeBundlePath) { model in
                    Toggle(isOn: visibilityBinding(for: model)) {
                        Text(model.displayName)
                    }
                }
            } header: {
                Text("lc.floatingReturn.perApp".loc)
            } footer: {
                Text("lc.floatingReturn.perAppDesc".loc)
            }
            .disabled(!enabled)

            Section {
                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Text("lc.floatingReturn.reset".loc)
                }
            }
        }
        .navigationTitle("lc.floatingReturn.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadHiddenApps() }
        .confirmationDialog("lc.floatingReturn.resetConfirm".loc,
                            isPresented: $showResetConfirmation,
                            titleVisibility: .visible) {
            Button("lc.floatingReturn.reset".loc, role: .destructive) {
                LCFloatingReturnPrefs.resetToDefaults()
                // Removing keys does not refresh @AppStorage in place, so
                // mirror the defaults into the bound values as well.
                enabled = true
                showInHost = false
                styleRaw = 0
                appearanceRaw = 0
                scale = 1.0
                opacity = 0.78
                rightSide = true
                hiddenApps = []
            }
            Button("lc.common.cancel".loc, role: .cancel) {}
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private var visibleApps: [LCAppModel] {
        (sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps)
            .filter { $0.appInfo.relativeBundlePath != nil }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func loadHiddenApps() {
        let stored = LCUtils.appGroupUserDefault
            .array(forKey: LCFloatingReturnPrefs.hiddenAppsKey) as? [String] ?? []
        hiddenApps = Set(stored)
    }

    private func visibilityBinding(for model: LCAppModel) -> Binding<Bool> {
        Binding(
            get: {
                guard let folder = model.appInfo.relativeBundlePath else { return true }
                return !hiddenApps.contains(folder)
            },
            set: { isVisible in
                guard let folder = model.appInfo.relativeBundlePath else { return }
                if isVisible {
                    hiddenApps.remove(folder)
                } else {
                    hiddenApps.insert(folder)
                }
                LCUtils.appGroupUserDefault.set(
                    hiddenApps.sorted(), forKey: LCFloatingReturnPrefs.hiddenAppsKey)
            }
        )
    }
}
