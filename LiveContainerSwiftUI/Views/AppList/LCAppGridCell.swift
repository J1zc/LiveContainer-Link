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
    var onRearrangeRequest: (() -> Void)? = nil
    // Edit (rearrange) mode state, driven by the app list.
    var isEditing: Bool = false
    var isDragging: Bool = false
    var dragOffset: CGSize = .zero
    var wigglePhase: Bool = false
    var onDragChanged: ((CGPoint) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil

    @State private var exportDocument = LCIconExportDocument(data: Data())
    @State private var exportFileName = "Icon"
    @State private var exportPresented = false
    @State private var wiggling = false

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

    @ViewBuilder
    private var cellContent: some View {
        let content = VStack(spacing: 6) {
            IconImageView(icon: icon)
                .frame(width: iconSize, height: iconSize)
                .shadow(color: .black.opacity(onCustomBackground ? 0.25 : 0.12), radius: 3, x: 0, y: 2)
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
        .rotationEffect(.degrees(isEditing && !isDragging ? (wiggling ? 1.3 : -1.3) : 0))
        .animation(
            isEditing && !isDragging
                ? .easeInOut(duration: 0.13).repeatForever(autoreverses: true)
                : .default,
            value: wiggling
        )
        .onAppear {
            // Flip after appearing so the repeatForever animation has a
            // value change to attach to for every cell.
            wiggling = !wigglePhase
        }
        .onChange(of: isEditing) { editing in
            // Restart the wiggle each time edit mode begins so the
            // repeatForever animation actually attaches.
            wiggling = editing ? !wigglePhase : wigglePhase
        }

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
        } else if #available(iOS 16.0, *) {
            content
                .onTapGesture {
                    launch()
                }
                .contextMenu {
                    contextMenuContent
                } preview: {
                    // Only the icon itself grows on long press: no name,
                    // no translucent card behind it.
                    IconImageView(icon: icon)
                        .frame(width: iconSize * 1.8, height: iconSize * 1.8)
                        .background(Color.clear)
                }
        } else {
            content
                .onTapGesture {
                    launch()
                }
                .contextMenu {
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

            if let onRearrangeRequest {
                Button {
                    onRearrangeRequest()
                } label: {
                    Label("lc.appList.rearrange".loc, systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                }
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
        if #available(iOS 16.0, *),
           let currentDataFolder = model.uiSelectedContainer?.folderName,
           MultitaskManager.isUsing(container: currentDataFolder) {
            var found = false
            if #available(iOS 16.1, *) {
                found = MultitaskWindowManager.openExistingAppWindow(dataUUID: currentDataFolder)
            }
            if !found {
                found = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: currentDataFolder)
            }
            if found {
                return
            }
        }

        Task { await runApp() }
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
            RoundedRectangle(cornerRadius: iconSize * 0.2667)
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
