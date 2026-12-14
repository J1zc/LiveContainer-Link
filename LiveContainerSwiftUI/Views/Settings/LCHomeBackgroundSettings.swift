//
//  LCHomeBackgroundSettings.swift
//  LiveContainerSwiftUI
//
//  Settings rows for the customizable home screen background: one image
//  for light mode, one for dark mode, plus blur and dim sliders.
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
}

struct LCHomeBackgroundSettingsRows: View {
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

    var body: some View {
        backgroundRow(
            title: "lc.settings.homeBackground.light".loc,
            fileName: lightFileName,
            target: .light
        )
        backgroundRow(
            title: "lc.settings.homeBackground.dark".loc,
            fileName: darkFileName,
            target: .dark
        )

        HStack {
            Text("lc.settings.homeBackground.blur".loc)
            Slider(value: $blur, in: 0...30, step: 1)
            Text("\(Int(blur))")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .disabled(lightFileName.isEmpty && darkFileName.isEmpty)

        HStack {
            Text("lc.settings.homeBackground.dim".loc)
            Slider(value: $dim, in: 0...0.7, step: 0.05)
            Text("\(Int((dim * 100).rounded()))%")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
        .disabled(lightFileName.isEmpty && darkFileName.isEmpty)
    }

    private func backgroundRow(title: String, fileName: String, target: LCHomeBackgroundPickTarget) -> some View {
        HStack(spacing: 12) {
            thumbnail(fileName: fileName)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(fileName.isEmpty ? "lc.common.none".loc : "lc.settings.homeBackground.set".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(fileName.isEmpty ? "lc.settings.homeBackground.choose".loc : "lc.settings.homeBackground.change".loc) {
                pickTarget = target
            }
            .buttonStyle(.borderless)

            if !fileName.isEmpty {
                Button(role: .destructive) {
                    removeBackground(target: target)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("lc.common.remove".loc)
            }
        }
        // One sheet for both rows, attached to the first row only so it is
        // not duplicated per row.
        .sheet(item: target == .light ? $pickTarget : .constant(nil)) { target in
            LCPhotoPicker { image in
                if let image {
                    saveBackground(image: image, target: target)
                }
            }
        }
    }

    @ViewBuilder
    private func thumbnail(fileName: String) -> some View {
        if let image = LCHomeBackgroundStore.loadImage(fileName: fileName) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 27, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.gray.opacity(0.2))
                .frame(width: 27, height: 48)
                .overlay(
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                )
        }
    }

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
