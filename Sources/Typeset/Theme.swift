import SwiftUI
import AppKit
import CoreText

/// The paper's house style, as it appears on screen.
enum Theme {
    // Colours exactly as InDesign exported them in the PDF.
    static let nameplateRed = Color(red: 0.8226, green: 0.1362, blue: 0.1634)
    static let bylineRed = Color(red: 0.8528, green: 0.2622, blue: 0.1580)
    static let rule = Color.primary.opacity(0.14)

    static let bodySize: CGFloat = 15.5

    static func font(_ postScript: String, size: CGFloat, fallback: Font) -> Font {
        NSFont(name: postScript, size: size) != nil ? .custom(postScript, size: size) : fallback
    }

    static func headline(_ size: CGFloat) -> Font { font("UtopiaStd-SemiboldSubh", size: size, fallback: .system(size: size, weight: .semibold, design: .serif)) }
    static func deck(_ size: CGFloat) -> Font { font("MinionPro-It", size: size, fallback: .system(size: size, design: .serif).italic()) }
    static func byline(_ size: CGFloat) -> Font { font("Raleway-SemiBold", size: size, fallback: .system(size: size, weight: .semibold)) }
    static func bylineTitle(_ size: CGFloat) -> Font { font("MyriadPro-It", size: size, fallback: .system(size: size).italic()) }
    static func caption(_ size: CGFloat) -> Font { font("MinionPro-Bold", size: size, fallback: .system(size: size, weight: .bold, design: .serif)) }
    static func pullQuote(_ size: CGFloat) -> Font { font("Raleway", size: size, fallback: .system(size: size, weight: .light)) }
    static func nameplate(_ size: CGFloat) -> Font { font("Raleway", size: size, fallback: .system(size: size, weight: .light)) }

    static func bodyFont(size: CGFloat, italic: Bool = false, bold: Bool = false) -> NSFont {
        let name = bold ? (italic ? "MinionPro-BoldIt" : "MinionPro-Bold") : (italic ? "MinionPro-It" : "MinionPro-Regular")
        if let f = NSFont(name: name, size: size) { return f }
        var f = NSFont.systemFont(ofSize: size)
        if let serif = f.fontDescriptor.withDesign(.serif) { f = NSFont(descriptor: serif, size: size) ?? f }
        var traits: NSFontDescriptor.SymbolicTraits = []
        if italic { traits.insert(.italic) }
        if bold { traits.insert(.bold) }
        return NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(traits), size: size) ?? f
    }

    /// Body paragraphs as the paper sets them: first-line indent, no space between paragraphs.
    static func bodyParagraphStyle(size: CGFloat) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = size * 1.5
        p.lineHeightMultiple = 1.32
        p.paragraphSpacing = size * 0.25
        return p
    }

    /// Byline titles used in the paper, derived from a staff-box role.
    static func bylineTitle(for role: String) -> String {
        let r = role.lowercased()
        if r.contains("editor in chief") { return "Editor in Chief" }
        if r.contains("managing editor") { return role }
        if r.contains("editor") || r.contains("director") || r.contains("manager") { return role }
        return "Staff Reporter"
    }

    /// Rough length in the paper's columns: about 49 characters a line, 78 lines to a full column.
    static func estimate(_ paragraphs: [String]) -> (lines: Int, columns: Double) {
        let lines = paragraphs.reduce(0) { n, p in
            let chars = Markup.plain(p).count
            return n + (chars == 0 ? 0 : Int((Double(chars) + 6) / 49) + 1)
        }
        return (lines, Double(lines) / 78)
    }
}

enum FontLoader {
    /// Register the paper's fonts bundled with the app (Contents/Resources/Fonts), process-wide.
    static func registerBundledFonts() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where ["otf", "ttf"].contains(url.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
