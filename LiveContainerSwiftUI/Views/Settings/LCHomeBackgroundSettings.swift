//
//  LCHomeBackgroundSettings.swift
//  LiveContainerSwiftUI
//
//  Home screen background settings page, modeled on the system wallpaper
//  picker: two phone previews side by side (light mode and dark mode
//  instead of lock screen and home screen), tap one to change its image,
//  blur and dim sliders below.
//

import PhotosUI
import SwiftUI
import UIKit

private enum LCHomeBackgroundPickTarget: String, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    var appearance: LCHomeBackgroundAppearance {
        switch self {
        case .light: return .light
        case .dark: return .dark
        }
    }

    var title: String {
        switch self {
        case .light: return "lc.settings.homeBackground.lightMode".loc
        case .dark: return "lc.settings.homeBackground.darkMode".loc
        }
    }
}

struct LCHomeBackgroundSettingsView: View {
    let onError: (String) -> Void

    @AppStorage(LCHomeBackgroundAppearance.light.storageKey, store: LCUtils.appGroupUserDefault)
    private var lightFileName: String = ""
    @AppStorage(LCHomeBackgroundAppearance.dark.storageKey, store: LCUtils.appGroupUserDefault)
    private var darkFileName: String = ""
    @AppStorage(LCHomeBackgroundStore.blurStorageKey, store: LCUtils.appGroupUserDefault)
    private var blur: Double = 0
    @AppStorage(LCHomeBackgroundStore.dimStorageKey, store: LCUtils.appGroupUserDefault)
    private var dim: Double = 0

    @State private var pickTarget: LCHomeBackgroundPickTarget?

    /// Blur is stored as a radius; settings present it as a percentage of
    /// the maximum radius so existing values render unchanged.
    private var blurPercent: Binding<Double> {
        Binding(
            get: { blur / LCHomeBackgroundStore.maxBlurRadius * 100 },
            set: { blur = $0 / 100 * LCHomeBackgroundStore.maxBlurRadius }
        )
    }

    private var hasAnyBackground: Bool {
        !lightFileName.isEmpty || !darkFileName.isEmpty
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 20) {
                    phonePreview(target: .light, fileName: lightFileName)
                    phonePreview(target: .dark, fileName: darkFileName)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                HStack {
                    Text("lc.settings.homeBackground.blur".loc)
                    Slider(value: blurPercent, in: 0...100, step: 1)
                    Text("\(Int(blurPercent.wrappedValue.rounded()))%")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                .disabled(!hasAnyBackground)

                HStack {
                    Text("lc.settings.homeBackground.dim".loc)
                    Slider(value: $dim, in: 0...0.7, step: 0.01)
                    Text("\(Int((dim * 100).rounded()))%")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                .disabled(!hasAnyBackground)
            }
        }
        .softTopScrollEdge()
        .navigationTitle("lc.settings.homeBackground".loc)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pickTarget) { target in
            LCPhotoPicker { image in
                if let image {
                    saveBackground(image: image, target: target)
                }
            }
        }
    }

    // MARK: - Phone preview

    private func phonePreview(target: LCHomeBackgroundPickTarget, fileName: String) -> some View {
        VStack(spacing: 8) {
            Button {
                pickTarget = target
            } label: {
                phoneFrame(target: target, fileName: fileName)
            }
            .buttonStyle(.plain)

            Text(target.title)
                .font(.subheadline)
            Text(fileName.isEmpty ? "lc.common.none".loc : "lc.settings.homeBackground.set".loc)
                .font(.footnote)
                .foregroundStyle(.secondary)

            if !fileName.isEmpty {
                Button(role: .destructive) {
                    removeBackground(target: target)
                } label: {
                    Label("lc.common.remove".loc, systemImage: "trash")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func phoneFrame(target: LCHomeBackgroundPickTarget, fileName: String) -> some View {
        let width: CGFloat = 138
        let height: CGFloat = 282
        let isDark = target == .dark
        return ZStack {
            // Wallpaper (or a stand-in gradient when none is set), with
            // the same blur/dim the home screen applies.
            Group {
                if let image = LCHomeBackgroundStore.loadImage(fileName: fileName) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                        .scaleEffect(blur > 0 ? 1.1 : 1.0)
                        .blur(radius: blur * width / 390)
                        .overlay(Color.black.opacity(dim))
                } else {
                    LinearGradient(
                        colors: isDark
                            ? [Color(white: 0.16), Color(white: 0.05)]
                            : [Color(white: 0.94), Color(white: 0.82)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: width, height: height)
                }
            }
            .clipped()

            // Mini home screen: status bar, title, icon grid, dock.
            VStack(spacing: 0) {
                HStack {
                    Text("9:41")
                        .font(.system(size: 9, weight: .semibold))
                    Spacer()
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 7))
                    Image(systemName: "wifi")
                        .font(.system(size: 7))
                    Image(systemName: "battery.100")
                        .font(.system(size: 8))
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                HStack {
                    Text("lc.appList.myApps".loc)
                        .font(.system(size: 15, weight: .bold))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                    spacing: 12
                ) {
                    ForEach(0..<16, id: \.self) { _ in
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.white.opacity(0.55))
                                .frame(width: 22, height: 22)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.white.opacity(0.7))
                                .frame(width: 16, height: 3)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)

                Spacer()

                HStack(spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.55))
                            .frame(width: 22, height: 22)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.white.opacity(0.28))
                )
                .padding(.bottom, 10)
            }
            .foregroundColor(fileName.isEmpty && !isDark ? .black : .white)
            .shadow(
                color: .black.opacity(fileName.isEmpty && !isDark ? 0 : 0.35),
                radius: 2,
                x: 0,
                y: 1
            )
            .frame(width: width, height: height)

            // Dynamic island.
            VStack {
                Capsule()
                    .fill(Color.black)
                    .frame(width: 44, height: 13)
                    .padding(.top, 7)
                Spacer()
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 30))
        .overlay(
            RoundedRectangle(cornerRadius: 30)
                .stroke(Color.primary.opacity(0.35), lineWidth: 2)
        )
        .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 4)
    }

    // MARK: - Save / remove

    private func saveBackground(image: UIImage, target: LCHomeBackgroundPickTarget) {
        do {
            let newFileName = try LCHomeBackgroundStore.save(image: image, appearance: target.appearance)
            switch target {
            case .light:
                let oldFileName = lightFileName
                lightFileName = newFileName
                if !oldFileName.isEmpty {
                    LCHomeBackgroundStore.remove(fileName: oldFileName)
                }
            case .dark:
                let oldFileName = darkFileName
                darkFileName = newFileName
                if !oldFileName.isEmpty {
                    LCHomeBackgroundStore.remove(fileName: oldFileName)
                }
            }
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func removeBackground(target: LCHomeBackgroundPickTarget) {
        switch target {
        case .light:
            LCHomeBackgroundStore.remove(fileName: lightFileName)
            lightFileName = ""
        case .dark:
            LCHomeBackgroundStore.remove(fileName: darkFileName)
            darkFileName = ""
        }
    }
}

private struct LCPhotoPicker: UIViewControllerRepresentable {
    let onPick: (UIImage?) -> Void

    @Environment(\.presentationMode) private var presentationMode

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: LCPhotoPicker

        init(parent: LCPhotoPicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.presentationMode.wrappedValue.dismiss()
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else {
                parent.onPick(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { [parent] object, _ in
                DispatchQueue.main.async {
                    parent.onPick(object as? UIImage)
                }
            }
        }
    }
}
