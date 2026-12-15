//
//  Shared.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/22.
//

import SwiftUI
import UniformTypeIdentifiers
import SafariServices
import Security
import Combine

struct LCPath {
    public static let docPath = {
        let fm = FileManager()
        return fm.urls(for: .documentDirectory, in: .userDomainMask).last!
    }()
    public static let bundlePath = docPath.appendingPathComponent("Applications")
    public static let dataPath = docPath.appendingPathComponent("Data/Application")
    public static let appGroupPath = docPath.appendingPathComponent("Data/AppGroup")
    public static let tweakPath = docPath.appendingPathComponent("Tweaks")
    
    public static let lcGroupDocPath = {
        let fm = FileManager()
        // it seems that Apple don't want to create one for us, so we just borrow our Store's
        if let appGroupPathUrl = LCSharedUtils.appGroupPath() {
            return appGroupPathUrl.appendingPathComponent("LiveContainer")
        } else if let appGroupPathUrl =
                    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.SideStore.SideStore") {
            return appGroupPathUrl.appendingPathComponent("LiveContainer")
        } else {
            return docPath
        }
    }()
    public static let lcGroupBundlePath = lcGroupDocPath.appendingPathComponent("Applications")
    public static let lcGroupDataPath = lcGroupDocPath.appendingPathComponent("Data/Application")
    public static let lcGroupAppGroupPath = lcGroupDocPath.appendingPathComponent("Data/AppGroup")
    public static let lcGroupTweakPath = lcGroupDocPath.appendingPathComponent("Tweaks")
    
    public static func ensureAppGroupPaths() throws {
        let fm = FileManager()
        if !fm.fileExists(atPath: LCPath.lcGroupBundlePath.path) {
            try fm.createDirectory(at: LCPath.lcGroupBundlePath, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: LCPath.lcGroupDataPath.path) {
            try fm.createDirectory(at: LCPath.lcGroupDataPath, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: LCPath.lcGroupTweakPath.path) {
            try fm.createDirectory(at: LCPath.lcGroupTweakPath, withIntermediateDirectories: true)
        }
    }
}

/// The one app currently downloading / installing, shown as a
/// placeholder icon on the home screen. Lives on SharedModel so the
/// sources tab can claim the install slot (and hand over the app's
/// name/icon) before switching to the apps tab, and so every install
/// entry point can check busyness instead of silently dropping the
/// request. Only one install runs at a time: a non-nil value means
/// busy, and it is cleared exactly when the install finishes, fails,
/// or is cancelled.
struct PendingInstall: Equatable {
    enum Phase: Equatable {
        case downloading
        case installing
        /// Blocked on a user choice (replace-existing alert, hidden
        /// app authentication); no progress to report.
        case awaitingChoice
    }

    let id = UUID()
    var name: String
    var iconURL: URL?
    var bundleId: String?
    var phase: Phase = .downloading
    /// Download request not yet picked up by the app list. The
    /// sources tab writes the pending install (with this set) before
    /// switching tabs; the app list consumes it on appear / on change
    /// and clears the field, so a request is never lost just because
    /// the home screen was not mounted yet, and never runs twice.
    var downloadURL: URL?
}

class SharedModel: ObservableObject {
    @Published var selectedTab: LCTabIdentifier = .apps
    @Published var deepLink: URL?
    @Published var pendingInstall: PendingInstall?
    
    @Published var isHiddenAppUnlocked = false
    @Published var developerMode = false
    // 0 = current liveContainer is the primary one,
    // 2 = current liveContainer is not the primary one
    @Published var multiLCStatus = 0
    @Published var isJITModalOpen = false
    
    @Published var enableMultipleWindow = false

    @Published var appDataFolderNames: [String] = []
    @Published var tweakFolderNames: [String] = []
    
    @Published var apps : [LCAppModel] = []
    @Published var arm32EmuApps : [LCAppModel] = []
    @Published var hiddenApps : [LCAppModel] = []
    
    @Published var pidCallback : ((NSNumber, Error?) -> Void)? = nil
    
    static let isPhone: Bool = {
        UIDevice.current.userInterfaceIdiom == .phone
    }()
    
    static let isLiquidGlassEnabled: Bool = {
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern:-2), "_UISolariumEnabled") {
            return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)()
        }
        return false
    }()
    
    var mainWindowOpened = false
    
    public static let keychainAccessGroupCount = 128
    
    func updateMultiLCStatus() {
        if LCUtils.appUrlScheme()?.lowercased() != "livecontainer" {
            multiLCStatus = 2
        } else {
            multiLCStatus = 0
        }
    }
    
    init() {
        updateMultiLCStatus()
    }
}

class DataManager {
    static let shared = DataManager()
    let model = SharedModel()
}

/// What a source app's action button should do, based on the
/// installed apps with the same bundle identifier.
enum LCSourceInstallState {
    case install
    case update
    /// Installed and already at (or past) the source's latest
    /// version; carries the copy to launch.
    case open(LCAppModel)
}

enum LCVersionCompare {
    /// Compares two version strings by their dotted numeric core
    /// ("1.10" > "1.9", "1.2" == "1.2.0"). The core is extracted
    /// from wherever it sits, so tag spellings like "v3.0.10",
    /// "release-3.0.10" and "3.0.10-release" all match an
    /// installed "3.0.10" — previously the differing suffix made
    /// equal cores uncomparable and the app showed "update"
    /// forever right after installing that very version. Equal
    /// cores only differ when one side is a prerelease
    /// ("2.0-beta" < "2.0"); build/revision suffixes and
    /// parenthetical build numbers are ignored. Returns nil
    /// when either side has no numeric core ("Unknown", "?",
    /// commit hash) — callers treat nil as "show update" rather
    /// than risk hiding it, except a hash latest version, which
    /// hasComparableCore screens out before comparing.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let left = parse(lhs), let right = parse(rhs) else {
            return nil
        }
        let count = max(left.core.count, right.core.count)
        for index in 0..<count {
            let leftComponent = index < left.core.count ? left.core[index] : 0
            let rightComponent = index < right.core.count ? right.core[index] : 0
            if leftComponent != rightComponent {
                return leftComponent < rightComponent ? .orderedAscending : .orderedDescending
            }
        }
        if left.suffix == right.suffix {
            return .orderedSame
        }
        switch (left.prereleaseRank, right.prereleaseRank) {
        case (nil, nil):
            // Same core, only build/release suffixes differ.
            return .orderedSame
        case (_?, nil):
            return .orderedAscending
        case (nil, _?):
            return .orderedDescending
        case let (leftRank?, rightRank?):
            if leftRank != rightRank {
                return leftRank < rightRank ? .orderedAscending : .orderedDescending
            }
            let leftNumber = left.suffixNumber
            let rightNumber = right.suffixNumber
            if leftNumber != rightNumber {
                return leftNumber < rightNumber ? .orderedAscending : .orderedDescending
            }
            return .orderedSame
        }
    }

    /// Whether a version string carries a numeric core that can be
    /// ordered against an installed version. Workflow/nightly
    /// builds that have not been released yet often publish the
    /// commit hash as the version ("ce950e1139759b5ce1d0435b311
    /// ab2cc4db2bb64", or a short hash); a hash has no ordering, so
    /// treating it as "uncomparable, show update" made those apps
    /// sit in the updatable list forever even when the installed
    /// copy came from that very build. Callers use this to show
    /// "open" for an installed app instead. A hash that happens
    /// to start with digits would otherwise parse its leading
    /// digits as a core, so long hex strings are rejected up
    /// front. Normal suffixed versions ("2.0-beta") still have a
    /// core and keep the existing compare behavior.
    static func hasComparableCore(_ version: String) -> Bool {
        let text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return false
        }
        return parse(version) != nil
    }

    private struct ParsedVersion {
        let core: [Int]
        let suffix: String
        /// Non-nil for prerelease suffixes, ordered
        /// alpha < beta < rc/preview < other prerelease markers.
        let prereleaseRank: Int?
        /// First number inside the suffix ("beta2" -> 2), for
        /// ordering two prereleases of the same rank.
        let suffixNumber: Int
    }

    private static func parse(_ version: String) -> ParsedVersion? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A bare commit hash has no ordering; without this guard
        // extracting the core would invent one from its digits.
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return nil
        }
        // Parenthetical build numbers ("3.0.10 (123)") and build
        // metadata ("3.0.10+123") do not affect precedence.
        while let open = text.firstIndex(of: "("),
              let close = text[open...].firstIndex(of: ")") {
            text.removeSubrange(open...close)
        }
        if let plusIndex = text.firstIndex(of: "+") {
            text = String(text[..<plusIndex])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The numeric core may sit behind a tag prefix
        // ("v3.0.10", "release-3.0.10"); start parsing at its
        // first digit. A lone number glued to a word ("app3")
        // is not a version, so a prefixed core must be dotted.
        guard let firstDigit = text.firstIndex(where: { $0.isNumber }) else {
            return nil
        }
        let hasPrefix = firstDigit != text.startIndex
        let body = String(text[firstDigit...])
        var core: [Int] = []
        var suffix = ""
        for component in body.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = component.prefix(while: { $0.isNumber })
            if suffix.isEmpty, !digits.isEmpty, let number = Int(digits) {
                // "1.2beta" / "1.2-rc1": numeric part joins the
                // core, the rest becomes the suffix.
                core.append(number)
                suffix = String(component.dropFirst(digits.count))
            } else {
                suffix += (suffix.isEmpty ? "" : ".") + component
            }
        }
        guard !core.isEmpty, !hasPrefix || core.count > 1 else {
            return nil
        }
        suffix = suffix.trimmingCharacters(in: CharacterSet(charactersIn: "-._ "))
        // A purely numeric suffix is a build/revision number
        // ("3.0.10-1"); the installed copy rarely reports it, so
        // counting it would pin the app in "update" forever.
        if !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) {
            suffix = ""
        }
        let rank: Int?
        if suffix.contains("alpha") {
            rank = 0
        } else if suffix.contains("beta") {
            rank = 1
        } else if suffix.contains("rc") || suffix.contains("preview") {
            rank = 2
        } else if ["pre", "dev", "nightly", "snapshot", "canary", "testflight"]
            .contains(where: { suffix.contains($0) }) {
            rank = 1
        } else {
            rank = nil
        }
        let suffixDigits = suffix.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        return ParsedVersion(
            core: core,
            suffix: suffix,
            prereleaseRank: rank,
            suffixNumber: Int(suffixDigits) ?? 0
        )
    }
}

extension SharedModel {
    /// Install-button state for a source app. Matches installed
    /// apps (including hidden and 32-bit lists) by bundle
    /// identifier, case-insensitively; with several copies the
    /// newest installed version wins. No source version info or
    /// an uncomparable installed version shows "update" instead
    /// of hiding the button; a latest version with no numeric
    /// core (commit hash) shows "open" instead of a permanent
    /// "update".
    func sourceInstallState(bundleIdentifier: String, latestVersion: String?) -> LCSourceInstallState {
        let target = bundleIdentifier.lowercased()
        let matches = (apps + hiddenApps + arm32EmuApps).filter {
            $0.bundleIdentifier.lowercased() == target
        }
        guard !matches.isEmpty else {
            return .install
        }
        guard let latestVersion, !latestVersion.isEmpty else {
            return .update
        }
        // Latest "version" is a commit hash or otherwise has no
        // numeric core (unreleased workflow build): it cannot be
        // ordered against the installed copy, and showing
        // "update" would pin it in the updatable list forever.
        // Installed means open; not installed never reaches here.
        guard LCVersionCompare.hasComparableCore(latestVersion) else {
            return .open(matches[0])
        }
        for match in matches {
            guard let result = LCVersionCompare.compare(match.version, latestVersion) else {
                continue
            }
            if result == .orderedSame || result == .orderedDescending {
                return .open(match)
            }
        }
        return .update
    }

    /// Install-button state for a GitHub repository app, whose real
    /// bundle identifier is unknown until the IPA is installed.
    /// Installed apps are matched by name instead: the repository
    /// name and the installed display name (or the last component
    /// of its bundle identifier) are compared with case, spaces and
    /// punctuation removed, and one being a prefix of the other
    /// also counts ("Kazumi-Swift" vs the installed "Kazumi").
    /// A name match with an older or uncomparable version shows
    /// "update", at or past the release tag (or a hash version
    /// with no numeric core) shows "open", and no
    /// match shows "install" — so the updatable category only
    /// lists GitHub apps that were recognized as installed. The
    /// trade-off is that a same-named unrelated app can be mistaken
    /// for this one; tapping update still installs over it only
    /// after the usual replace prompt.
    func githubSourceInstallState(repositoryName: String, latestVersion: String?) -> LCSourceInstallState {
        let target = Self.normalizedAppName(repositoryName)
        guard !target.isEmpty else {
            return .install
        }
        let matches = (apps + hiddenApps + arm32EmuApps).filter { model in
            let candidates = [
                Self.normalizedAppName(model.displayName),
                Self.normalizedAppName(model.bundleIdentifier.components(separatedBy: ".").last ?? ""),
            ]
            return candidates.contains { candidate in
                guard !candidate.isEmpty else { return false }
                if candidate == target { return true }
                let shorter = min(candidate.count, target.count)
                guard shorter >= 4 else { return false }
                return candidate.hasPrefix(target) || target.hasPrefix(candidate)
            }
        }
        guard !matches.isEmpty else {
            return .install
        }
        guard let latestVersion, !latestVersion.isEmpty else {
            return .update
        }
        // Latest "version" is a commit hash or otherwise has no
        // numeric core (unreleased workflow build): it cannot be
        // ordered against the installed copy, and showing
        // "update" would pin it in the updatable list forever.
        // Installed means open; not installed never reaches here.
        guard LCVersionCompare.hasComparableCore(latestVersion) else {
            return .open(matches[0])
        }
        for match in matches {
            guard let result = LCVersionCompare.compare(match.version, latestVersion) else {
                continue
            }
            if result == .orderedSame || result == .orderedDescending {
                return .open(match)
            }
        }
        return .update
    }

    private static func normalizedAppName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

extension LCAppModel {
    /// The home-screen tap-to-launch path, shared with the sources
    /// "open" button: bring an existing multitask window to the
    /// front when there is one, authenticate locked apps, then
    /// launch with the selected (default/last) container.
    func launchFromHomeScreen(onError: @escaping (String) -> Void) {
        if #available(iOS 16.0, *),
           let currentDataFolder = uiSelectedContainer?.folderName,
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

        Task {
            if appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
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
                try await runApp(multitask: nil)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}

class AlertHelper<T> : ObservableObject {
    @Published var show = false
    private var result : T?
    private var c : UnsafeContinuation<Void, Never>? = nil
    
    func open() async -> T? {
        await withUnsafeContinuation { c in
            self.c = c
            Task { await MainActor.run {
                self.show = true
            }}
        }
        return self.result
    }
    
    func close(result: T?) {
        if let c {
            self.result = result
            c.resume()
            self.c = nil
        }
        DispatchQueue.main.async {
            self.show = false
        }

    }
}

typealias YesNoHelper = AlertHelper<Bool>

class InputHelper : AlertHelper<String> {
    @Published var initVal = ""
    
    func open(initVal: String) async -> String? {
        self.initVal = initVal
        return await super.open()
    }
    
    override func open() async -> String? {
        self.initVal = ""
        return await super.open()
    }
}

extension String: @retroactive Error {}
extension String: @retroactive LocalizedError {
    public var errorDescription: String? { return self }
        
    private static var enBundle : Bundle? = {
        let language = "en"
        let path = Bundle.main.path(forResource:language, ofType: "lproj")
        let bundle = Bundle(path: path!)
        return bundle
    }()
    
    var loc: String {
        let message = NSLocalizedString(self, comment: "")
        if message != self {
            return message
        }

        if let forcedString = String.enBundle?.localizedString(forKey: self, value: nil, table: nil){
            return forcedString
        }else {
            return self
        }
    }
    
    func localizeWithFormat(_ arguments: CVarArg...) -> String{
        String.localizedStringWithFormat(self.loc, arguments)
    }
    
    func sanitizeNonACSII() -> String  {
        filter { $0.isASCII }
    }
}

extension UTType {
    static let ipa = UTType(filenameExtension: "ipa")!
    static let tipa = UTType(filenameExtension: "tipa")!
    static let dylib = UTType(filenameExtension: "dylib")!
    static let deb = UTType(filenameExtension: "deb")!
    static let lcFramework = UTType(filenameExtension: "framework", conformingTo: .package)!
    static let p12 = UTType(filenameExtension: "p12")!
}

extension UIColor {
    /// Dynamic card/tile background color normalized away from both
    /// the system background and the label color on top of it.
    ///
    /// Icon-derived colors can be near-black (dark icons) or
    /// near-white (light icons); used at 0.16–0.5 alpha over the
    /// system background they collapse into it (pure black card in
    /// dark mode). This clamps the color's relative luminance into
    /// a band that stays clearly distinct from the background after
    /// alpha compositing while keeping label text readable:
    /// dark mode 0.10–0.32 (white label), light mode 0.08–0.38
    /// (black label). Luminance (not HSB brightness) is what is
    /// clamped, so dark blues/purples get lifted more than yellows.
    /// Achromatic colors (black/white/gray icons) become a neutral
    /// mid gray with a hint of the original hue instead of pure
    /// black/white. Applied at the use site, so colors already in
    /// the persisted cache are corrected too.
    func normalizedCardColor(darkMode: Bool) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha),
              alpha > 0.01 else {
            return self
        }

        if saturation < 0.08 {
            return UIColor(
                hue: hue,
                saturation: min(saturation * 2, 0.10),
                brightness: darkMode ? 0.58 : 0.55,
                alpha: 1
            )
        }

        let clampedSaturation = min(max(saturation, 0.30), 0.85)
        var clampedBrightness = darkMode
            ? min(max(brightness, 0.45), 0.90)
            : min(max(brightness, 0.35), 0.85)
        let luminanceRange: ClosedRange<CGFloat> = darkMode ? 0.10...0.32 : 0.08...0.38

        func luminance(brightness: CGFloat) -> CGFloat {
            let color = UIColor(
                hue: hue,
                saturation: clampedSaturation,
                brightness: brightness,
                alpha: 1
            )
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var componentAlpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &componentAlpha)
            func linearize(_ component: CGFloat) -> CGFloat {
                component <= 0.03928
                    ? component / 12.92
                    : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(red)
                + 0.7152 * linearize(green)
                + 0.0722 * linearize(blue)
        }

        for _ in 0..<32 {
            let current = luminance(brightness: clampedBrightness)
            if luminanceRange.contains(current) {
                break
            }
            clampedBrightness = current < luminanceRange.lowerBound
                ? min(clampedBrightness * 1.08, 1)
                : max(clampedBrightness * 0.92, 0.05)
        }

        return UIColor(
            hue: hue,
            saturation: clampedSaturation,
            brightness: clampedBrightness,
            alpha: 1
        )
    }
}

extension Color {
    func normalizedCardColor(darkMode: Bool) -> Color {
        Color(uiColor: UIColor(self).normalizedCardColor(darkMode: darkMode))
    }

    func readableTextColor() -> Color {
        let color = Color(.systemBackground)
        let percentage = 0.5
        
        // https://stackoverflow.com/a/78649412
        let components1 = UIColor(self).cgColor.components!
        var bgR: CGFloat = 0, bgG: CGFloat = 0, bgB: CGFloat = 0, bgA: CGFloat = 0
        UIColor(color).getRed(&bgR, green: &bgG, blue: &bgB, alpha: &bgA)
        var red = (1.0 - percentage) * components1[0] + percentage * bgR
        var green = (1.0 - percentage) * components1[1] + percentage * bgG
        var blue = (1.0 - percentage) * components1[2] + percentage * bgB
        //var alpha = (1.0 - percentage) * components1[3] + percentage * bgA
        //UIColor(mix(with: Color(.systemBackground), by: 0.5)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        
        let brightness = (0.2126*red + 0.7152*green + 0.0722*blue);
        let brightnessOffset = brightness < 0.5 ? 0.4 : -0.4
        red = min(Double(red) + brightnessOffset, 1.0)
        green = min(Double(green) + brightnessOffset, 1.0)
        blue = min(Double(blue) + brightnessOffset, 1.0)
        return Color(red: red, green: green, blue: blue)
    }
}

/// Icon-derived tint for source app cards: the single dynamic
/// color source for every display mode and the detail page.
/// Declared app/source tintColor used to win where present, so
/// the same app colored by its source's tint in grouped mode
/// but by its icon average in the flat/updatable lists (where
/// GitHub repository sources, which declare no tint, dominate)
/// — three categories, different colors. Now the icon's
/// average color always wins and a declared tint is only the
/// fallback while the icon loads or if it fails, so one app is
/// one color everywhere. The card still runs it through
/// normalizedCardColor. Results are cached per icon URL for
/// the process lifetime, with a synchronous lookup so a card
/// recreated by switching categories starts on the cached
/// color instead of flashing native.
enum LCSourceIconColor {
    private static let cache = NSCache<NSURL, UIColor>()

    static func cachedColor(for url: URL?) -> Color? {
        guard let url, let cached = cache.object(forKey: url as NSURL) else {
            return nil
        }
        return Color(uiColor: cached)
    }

    static func color(for url: URL) async -> Color? {
        if let cached = cache.object(forKey: url as NSURL) {
            return Color(uiColor: cached)
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data),
              let color = averageColor(of: image) else {
            return nil
        }
        cache.setObject(color, forKey: url as NSURL)
        return Color(uiColor: color)
    }

    /// 1x1 average, un-premultiplied so transparent icon corners
    /// do not drag the color toward black.
    private static func averageColor(of image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else {
            return nil
        }
        var pixelData = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixelData,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let alpha = CGFloat(pixelData[3]) / 255
        guard alpha > 0.01 else {
            return nil
        }
        return UIColor(
            red: min(CGFloat(pixelData[0]) / 255 / alpha, 1),
            green: min(CGFloat(pixelData[1]) / 255 / alpha, 1),
            blue: min(CGFloat(pixelData[2]) / 255 / alpha, 1),
            alpha: 1
        )
    }
}

struct ImageDocument: FileDocument {
    var data: Data
    
    static var readableContentTypes: [UTType] {
        [UTType.image] // Specify that the document supports image files
    }
    
    // Initialize with data
    init(uiImage: UIImage) {
        self.data = uiImage.pngData()!
    }
    
    // Function to read the data from the file
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }
    
    // Write data to the file
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}


struct SiteAssociationDetailItem : Codable {
    var appID: String?
    var appIDs: [String]?
    
    func getBundleIds() -> [String] {
        var ans : [String] = []
        // get rid of developer id
        if let appID = appID, appID.count > 11 {
            let index = appID.index(appID.startIndex, offsetBy: 11)
            let modifiedString = String(appID[index...])
            ans.append(modifiedString)
        }
        if let appIDs = appIDs {
            for appID in appIDs {
                if appID.count > 11 {
                    let index = appID.index(appID.startIndex, offsetBy: 11)
                    let modifiedString = String(appID[index...])
                    ans.append(modifiedString)
                }
            }
        }
        return ans
    }
}

struct AppLinks : Codable {
    var details : [SiteAssociationDetailItem]?
}

struct SiteAssociation : Codable {
    var applinks: AppLinks?
}


struct JITStreamerEBLaunchAppResponse : Codable {
    let ok: Bool
    let launching: Bool
    let position: Int?
    let error: String?
}

struct JITStreamerEBStatusResponse : Codable {
    let ok: Bool
    let done: Bool
    let position: Int?
    let error: String?
}

struct JITStreamerEBMountResponse : Codable {
    let ok: Bool
    let mounting: Bool
    let error: String?
}



public enum LCTabIdentifier: Hashable {
    case sources
    case apps
    case tweaks
    case settings
}


enum BatchMoveError: LocalizedError {
    case emptySource(URL)
    case sourceDoesNotExist(URL)
    case sourceIsNotReachable(URL, underlying: Error)
    case sourceParentIsNotWritable(URL)
    case destinationAlreadyExists(URL)
    case destinationParentDoesNotExist(URL)
    case destinationParentIsNotDirectory(URL)
    case destinationParentIsNotWritable(URL)
    case duplicateSource(URL)
    case duplicateDestination(URL)
    case sourceEqualsDestination(URL)
    case moveWouldPlaceDirectoryInsideItself(source: URL, destination: URL)
    case moveFailed(source: URL, destination: URL, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .emptySource(let url):
            return "Source URL is invalid: \(url)"
        case .sourceDoesNotExist(let url):
            return "Source does not exist: \(url.path)"
        case .sourceIsNotReachable(let url, let error):
            return "Source is not reachable: \(url.path). \(error)"
        case .sourceParentIsNotWritable(let url):
            return "Source parent is not writable: : \(url.path)"
        case .destinationAlreadyExists(let url):
            return "Destination already exists: \(url.path). Delete or rename this file/folder to continue."
        case .destinationParentDoesNotExist(let url):
            return "Destination parent directory does not exist: \(url.path)"
        case .destinationParentIsNotDirectory(let url):
            return "Destination parent is not a directory: \(url.path)"
        case .destinationParentIsNotWritable(let url):
            return "Destination parent is not writable: \(url.path)"
        case .duplicateSource(let url):
            return "Duplicate source URL in move list: \(url.path)"
        case .duplicateDestination(let url):
            return "Duplicate destination URL in move list: \(url.path)"
        case .sourceEqualsDestination(let url):
            return "Source and destination are the same: \(url.path)"
        case .moveWouldPlaceDirectoryInsideItself(let source, let destination):
            return "Cannot move directory \(source.path) inside itself at \(destination.path)"
        case .moveFailed(let source, let destination, let error):
            return "Failed to move \(source.path) to \(destination.path). \(error)"
        }
    }

}
