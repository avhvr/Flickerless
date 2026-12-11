//
//  CLI.swift
//  Flickerless
//
//  Command-line mode, handy for checking things from Terminal:
//    Flickerless --list
//    Flickerless --get            [--camera <name part>]
//    Flickerless --set 50|60|off|auto [--camera <name part>]
//    Flickerless --compare        [--camera <name part>]   (measures flicker at 60 Hz and 50 Hz, saves photos)
//

import Foundation
import AVFoundation

enum CLI {
    /// Returns an exit code if the arguments asked for CLI mode, nil to start the app normally.
    static func run(_ args: [String]) -> Int32? {
        let commands = ["--list", "--get", "--set", "--compare", "--help"]
        guard args.contains(where: { commands.contains($0) }) else { return nil }

        if args.contains("--help") {
            print("""
            Flickerless --list
            Flickerless --get [--camera NAME]
            Flickerless --set 50|60|off|auto [--camera NAME]
            Flickerless --compare [--camera NAME]
            """)
            return 0
        }

        let cameras = UVCCamera.externalCameras()
        if args.contains("--list") {
            if cameras.isEmpty { print("No USB cameras found") }
            for device in cameras {
                var line = "\(device.localizedName)  [\(device.modelID)]  id=\(device.uniqueID)"
                if let cam = try? UVCCamera(device: device), let value = try? cam.getPowerLine() {
                    let range = cam.powerLineRange()
                    line += "  anti-flicker=\(PowerLine.label(for: value))"
                    line += "  range=\(range.min.map(String.init) ?? "?")…\(range.max.map(String.init) ?? "?")"
                    line += "  default=\(range.def.map { PowerLine.label(for: $0) } ?? "?")"
                } else {
                    line += "  (cannot read anti-flicker)"
                }
                print(line)
            }
            return 0
        }

        var device = cameras.first
        if let i = args.firstIndex(of: "--camera"), i + 1 < args.count {
            let part = args[i + 1].lowercased()
            device = cameras.first { $0.localizedName.lowercased().contains(part) }
        }
        guard let device = device else {
            fputs("No matching USB camera\n", stderr)
            return 1
        }

        do {
            let cam = try UVCCamera(device: device)
            if args.contains("--get") {
                print("\(cam.name): \(PowerLine.label(for: try cam.getPowerLine()))")
                return 0
            }
            if let i = args.firstIndex(of: "--set") {
                guard i + 1 < args.count, let value = PowerLine(argument: args[i + 1]) else {
                    fputs("--set needs 50, 60, off or auto\n", stderr)
                    return 2
                }
                let before = try cam.getPowerLine()
                try cam.setPowerLine(value.rawValue)
                let after = try cam.getPowerLine()
                print("\(cam.name): \(PowerLine.label(for: before)) -> \(PowerLine.label(for: after))")
                return after == value.rawValue ? 0 : 3
            }
            if args.contains("--compare") {
                return compare(cam: cam, device: device)
            }
        } catch {
            fputs("\(device.localizedName): \(error.localizedDescription)\n", stderr)
            return 1
        }
        return 0
    }

    private static func wait(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static func compare(cam: UVCCamera, device: AVCaptureDevice) -> Int32 {
        let original = (try? cam.getPowerLine()) ?? PowerLine.hz50.rawValue
        let grabber = FrameGrabber()
        var started: Bool?
        grabber.start(deviceID: device.uniqueID) { started = $0 }
        let deadline = Date().addingTimeInterval(15)
        while started == nil && Date() < deadline { wait(0.1) }
        guard started == true else {
            fputs("Could not start the camera (\(grabber.lastError ?? "timeout")). Terminal may need camera access.\n", stderr)
            return 1
        }
        wait(2)

        var results: [(PowerLine, Double)] = []
        for value in [PowerLine.hz60, .hz50, .hz60, .hz50] {
            do {
                try cam.setPowerLine(value.rawValue)
            } catch {
                fputs("Could not set \(value.label): \(error.localizedDescription)\n", stderr)
                return 1
            }
            wait(2.5)
            var score: Double?
            var done = false
            grabber.measureFlicker { score = $0; done = true }
            let until = Date().addingTimeInterval(10)
            while !done && Date() < until { wait(0.05) }
            let url = grabber.snapshot(label: "cli-" + value.label.replacingOccurrences(of: " ", with: ""))
            let reported = (try? cam.getPowerLine()).map { PowerLine.label(for: $0) } ?? "?"
            print(String(format: "%@ (camera reports %@): flicker score %.2f  photo: %@",
                         value.label, reported, score ?? -1, url?.path ?? "none"))
            if let score = score { results.append((value, score)) }
        }
        grabber.stop()
        wait(0.5)
        try? cam.setPowerLine(original)
        print("Restored \(PowerLine.label(for: original))")

        let s60 = results.filter { $0.0 == .hz60 }.map { $0.1 }
        let s50 = results.filter { $0.0 == .hz50 }.map { $0.1 }
        if !s60.isEmpty && !s50.isEmpty {
            print(String(format: "Average flicker score  60 Hz: %.2f   50 Hz: %.2f   (lower is better)",
                         s60.reduce(0, +) / Double(s60.count), s50.reduce(0, +) / Double(s50.count)))
        }
        return 0
    }
}
