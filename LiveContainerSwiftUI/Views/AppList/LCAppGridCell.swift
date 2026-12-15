//
//  LCAppGridCell.swift
//  LiveContainerSwiftUI
//
//  Home-screen style app icon cell: tap to launch, long press for the
//  full action menu that used to live on the app banner.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct LCIconExportDocument: FileDocument {
    var data: Data

    static var readableContentTypes: [UTType] { [.png] }

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum LCAppGridCoordinateSpace {
    static let name = "lcAppGrid"
}

struct LCAppGridCell: View {
    @ObservedObject var model: LCAppModel
    let delegate: LCAppBannerDelegate
    let darkModeIcon: Bool
    let onCustomBackground: Bool
    let iconSize: CGFloat
    let onError: (String) -> Void
    let onUninstallRequest: (LCAppModel) -> Void
    // Edit (rearrange) mode state, driven by the app list. Edit mode is
    // entered by long-pressing blank space on the home screen, not from
    // this menu.
    var isEditing: Bool = false
    var isDragging: Bool = false
    var dragOffset: CGSize = .zero
    var wigglePhase: Bool = false
    var onDragChanged: ((CGPoint) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var exportDocument = LCIconExportDocument(data: Data())
    @State private var exportFileName = "Icon"
    @State private var exportPresented = false

    private var icon: UIImage {
        model.appInfo.iconIsDarkIcon(darkModeIcon) ?? UIImage()
    }

    var body: some View {
        cellContent
            .offset(isDragging ? dragOffset : .zero)
            .scaleEffect(isDragging ? 1.12 : 1.0)
            .shadow(
                color: .black.opacity(isDragging ? 0.35 : 0),
                radius: isDragging ? 10 : 0,
                x: 0,
                y: isDragging ? 6 : 0
            )
            .zIndex(isDragging ? 1 : 0)
            .fileExporter(
                isPresented: $exportPresented,
                document: exportDocument,
                contentType: .png,
                defaultFilename: exportFileName
            ) { result in
                if case .failure(let error) = result {
                    onError(error.localizedDescription)
                }
            }
    }

    // Wiggle is derived from wall-clock time via TimelineView instead
    // of a repeatForever animation on a Bool: assigning an equal value
    // (even slots, whose phase matched the initial state) never
    // attached an animation, so half the icons sat still. 0.52s is
    // the full back-and-forth period (the old 0.13s autoreversing
    // ease covered a quarter of it); adjacent slots run half a cycle
    // apart. Paused outside edit mode / while dragging, where the
    // angle is pinned to 0.
    private var cellContent: some View {
        TimelineView(
            .animation(minimumInterval: 1.0 / 30.0, paused: !(isEditing && !isDragging))
        ) { context in
            cellBody(angle: wiggleAngle(at: context.date))
        }
    }

    private func wiggleAngle(at date: Date) -> Double {
        guard isEditing, !isDragging else {
            return 0
        }
        let phase = wigglePhase ? 0.0 : Double.pi
        let t = date.timeIntervalSinceReferenceDate
        return sin(t * 2 * Double.pi / 0.52 + phase) * 1.3
    }

    @ViewBuilder
    private func cellBody(angle: Double) -> some View {
        let content = VStack(spacing: 6) {
            iconView
            Text(model.displayName)
                .font(.system(size: 12))
                .foregroundColor(onCustomBackground ? .white : .primary)
                .shadow(color: .black.opacity(onCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(height: 30, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        // No dynamic-color tile on the home screen: dynamic colors
        // only tint the source app cards. The grid stays plain
        // icon + name like the system home screen.
        // Rotate around the icon's center, not the cell's (the name
        // below would otherwise swing the icon off its slot).
        .rotationEffect(
            .degrees(angle),
            anchor: UnitPoint(x: 0.5, y: (iconSize / 2) / (iconSize + 36))
        )

        if isEditing {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(LCAppGridCoordinateSpace.name))
                    .onChanged { value in
                        onDragChanged?(value.location)
                    }
                    .onEnded { _ in
                        onDragEnded?()
                    }
            )
        } else {
            // Tap stays on the whole cell (icon + name); the context
            // menu lives on the icon itself (see iconView), so its
            // preview lifts just the icon. Long-pressing the name no
            // longer opens the menu.
            content.onTapGesture {
                launch()
            }
        }
    }

    @ViewBuilder
    private var iconView: some View {
        let image = IconImageView(icon: icon)
            .frame(width: iconSize, height: iconSize)
            .shadow(color: .black.opacity(onCustomBackground ? 0.25 : 0.12), radius: 3, x: 0, y: 2)

        if isEditing {
            image
        } else if #available(iOS 16.0, *) {
            image.contextMenu {
                contextMenuContent
            } preview: {
                // Only the icon itself grows on long press: no name,
                // no translucent card behind it. 1.25x matches the
                // home screen's modest lift (60pt icon -> 75pt);
                // 1.8x dwarfed the menu.
                let previewSize = iconSize * 1.25
                let cornerRadius = previewSize * IconImageView.cornerRadiusRatio
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                let isDark = colorScheme == .dark
                // In dark mode the clear background shape makes the
                // system draw its preview-platter edge highlight
                // around the whole squircle, visible as bright lines
                // down both sides (in light mode the sides blend into
                // the backdrop and only the top/bottom specular
                // shows). Dropping the background shape in dark mode
                // lets the platter follow the icon's own silhouette;
                // the hairline inset stroke covers any remaining side
                // specular at the very edge. Light mode keeps the
                // exact previous rendering.
                Group {
                    if isDark {
                        IconImageView(icon: icon)
                            .frame(width: previewSize, height: previewSize)
                            .clipShape(shape)
                            .contentShape(shape)
                    } else {
                        IconImageView(icon: icon)
                            .frame(width: previewSize, height: previewSize)
                            .clipShape(shape)
                            .contentShape(shape)
                            .background(Color.clear, in: shape)
                    }
                }
                .overlay {
                    if isDark {
                        shape.strokeBorder(Color.black.opacity(0.18), lineWidth: 1)
                    }
                }
                .shadow(
                    color: .black.opacity(isDark ? 0.4 : 0.25),
                    radius: isDark ? 10 : 12,
                    x: 0,
                    y: isDark ? 5 : 6
                )
            }
        } else {
            image.contextMenu {
                contextMenuContent
            }
        }
    }

    // MARK: - Context menu (same actions as the old banner menu)

    @ViewBuilder
    private var contextMenuContent: some View {
        if model.uiContainers.count > 1 {
            Section("Containers") {
                ForEach(model.uiContainers, id: \.self) { container in
                    Button {
                        model.uiSelectedContainer = container
                    } label: {
                        if container == model.uiSelectedContainer {
                            Label(container.name, systemImage: "checkmark")
                        } else {
                            Text(container.name)
                        }
                    }
                }
            }
        }

        Section(model.appInfo.relativeBundlePath ?? "") {
            if !model.uiIsShared, model.uiSelectedContainer != nil {
                Button {
                    openDataFolder()
                } label: {
                    Label("lc.appBanner.openDataFolder".loc, systemImage: "folder")
                }
            }

            if #available(iOS 16.0, *) {
                let shouldLaunchInMultitaskMode = model.shouldLaunchInMultitaskMode
                Button {
                    Task { await runApp(multitask: !shouldLaunchInMultitaskMode) }
                } label: {
                    Label(
                        shouldLaunchInMultitaskMode ? "lc.appBanner.run".loc : "lc.appBanner.multitask".loc,
                        systemImage: shouldLaunchInMultitaskMode ? "play.fill" : "macwindow.badge.plus"
                    )
                }
            }

            Menu {
                Button {
                    copyLaunchUrl()
                } label: {
                    Label("lc.appBanner.copyLaunchUrl".loc, systemImage: "link")
                }
                Button {
                    Task { await saveIcon() }
                } label: {
                    Label("lc.appBanner.saveAppIcon".loc, systemImage: "square.and.arrow.down")
                }
                Button {
                    Task { await createAppClip() }
                } label: {
                    Label("lc.appBanner.createAppClip".loc, systemImage: "appclip")
                }
            } label: {
                Label("lc.appBanner.addToHomeScreen".loc, systemImage: "plus.app")
            }

            Button {
                openSettings()
            } label: {
                Label("lc.tabView.settings".loc, systemImage: "gear")
            }

            if !model.uiIsShared {
                Button(role: .destructive) {
                    onUninstallRequest(model)
                } label: {
                    Label("lc.appBanner.uninstall".loc, systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Actions (ported from LCAppBannerViewController)

    private func launch() {
        model.launchFromHomeScreen(onError: onError)
    }

    private func runApp(multitask: Bool? = nil) async {
        if model.appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
            do {
                if !(try await LCUtils.authenticateUser()) {
                    return
                }
            } catch {
                onError(error.localizedDescription)
                return
            }
        }

        do {
            try await model.runApp(multitask: multitask)
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func openSettings() {
        delegate.openNavigationView(view: AnyView(LCAppSettingsView(model: model)))
    }

    private func openDataFolder() {
        guard let folderName = model.uiSelectedContainer?.folderName,
              let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folderName)") else {
            return
        }
        UIApplication.shared.open(url)
    }

    private func copyLaunchUrl() {
        guard let relativeBundlePath = model.appInfo.relativeBundlePath else {
            return
        }

        if let folderName = model.uiSelectedContainer?.folderName {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)&container-folder-name=\(folderName)"
        } else {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)"
        }
    }

    private func createAppClip() async {
        guard let style = await delegate.promptForGeneratedIconStyle() else {
            return
        }

        do {
            guard let profile = model.appInfo.generateWebClipConfig(
                withContainerId: model.uiSelectedContainer?.folderName,
                iconStyle: style
            ) else {
                throw CocoaError(.propertyListWriteInvalid)
            }
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
            delegate.installMdm(data: data)
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func saveIcon() async {
        guard let style = await delegate.promptForGeneratedIconStyle() else {
            return
        }

        do {
            guard let image = model.appInfo.generateLiveContainerWrappedIcon(with: style),
                  let imageData = image.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            let displayName = model.displayName.replacingOccurrences(of: "/", with: "_")
            exportDocument = LCIconExportDocument(data: imageData)
            exportFileName = "\(displayName) Icon"
            // Let the icon style selector alert finish dismissing first,
            // otherwise the exporter presentation can be dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                exportPresented = true
            }
        } catch {
            onError(error.localizedDescription)
        }
    }
}

/// Placeholder cell shown for hidden apps before authentication.
struct LCAppSkeletonGridCell: View {
    let iconSize: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: iconSize * IconImageView.cornerRadiusRatio, style: .continuous)
                .fill(Color.gray.opacity(0.3))
                .frame(width: iconSize, height: iconSize)
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.gray.opacity(0.3))
                .frame(width: iconSize * 0.8, height: 12)
                .frame(height: 30, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}
