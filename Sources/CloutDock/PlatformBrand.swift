import AppKit
import SwiftUI

// Vector logos are bundled with the app. Source files, brand references and
// attribution are in BrandAssets; none of these images are fetched at runtime.
extension SocialPlatform {
    var hasMonochromeBrand: Bool { [.x, .threads, .github].contains(self) }
    // TikTok's supplied square already includes its own black clear space.
    var brandImageScale: CGFloat { self == .tiktok ? 1 : 0.64 }

    var brandColor: Color {
        switch self {
        case .instagram: return .primary // The logo supplies the official gradient.
        case .tiktok: return Color(red: 0x25 / 255.0, green: 0xF4 / 255.0, blue: 0xEE / 255.0)
        case .linkedin: return Color(red: 0x0A / 255.0, green: 0x66 / 255.0, blue: 0xC2 / 255.0)
        case .youtube: return Color(red: 1, green: 0, blue: 0x33 / 255.0)
        case .twitch: return Color(red: 0x91 / 255.0, green: 0x46 / 255.0, blue: 1)
        case .telegram: return Color(red: 0x2A / 255.0, green: 0xAB / 255.0, blue: 0xEE / 255.0)
        case .x, .threads, .github, .manual: return .primary
        }
    }

    var brandTileColor: Color {
        self == .tiktok ? .black : brandColor.opacity(hasMonochromeBrand ? 0.07 : 0.10)
    }

    var brandImage: NSImage {
        if self == .manual { return NSImage(systemSymbolName: "number", accessibilityDescription: nil)! }
        return PlatformBrandAssets.images[self]!
    }
}

private enum PlatformBrandAssets {
    static let images: [SocialPlatform: NSImage] = Dictionary(uniqueKeysWithValues:
        SocialPlatform.allCases.filter { $0 != .manual }.map { platform in
            guard let url = Bundle.module.url(forResource: platform.rawValue,
                                               withExtension: "pdf", subdirectory: "BrandAssets"),
                  let image = NSImage(contentsOf: url) else {
                preconditionFailure("Missing bundled brand logo: \(platform.rawValue)")
            }
            return (platform, image)
        }
    )
}
