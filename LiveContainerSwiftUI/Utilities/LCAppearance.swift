//
//  LCAppearance.swift
//  LiveContainerSwiftUI
//
//  Icon appearance mode (light / dark / follow system) and the
//  customizable home screen background.
//

import SwiftUI
import UIKit

// MARK: - Icon appearance mode

enum LCIconAppearanceMode: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: return "lc.settings.iconAppearance.light".loc
        case .dark: return "lc.settings.iconAppearance.dark".loc
        case .system: return "lc.settings.iconAppearance.system".loc
        }
    }

    static let storageKey = "iconAppearanceMode"
    static let legacyStorageKey = "darkModeIcon"

    /// The mode currently in effect. Before the user ever picks a mode the
    /// stored value is empty and we fall back to the legacy darkModeIcon
    /// toggle, so existing users keep the icon style they had.
    static func currentMode(modeRawValue: String, legacyDarkModeIcon: Bool) -> LCIconAppearanceMode {
        if let mode = LCIconAppearanceMode(rawValue: modeRawValue) {
            return mode
        }
        return legacyDarkModeIcon ? .dark : .light
    }

    static func resolvedDarkIcon(modeRawValue: String, legacyDarkModeIcon: Bool, colorScheme: ColorScheme) -> Bool {
        switch currentMode(modeRawValue: modeRawValue, legacyDarkModeIcon: legacyDarkModeIcon) {
        case .light:
            return false
        case .dark:
            return true
        case .system:
            return colorScheme == .dark
        }
    }
}

/// Drop-in replacement for `@AppStorage("darkModeIcon")`: reads the
/// three-way icon appearance mode and resolves it against the current
/// color scheme, so "follow system" reacts to appearance changes live.
@propertyWrapper
struct LCDarkModeIcon: DynamicProperty {
    @AppStorage(LCIconAppearanceMode.storageKey, store: LCUtils.appGroupUserDefault)
    private var modeRawValue: String = ""
    @AppStorage(LCIconAppearanceMode.legacyStorageKey, store: LCUtils.appGroupUserDefault)
    private var legacyDarkModeIcon: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    init(wrappedValue: Bool) {}

    var wrappedValue: Bool {
        LCIconAppearanceMode.resolvedDarkIcon(
            modeRawValue: modeRawValue,
            legacyDarkModeIcon: legacyDarkModeIcon,
            colorScheme: colorScheme
        )
    }
}

// MARK: - Home screen background

enum LCHomeBackgroundAppearance {
    case light
    case dark

    var storageKey: String {
        switch self {
        case .light: return "lcHomeBackgroundLightFile"
        case .dark: return "lcHomeBackgroundDarkFile"
        }
    }

    var fileNamePrefix: String {
        switch self {
        case .light: return "light"
        case .dark: return "dark"
        }
    }
}

enum LCHomeBackgroundStore {
    static let blurStorageKey = "lcHomeBackgroundBlur"
    static let dimStorageKey = "lcHomeBackgroundDim"

    static var directory: URL {
        LCPath.lcGroupDocPath.appendingPathComponent("HomeBackground", isDirectory: true)
    }

    private static let imageCache = NSCache<NSString, UIImage>()

    static func fileURL(fileName: String) -> URL? {
        // Only ever resolve plain file names inside our own directory.
        let safeName = (fileName as NSString).lastPathComponent
        guard !safeName.isEmpty else {
            return nil
        }
        return directory.appendingPathComponent(safeName)
    }

    static func loadImage(fileName: String) -> UIImage? {
        guard let url = fileURL(fileName: fileName) else {
            return nil
        }
        if let cached = imageCache.object(forKey: fileName as NSString) {
            return cached
        }
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            return nil
        }
        imageCache.setObject(image, forKey: fileName as NSString)
        return image
    }

    /// Downscales the image so its longest edge does not exceed the screen's
    /// longest edge in pixels, then saves it as JPEG in the app group
    /// container. Returns the stored file name.
    static func save(image: UIImage, appearance: LCHomeBackgroundAppearance) throws -> String {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let screen = UIScreen.main
        let maxEdge = max(screen.bounds.width, screen.bounds.height) * screen.scale
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longestEdge = max(pixelWidth, pixelHeight)

        let storedImage: UIImage
        if longestEdge > maxEdge, longestEdge > 0 {
            let ratio = maxEdge / longestEdge
            let targetSize = CGSize(
                width: max(1, (pixelWidth * ratio).rounded()),
                height: max(1, (pixelHeight * ratio).rounded())
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            storedImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            storedImage = image
        }

        guard let data = storedImage.jpegData(compressionQuality: 0.85) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let fileName = "\(appearance.fileNamePrefix)-\(UUID().uuidString).jpg"
        guard let url = fileURL(fileName: fileName) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
        imageCache.setObject(storedImage, forKey: fileName as NSString)
        return fileName
    }

    static func remove(fileName: String) {
        guard let url = fileURL(fileName: fileName) else {
            return
        }
        imageCache.removeObject(forKey: fileName as NSString)
        try? FileManager.default.removeItem(at: url)
    }
}

extension View {
    /// Attaches a tap gesture only while `enabled`, so the gesture does not
    /// compete with child gestures once it is no longer needed.
    @ViewBuilder
    func onTapGestureIf(_ enabled: Bool, perform action: @escaping () -> Void) -> some View {
        if enabled {
            self.onTapGesture(perform: action)
        } else {
            self
        }
    }

    /// Keeps the navigation bar on system material while a custom home
    /// background is showing underneath it (iOS 16+; earlier versions keep
    /// the default bar appearance).
    @ViewBuilder
    func homeNavigationBarMaterial(_ enabled: Bool) -> some View {
        if #available(iOS 16.0, *), enabled {
            self
                .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            self
        }
    }
}

/// Full-screen home background: aspect-fill, center cropped, with the
/// user's blur and dim applied. Falls back to the system background when
/// no image is set for the current appearance.
struct LCHomeBackgroundView: View {
    let fileName: String
    let blur: Double
    let dim: Double

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .scaleEffect(blur > 0 ? 1.1 : 1.0)
                    .blur(radius: blur)
                    .overlay(Color.black.opacity(dim))
                    .clipped()
            } else {
                Color(UIColor.systemBackground)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            image = LCHomeBackgroundStore.loadImage(fileName: fileName)
        }
        .onChange(of: fileName) { newFileName in
            image = LCHomeBackgroundStore.loadImage(fileName: newFileName)
        }
    }
}
