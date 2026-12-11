//
//  FrameGrabber.swift
//  Flickerless
//
//  Runs the camera for the preview, saves snapshots and measures "flicker":
//  rolling bands caused by mains-powered lights change the brightness of whole rows
//  from one frame to the next, while a still scene does not. The score is the RMS of
//  the frame-to-frame change of each row's mean brightness (after removing the overall
//  brightness change). Lower is better; only compare scores of the same scene.
//

import Foundation
import AVFoundation
import CoreImage
import AppKit

final class FrameGrabber: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published private(set) var running = false
    @Published private(set) var lastError: String?

    private let queue = DispatchQueue(label: "Flickerless.frames")
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var deviceID: String?

    private var profiles: [[Double]] = []
    private var profilesWanted = 0
    private var profilesDone: (([[Double]]) -> Void)?

    static var snapshotFolder: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        return pictures.appendingPathComponent("Flickerless", isDirectory: true)
    }

    // MARK: Session

    func start(deviceID: String, completion: ((Bool) -> Void)? = nil) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async {
                    self.lastError = "Camera access denied. Allow it in System Settings › Privacy & Security › Camera."
                    completion?(false)
                }
                return
            }
            self.queue.async {
                let ok = self.configure(deviceID: deviceID)
                DispatchQueue.main.async {
                    self.running = ok
                    completion?(ok)
                }
            }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.lock.lock(); self.latest = nil; self.lock.unlock()
            DispatchQueue.main.async { self.running = false }
        }
    }

    private func configure(deviceID: String) -> Bool {
        if session.isRunning && self.deviceID == deviceID { return true }
        guard let device = AVCaptureDevice(uniqueID: deviceID) else {
            DispatchQueue.main.async { self.lastError = "Camera not found" }
            return false
        }
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw NSError(domain: "Flickerless", code: 1) }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            DispatchQueue.main.async { self.lastError = "Could not open camera: \(error.localizedDescription)" }
            return false
        }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }
        self.deviceID = deviceID
        DispatchQueue.main.async { self.lastError = nil }
        return session.isRunning
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock(); latest = buffer; lock.unlock()

        if profilesWanted > 0 {
            profiles.append(FrameGrabber.rowProfile(buffer))
            profilesWanted -= 1
            if profilesWanted == 0, let done = profilesDone {
                let collected = profiles
                profiles = []
                profilesDone = nil
                DispatchQueue.main.async { done(collected) }
            }
        }
    }

    static func rowProfile(_ buffer: CVPixelBuffer) -> [Double] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        var rows: [Double] = []
        rows.reserveCapacity(height / 2)
        var y = 0
        while y < height {
            let row = pixels + y * stride
            var sum = 0
            var n = 0
            var x = 0
            while x < width {
                let p = row + x * 4   // BGRA
                sum += Int(p[0]) + 2 * Int(p[1]) + Int(p[2])
                n += 4
                x += 6
            }
            rows.append(Double(sum) / Double(max(n, 1)))
            y += 2
        }
        return rows
    }

    /// Collects `frames` consecutive frames and returns the flicker score.
    func measureFlicker(frames: Int = 24, completion: @escaping (Double?) -> Void) {
        guard running else { completion(nil); return }
        queue.async {
            self.profiles = []
            self.profilesDone = { profiles in completion(FrameGrabber.flickerScore(profiles)) }
            self.profilesWanted = frames
        }
    }

    static func flickerScore(_ profiles: [[Double]]) -> Double? {
        guard profiles.count >= 2 else { return nil }
        var total = 0.0
        var pairs = 0
        for i in 1..<profiles.count {
            let a = profiles[i - 1], b = profiles[i]
            guard a.count == b.count, !a.isEmpty else { continue }
            var diff = zip(b, a).map { $0 - $1 }
            let mean = diff.reduce(0, +) / Double(diff.count)
            diff = diff.map { $0 - mean }
            total += sqrt(diff.reduce(0) { $0 + $1 * $1 } / Double(diff.count))
            pairs += 1
        }
        return pairs > 0 ? total / Double(pairs) : nil
    }

    // MARK: Snapshots

    func snapshot(label: String) -> URL? {
        lock.lock(); let buffer = latest; lock.unlock()
        guard let buffer = buffer else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let data = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [:]) else { return nil }
        let folder = FrameGrabber.snapshotFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "\(formatter.string(from: Date())) \(label).jpg"
        let url = folder.appendingPathComponent(name)
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}
