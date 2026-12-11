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
if CommandLine.arguments.contains("--render") || CommandLine.arguments.contains("--make-components") {
    exit(Headless.run(Array(CommandLine.arguments.dropFirst())))
}
TypesetApp.main()
