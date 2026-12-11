//
//  Unit tests for Flickerless. No camera needed.
//  Run with:  ./build.sh test
//
//  A tiny self-contained test runner is used instead of XCTest, because XCTest
//  only ships with full Xcode and this project builds with the Command Line Tools.
//

import Foundation
import CoreVideo

// MARK: - Runner

var failedTests: [String] = []
var passedCount = 0
var currentFailures: [String] = []

func test(_ name: String, _ body: () throws -> Void) {
    currentFailures = []
    do { try body() } catch { currentFailures.append("threw \(error)") }
    if currentFailures.isEmpty {
        passedCount += 1
        print("  ✓ \(name)")
    } else {
        failedTests.append(name)
        print("  ✗ \(name)")
        currentFailures.forEach { print("      \($0)") }
    }
}

func expect(_ condition: Bool, _ message: String = "", line: UInt = #line) {
    if !condition { currentFailures.append("line \(line): expectation failed \(message)") }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, line: UInt = #line) {
    if actual != expected { currentFailures.append("line \(line): expected \(expected), got \(actual)") }
}

func expectNil<T>(_ value: T?, line: UInt = #line) {
    if let value = value { currentFailures.append("line \(line): expected nil, got \(value)") }
}

func expectThrows<T>(_ body: () throws -> T, line: UInt = #line) {
    if (try? body()) != nil { currentFailures.append("line \(line): expected an error") }
}

func section(_ name: String) { print("\n\(name)") }

// MARK: - Fake camera

final class FakeCamera: PowerLineControl {
    var value: Int
    var acceptsWrites = true
    var failing = false
    private(set) var writes: [Int] = []

    init(_ value: Int) { self.value = value }

    func getPowerLine() throws -> Int {
        if failing { throw UVCError.request(-536870212) }   // kIOReturnError
        return value
    }

    func setPowerLine(_ newValue: Int) throws {
        if failing { throw UVCError.request(-536870212) }
        writes.append(newValue)
        if acceptsWrites { value = newValue }
    }
}

// MARK: - Descriptor helpers

/// A configuration descriptor shaped like a typical UVC webcam
/// (config, IAD, VideoControl interface, VC header, input terminal, processing unit,
/// then a VideoStreaming interface).
func webcamDescriptor(vcInterface: UInt8 = 0,
                      unitID: UInt8 = 2,
                      controlSize: UInt8 = 2,
                      controls: [UInt8] = [0x7F, 0x04],
                      vcSubclass: UInt8 = 0x01) -> [UInt8] {
    var body: [UInt8] = []
    body += [8, 0x0B, vcInterface, 2, 0x0E, 0x03, 0, 0]                        // interface association
    body += [9, 0x04, vcInterface, 0, 1, 0x0E, vcSubclass, 0, 0]               // VideoControl interface
    body += [13, 0x24, 0x01, 0x10, 0x01, 0x4D, 0x00, 0x80, 0x8D, 0x5B, 0x00, 1, vcInterface + 1]  // VC header
    body += [18, 0x24, 0x02, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0x0E, 0x20, 0x00]          // camera terminal
    let pu: [UInt8] = [0x24, 0x05, unitID, 1, 0, 0, controlSize] + controls + [0]                 // processing unit
    body += [UInt8(pu.count + 1)] + pu
    body += [9, 0x04, vcInterface + 1, 0, 0, 0x0E, 0x02, 0, 0]                 // VideoStreaming interface
    let total = 9 + body.count
    return [9, 0x02, UInt8(total & 0xFF), UInt8(total >> 8), 2, 1, 0, 0x80, 250] + body
}

// MARK: - Flicker helpers

/// Row brightness of one frame with horizontal bands at `phase` (like mains flicker rolling down the image).
func bandedRows(count: Int = 200, base: Double = 120, amplitude: Double, phase: Double) -> [Double] {
    (0..<count).map { y in base + amplitude * sin(Double(y) / 12.0 + phase) }
}

// MARK: - Tests

section("Anti-flicker values (UVC PU_POWER_LINE_FREQUENCY_CONTROL)")

test("raw values match the UVC spec") {
    expectEqual(PowerLine.off.rawValue, 0)
    expectEqual(PowerLine.hz50.rawValue, 1)
    expectEqual(PowerLine.hz60.rawValue, 2)
    expectEqual(PowerLine.auto.rawValue, 3)
}

test("labels") {
    expectEqual(PowerLine.hz50.label, "50 Hz")
    expectEqual(PowerLine.hz60.label, "60 Hz")
    expectEqual(PowerLine.label(for: 0), "Off")
    expectEqual(PowerLine.label(for: 3), "Auto")
    expectEqual(PowerLine.label(for: 9), "unknown (9)")
}

test("command-line values are understood") {
    for arg in ["50", "50hz", "50Hz", "1"] { expectEqual(PowerLine(argument: arg), .hz50) }
    for arg in ["60", "60HZ", "2"] { expectEqual(PowerLine(argument: arg), .hz60) }
    for arg in ["off", "OFF", "0", "disabled"] { expectEqual(PowerLine(argument: arg), .off) }
    for arg in ["auto", "Auto", "3"] { expectEqual(PowerLine(argument: arg), .auto) }
    for arg in ["", "55", "fifty", "4"] { expectNil(PowerLine(argument: arg)) }
}

section("Camera model ID")

test("reads vendor and product from a UVC model ID") {
    let ids = try UVCCamera.parseModelID("UVC Camera VendorID_1256 ProductID_8403")
    expectEqual(ids.0, 1256)   // 0x04E8 Samsung
    expectEqual(ids.1, 8403)
}

test("rejects cameras that are not UVC") {
    expectThrows { try UVCCamera.parseModelID("FaceTime HD Camera") }
    expectThrows { try UVCCamera.parseModelID("VendorID_ ProductID_") }
}

section("USB descriptor parsing")

test("finds the processing unit and interface of a typical webcam") {
    let parsed = UVCCamera.parseDescriptor(bytes: webcamDescriptor())
    expectEqual(parsed?.unit, 2)
    expectEqual(parsed?.interface, 0)
    expectEqual(parsed?.powerLineBit, true)
}

test("uses the VideoControl interface number, not 0") {
    let parsed = UVCCamera.parseDescriptor(bytes: webcamDescriptor(vcInterface: 3, unitID: 5))
    expectEqual(parsed?.unit, 5)
    expectEqual(parsed?.interface, 3)
}

test("reports when the camera does not advertise anti-flicker") {
    let parsed = UVCCamera.parseDescriptor(bytes: webcamDescriptor(controls: [0xFF, 0x03]))
    expectEqual(parsed?.powerLineBit, false)
}

test("cannot tell from a 1-byte control bitmap") {
    let parsed = UVCCamera.parseDescriptor(bytes: webcamDescriptor(controlSize: 1, controls: [0x7F]))
    expect(parsed != nil)
    expectNil(parsed?.powerLineBit)
}

test("ignores look-alike descriptors outside a VideoControl interface") {
    // Subclass 0x02 = VideoStreaming, where subtype 0x05 means something else.
    expectNil(UVCCamera.parseDescriptor(bytes: webcamDescriptor(vcSubclass: 0x02)))
}

test("survives broken or empty descriptors") {
    expectNil(UVCCamera.parseDescriptor(bytes: []))
    expectNil(UVCCamera.parseDescriptor(bytes: [0, 0, 0, 0]))
    expectNil(UVCCamera.parseDescriptor(bytes: [9, 0x02, 200]))                 // claims more than it has
    let full = webcamDescriptor()
    expectNil(UVCCamera.parseDescriptor(bytes: Array(full.prefix(40))))       // cut off before the unit
}

section("Keeping the camera at the chosen value")

test("does nothing when the camera is already right") {
    let cam = FakeCamera(PowerLine.hz50.rawValue)
    expectEqual(try Enforcer.enforce(.hz50, on: cam), .alreadySet(1))
    expectEqual(cam.writes, [])
}

test("puts the camera back after it reset to 60 Hz") {
    let cam = FakeCamera(PowerLine.hz60.rawValue)
    expectEqual(try Enforcer.enforce(.hz50, on: cam), .corrected(from: 2))
    expectEqual(cam.writes, [1])
    expectEqual(cam.value, 1)
}

test("fixes every reset, and only writes when needed") {
    let cam = FakeCamera(PowerLine.hz50.rawValue)
    var corrections = 0
    for step in 0..<12 {
        if step % 4 == 0 { cam.value = PowerLine.hz60.rawValue }   // monitor sleep, replug, another app...
        if case .corrected = try Enforcer.enforce(.hz50, on: cam) { corrections += 1 }
        expectEqual(cam.value, 1)
    }
    expectEqual(corrections, 3)
    expectEqual(cam.writes, [1, 1, 1])
}

test("notices when the camera ignores the write") {
    let cam = FakeCamera(PowerLine.hz60.rawValue)
    cam.acceptsWrites = false
    expectEqual(try Enforcer.enforce(.hz50, on: cam), .refused(from: 2, now: 2))
}

test("passes camera errors up so the app can reconnect") {
    let cam = FakeCamera(1)
    cam.failing = true
    expectThrows { try Enforcer.enforce(.hz50, on: cam) }
}

test("works for every target value") {
    for target in PowerLine.allCases {
        let cam = FakeCamera(target == .hz60 ? 1 : 2)
        _ = try Enforcer.enforce(target, on: cam)
        expectEqual(cam.value, target.rawValue)
    }
}

section("Flicker measurement")

test("needs at least two frames") {
    expectNil(FrameGrabber.flickerScore([]))
    expectNil(FrameGrabber.flickerScore([bandedRows(amplitude: 5, phase: 0)]))
}

test("a still picture scores zero") {
    let frame = bandedRows(amplitude: 0, phase: 0)
    expectEqual(FrameGrabber.flickerScore([frame, frame, frame]), 0)
}

test("auto-exposure brightening the whole frame is not flicker") {
    let frames = (0..<5).map { i in bandedRows(base: 100 + Double(i) * 10, amplitude: 0, phase: 0) }
    expect((FrameGrabber.flickerScore(frames) ?? 99) < 1e-9)
}

test("rolling bands score high, and stronger bands score higher") {
    let weak = (0..<6).map { bandedRows(amplitude: 2, phase: Double($0) * 1.3) }
    let strong = (0..<6).map { bandedRows(amplitude: 8, phase: Double($0) * 1.3) }
    let weakScore = FrameGrabber.flickerScore(weak) ?? 0
    let strongScore = FrameGrabber.flickerScore(strong) ?? 0
    expect(weakScore > 1, "weak \(weakScore)")
    expect(strongScore > weakScore * 3, "strong \(strongScore) vs weak \(weakScore)")
}

test("frames of different sizes are skipped") {
    expectNil(FrameGrabber.flickerScore([[1, 2, 3], [1, 2]]))
}

test("row brightness is read from real BGRA pixel buffers") {
    let width = 60, height = 40
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    guard let pb = buffer else { expect(false, "could not create pixel buffer"); return }
    CVPixelBufferLockBaseAddress(pb, [])
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(pb)
    for y in 0..<height {
        let grey = UInt8(y * 5)
        for x in 0..<width {
            let p = base + y * stride + x * 4
            p[0] = grey; p[1] = grey; p[2] = grey; p[3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])

    let rows = FrameGrabber.rowProfile(pb)
    expectEqual(rows.count, height / 2)           // every second row
    expectEqual(rows.first, 0)
    expectEqual(rows[1], 10)                       // row 2
    expectEqual(rows.last, Double((height - 2) * 5))
}

section("Command line")

test("starts the app normally without CLI arguments") {
    expectNil(CLI.run(["Flickerless"]))
    expectNil(CLI.run(["Flickerless", "-psn_0_12345"]))   // what Finder passes on older macOS
}

test("--help exits cleanly") {
    expectEqual(CLI.run(["Flickerless", "--help"]), 0)
}

// MARK: - Summary

print("\n\(passedCount) passed, \(failedTests.count) failed")
if !failedTests.isEmpty {
    failedTests.forEach { print("  failed: \($0)") }
    exit(1)
}
