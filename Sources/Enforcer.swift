//
//  Enforcer.swift
//  Flickerless
//
//  Keeps the chosen anti-flicker setting on the camera. Cameras forget it whenever
//  they lose power or reset (monitor sleep, Mac sleep, replugging, and with some
//  cameras every time an app starts the video stream), and some apps write their own
//  value. So instead of writing once, this re-checks on every such event and on a
//  short timer, and writes the value back only when it differs.
//

import Foundation
import AVFoundation
import AppKit
import ServiceManagement

struct CameraEntry: Identifiable, Hashable {
    let id: String
    let name: String
}

final class Enforcer: ObservableObject {
    @Published var cameras: [CameraEntry] = []
    @Published var selectedID: String {
        didSet {
            guard oldValue != selectedID else { return }
            defaults.set(selectedID, forKey: Keys.camera)
            connect(reason: "camera selected")
        }
    }
    @Published var target: PowerLine {
        didSet {
            guard oldValue != target else { return }
            defaults.set(target.rawValue, forKey: Keys.target)
            log("Target set to \(target.label)")
            check(reason: "setting changed", countAsReset: false)
        }
    }
    @Published var enforce: Bool {
        didSet { defaults.set(enforce, forKey: Keys.enforce); restartTimer() }
    }
    @Published var interval: Double {
        didSet { defaults.set(interval, forKey: Keys.interval); restartTimer() }
    }
    @Published var launchAtLogin: Bool = false

    @Published private(set) var reportedRaw: Int?
    @Published private(set) var supportedMax: Int?
    @Published private(set) var supportedMin: Int?
    @Published private(set) var connectedName: String?
    @Published private(set) var problem: String?
    @Published private(set) var resetCount = 0
    @Published private(set) var lastReset: Date?
    @Published private(set) var logLines: [String] = []

    /// Set while an A/B test is switching the value on purpose.
    var paused = false

    private let defaults = UserDefaults.standard
    private var camera: PowerLineControl?
    private var timer: Timer?
    private var inUseObservation: NSKeyValueObservation?
    private var reconnectPending = false

    private enum Keys {
        static let camera = "cameraID"
        static let target = "target"
        static let enforce = "enforce"
        static let interval = "interval"
        static let wantsLogin = "wantsLaunchAtLogin"
    }

    init() {
        Enforcer.migrateSettingsFromOldName()
        selectedID = defaults.string(forKey: Keys.camera) ?? ""
        target = PowerLine(rawValue: defaults.object(forKey: Keys.target) as? Int ?? 1) ?? .hz50
        enforce = defaults.object(forKey: Keys.enforce) as? Bool ?? true
        let savedInterval = defaults.double(forKey: Keys.interval)
        interval = savedInterval > 0 ? savedInterval : 3
        if #available(macOS 13.0, *) {
            // The login item points at the app's location, so register again after the
            // app was moved.
            let wanted = defaults.bool(forKey: Keys.wantsLogin) || SMAppService.mainApp.status == .enabled
            let path = Bundle.main.bundlePath
            if wanted && defaults.string(forKey: "loginItemPath") != path {
                try? SMAppService.mainApp.unregister()
                try? SMAppService.mainApp.register()
                defaults.set(true, forKey: Keys.wantsLogin)
                defaults.set(path, forKey: "loginItemPath")
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    /// Earlier builds were called PowerLineFix (bundle id local.harsha.PowerLineFix).
    /// Copy their settings once so nothing has to be set up again.
    private static func migrateSettingsFromOldName() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedOldSettings") else { return }
        defaults.set(true, forKey: "migratedOldSettings")
        guard let old = UserDefaults(suiteName: "local.harsha.PowerLineFix") else { return }
        for key in [Keys.camera, Keys.target, Keys.enforce, Keys.interval, Keys.wantsLogin, "mirrorPreview"] {
            if defaults.object(forKey: key) == nil, let value = old.persistentDomain(forName: "local.harsha.PowerLineFix")?[key] {
                defaults.set(value, forKey: key)
            }
        }
    }

    // MARK: Lifecycle

    func start() {
        refreshCameras()
        if !cameras.contains(where: { $0.id == selectedID }), let best = bestGuess() {
            selectedID = best   // didSet connects
        } else {
            connect(reason: "app started")
        }

        let center = NotificationCenter.default
        center.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) { [weak self] note in
            guard let self = self else { return }
            let device = note.object as? AVCaptureDevice
            self.log("Camera connected: \(device?.localizedName ?? "?")")
            self.refreshCameras()
            if let device = device, device.uniqueID == self.selectedID || self.camera == nil {
                if self.cameras.contains(where: { $0.id == self.selectedID }) == false, let best = self.bestGuess() {
                    self.selectedID = best
                }
                // Give the camera a moment to finish booting before talking to it.
                self.after(1.5) { self.connect(reason: "camera reconnected") }
                self.after(5) { self.check(reason: "camera reconnected") }
            }
        }
        center.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: .main) { [weak self] note in
            guard let self = self else { return }
            let device = note.object as? AVCaptureDevice
            self.log("Camera disconnected: \(device?.localizedName ?? "?")")
            if device?.uniqueID == self.selectedID {
                self.camera = nil
                self.inUseObservation = nil
                self.connectedName = nil
                self.reportedRaw = nil
                self.problem = "Camera disconnected – waiting for it to come back"
            }
            self.refreshCameras()
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.after(2) { self.check(reason: "Mac/display woke up") }
                self.after(8) { self.check(reason: "Mac/display woke up") }
            }
        }
        restartTimer()
    }

    func refreshCameras() {
        cameras = UVCCamera.externalCameras().map { CameraEntry(id: $0.uniqueID, name: $0.localizedName) }
    }

    private func bestGuess() -> String? {
        let preferred = cameras.first {
            let n = $0.name.lowercased()
            return n.contains("samsung") || n.contains("slimfit") || n.contains("slim fit")
        }
        return (preferred ?? cameras.first)?.id
    }

    private func restartTimer() {
        timer?.invalidate()
        timer = nil
        guard enforce else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(interval, 1), repeats: true) { [weak self] _ in
            self?.check(reason: "periodic check")
        }
    }

    // MARK: Connecting

    func connect(reason: String) {
        camera = nil
        inUseObservation = nil
        reportedRaw = nil
        guard !selectedID.isEmpty, let device = AVCaptureDevice(uniqueID: selectedID) else {
            connectedName = nil
            problem = cameras.isEmpty ? "No USB camera found" : "Choose a camera"
            return
        }
        do {
            let cam = try UVCCamera(device: device)
            camera = cam
            connectedName = cam.name
            problem = nil
            let range = cam.powerLineRange()
            supportedMax = range.max
            supportedMin = range.min
            var info = String(format: "Opened %@ (VID %04X PID %04X, unit %d, interface %d)",
                              cam.name, cam.vendorID, cam.productID, cam.processingUnitID, cam.interfaceNumber)
            if let max = range.max { info += ", supports 0…\(max)" }
            if let def = range.def { info += ", camera default \(PowerLine.label(for: def))" }
            if cam.advertisesPowerLine == false { info += " – note: descriptor does not list anti-flicker support" }
            log(info)

            // Re-check right after any app starts or stops using the camera,
            // since that is when many cameras reset their settings.
            inUseObservation = device.observe(\.isInUseByAnotherApplication, options: [.new]) { [weak self] dev, _ in
                let inUse = dev.isInUseByAnotherApplication
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.log(inUse ? "Another app started using the camera" : "Other app stopped using the camera")
                    for delay in [0.3, 1.5, 4.0] {
                        self.after(delay) { self.check(reason: inUse ? "camera stream started" : "camera stream stopped") }
                    }
                }
            }
            check(reason: reason, countAsReset: false)
        } catch {
            connectedName = device.localizedName
            problem = error.localizedDescription
            log("Could not open \(device.localizedName): \(error.localizedDescription)")
        }
    }

    // MARK: Checking

    /// Reads the camera's value and writes the target back if it differs.
    func check(reason: String, countAsReset: Bool = true) {
        guard !paused else { return }
        guard let cam = camera else {
            scheduleReconnect()
            return
        }
        do {
            switch try Enforcer.enforce(target, on: cam) {
            case .alreadySet(let value):
                reportedRaw = value
            case .corrected(let value):
                reportedRaw = target.rawValue
                if countAsReset {
                    resetCount += 1
                    lastReset = Date()
                    log("Camera had changed to \(PowerLine.label(for: value)) (\(reason)) – put back to \(target.label)")
                } else {
                    log("Set \(PowerLine.label(for: value)) → \(target.label) (\(reason))")
                }
                problem = nil
            case .refused(_, let after):
                reportedRaw = after
                problem = "Camera accepted the write but still reports \(PowerLine.label(for: after))"
                log(problem!)
            }
        } catch {
            log("Talking to the camera failed (\(error.localizedDescription)) – reopening it")
            camera = nil
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard !reconnectPending else { return }
        reconnectPending = true
        after(2) {
            self.reconnectPending = false
            self.refreshCameras()
            if self.camera == nil, self.cameras.contains(where: { $0.id == self.selectedID }) {
                self.connect(reason: "reopened")
            }
        }
    }

    /// Writes a value without changing the saved target (used by the A/B test).
    func writeTemporarily(_ value: PowerLine) -> Bool {
        guard let cam = camera else { return false }
        do {
            try cam.setPowerLine(value.rawValue)
            reportedRaw = try cam.getPowerLine()
            return reportedRaw == value.rawValue
        } catch {
            log("Write failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Login item

    func setLaunchAtLogin(_ on: Bool) {
        guard #available(macOS 13.0, *) else {
            log("Start at login needs macOS 13 or newer – add the app under System Settings › General › Login Items instead")
            return
        }
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log("Login item change failed: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        defaults.set(on, forKey: Keys.wantsLogin)
        defaults.set(Bundle.main.bundlePath, forKey: "loginItemPath")
        if on && SMAppService.mainApp.status == .requiresApproval {
            log("macOS wants you to approve it in System Settings › General › Login Items")
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    // MARK: Utilities

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "\(formatter.string(from: Date()))  \(message)"
        logLines.append(line)
        if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
        NSLog("Flickerless: %@", message)
    }

    func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

// MARK: - Enforce step (no UI state, so it can be unit tested)

enum EnforceOutcome: Equatable {
    /// The camera already had the target value; nothing was written.
    case alreadySet(Int)
    /// The camera had another value (`from`); the target was written and read back.
    case corrected(from: Int)
    /// The target was written but the camera still reports `now`.
    case refused(from: Int, now: Int)
}

extension Enforcer {
    /// Reads the camera and writes `target` only if it differs, then reads it back.
    static func enforce(_ target: PowerLine, on cam: PowerLineControl) throws -> EnforceOutcome {
        let value = try cam.getPowerLine()
        guard value != target.rawValue else { return .alreadySet(value) }
        try cam.setPowerLine(target.rawValue)
        let after = try cam.getPowerLine()
        return after == target.rawValue ? .corrected(from: value) : .refused(from: value, now: after)
    }
}
