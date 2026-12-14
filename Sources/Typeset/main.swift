import Foundation

// the paper's faces first, before any text is set anywhere (the copyfit lanes start as soon as the window does)
FontLoader.registerBundledFonts()

if CommandLine.arguments.contains("--snapshot") {
    exit(MainActor.assumeIsolated { Snapshot.run(Array(CommandLine.arguments.dropFirst())) })
}
if CommandLine.arguments.contains("--selftest") {
    exit(MainActor.assumeIsolated { SelfTest.run() })
}
if CommandLine.arguments.contains("--fetch") {
    // `Typeset --fetch <poly.rpi.edu link or headline> [--json] [--photos <folder>]`: what Add from Link or Update
    // reads, see PolyWebHeadless.swift
    exit(PolyWeb.headless(Array(CommandLine.arguments.dropFirst())))
}
if CommandLine.arguments.contains("--draw-pages") {
    // `Typeset --draw-pages <file.typeset> --out <folder>`: what Cloud Sync runs to draw a version's pages
    exit(MainActor.assumeIsolated { DrawPages.run(Array(CommandLine.arguments.dropFirst())) })
}
if CommandLine.arguments.contains("--together") { exit(TogetherCheck.run(CommandLine.arguments)) }
if CommandLine.arguments.contains("--live") { exit(LiveHeadless.run()) }
if CommandLine.arguments.contains("--cloud") {
    exit(CloudHeadless.run(Array(CommandLine.arguments.dropFirst())))
}
if CommandLine.arguments.contains("--render") || CommandLine.arguments.contains("--make-components") {
    exit(Headless.run(Array(CommandLine.arguments.dropFirst())))
}
// the system's selections (a chosen row, a focus ring) are grey in Typeset whatever accent the Mac is set to:
// colour in the app means something, and a red accent read as a problem
UserDefaults.standard.set(-1, forKey: "AppleAccentColor")
UserDefaults.standard.set("0.847059 0.847059 0.862745 Graphite", forKey: "AppleHighlightColor")
TypesetApp.main()
