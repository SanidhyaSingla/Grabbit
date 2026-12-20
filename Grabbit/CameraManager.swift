import AVFoundation
import Vision
import CoreGraphics
import SwiftUI
import Combine
import AppKit
import ApplicationServices

class CameraManager: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let captureSession = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sequenceHandler = VNSequenceRequestHandler()
    
    @Published var handStatus: String = "Ready to throw windows..."
    @Published var grabbedWindowRect: CGRect? = nil // For visual highlighting overlay
    
    private enum GestureState {
        case idle
        case grabbed
    }
    private var currentState: GestureState = .idle
    
    private var wristHistory: [CGPoint] = []
    private let historyLimit = 6
    private var grabStartWristPt: CGPoint = .zero
    private var lastValidHandTime: CFTimeInterval = 0
    private let lostHandGracePeriod: CFTimeInterval = 0.25
    
    // Flip to true only if testing AX movement on 1 display
    private let allowSingleDisplayOffset = false
    
    private enum ScreenDirection {
        case left, right
    }
    
    private var hasPromptedForAccessibility = false
    
    override init() {
        super.init()
        let trusted = ensureAccessibilityAccess(promptIfNeeded: true)
        print("[AX] init trusted=\(trusted)")
        setupCamera()
    }
    
    private func ensureAccessibilityAccess(promptIfNeeded: Bool) -> Bool {
        if AXIsProcessTrusted() {
            return true
        }
        guard promptIfNeeded, !hasPromptedForAccessibility else {
            return false
        }
        hasPromptedForAccessibility = true
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
    
    func setupCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureCaptureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.configureCaptureSession()
                    } else {
                        self?.handStatus = "Camera permission denied"
                    }
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async { self.handStatus = "Camera permission denied" }
        @unknown default:
            DispatchQueue.main.async { self.handStatus = "Camera unavailable" }
        }
    }
    
    private func configureCaptureSession() {
        captureSession.sessionPreset = .medium
        
        let device = AVCaptureDevice.default(for: .video) ?? AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices.first
        
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else {
            DispatchQueue.main.async { self.handStatus = "Camera unavailable" }
            return
        }
        
        if captureSession.canAddInput(input) {
            captureSession.addInput(input)
        }
        
        videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "videoQueue"))
        if captureSession.canAddOutput(videoOutput) {
            captureSession.addOutput(videoOutput)
        }
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.captureSession.startRunning()
        }
    }
    
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        
        let handPoseRequest = VNDetectHumanHandPoseRequest()
        handPoseRequest.maximumHandCount = 1
        
        var validHandDetected = false
        
        defer {
            if !validHandDetected, currentState == .grabbed, (now - lastValidHandTime) > lostHandGracePeriod {
                currentState = .idle
                wristHistory.removeAll()
                DispatchQueue.main.async {
                    self.handStatus = "Hand lost — Grab released"
                    self.grabbedWindowRect = nil
                }
            }
        }
        
        do {
            try sequenceHandler.perform([handPoseRequest], on: pixelBuffer, orientation: .up)
            
            guard let observation = handPoseRequest.results?.first else {
                if currentState == .idle {
                    DispatchQueue.main.async { self.handStatus = "No hand detected" }
                }
                return
            }
            
            let recognizedPoints = try observation.recognizedPoints(.all)
            guard let wrist = recognizedPoints[.wrist],
                  let indexTip = recognizedPoints[.indexTip],
                  let middleTip = recognizedPoints[.middleTip],
                  let ringTip = recognizedPoints[.ringTip],
                  let littleTip = recognizedPoints[.littleTip],
                  wrist.confidence > 0.25, indexTip.confidence > 0.25 else { return }
            
            validHandDetected = true
            lastValidHandTime = now
            
            let wristPt = wrist.location
            let avgTipDistance = (
                distance(wristPt, indexTip.location) +
                distance(wristPt, middleTip.location) +
                distance(wristPt, ringTip.location) +
                distance(wristPt, littleTip.location)
            ) / 4.0
            
            let isFist = avgTipDistance < 0.15
            updateWristHistory(wristPt)
            
            if isFist {
                if currentState == .idle {
                    currentState = .grabbed
                    grabStartWristPt = wristPt
                    
                    let rect = fetchActiveWindowRect()
                    print("[GRAB] rect=\(String(describing: rect))")
                    DispatchQueue.main.async {
                        self.grabbedWindowRect = rect
                        self.handStatus = "Window GRABBED ✊"
                    }
                }
            } else {
                if currentState == .grabbed {
                    let displacement = wristPt.x - grabStartWristPt.x
                    let velocity = calculateVelocity()
                    print("[RELEASE] disp=\(displacement) velDx=\(velocity.dx)")
                    
                    if abs(displacement) > 0.05 || abs(velocity.dx) > 0.02 {
                        let throwDirection: ScreenDirection = (displacement > 0 || velocity.dx > 0) ? .right : .left
                        
                        DispatchQueue.main.async {
                            self.handStatus = "THROWN \(throwDirection)!"
                            self.teleportActiveWindow(direction: throwDirection)
                            self.grabbedWindowRect = nil
                        }
                    } else {
                        DispatchQueue.main.async {
                            self.handStatus = "Grab released in place (No throw)"
                            self.grabbedWindowRect = nil
                        }
                    }
                    currentState = .idle
                    wristHistory.removeAll()
                } else {
                    DispatchQueue.main.async { self.handStatus = "Open Hand (Make a fist to grab)" }
                }
            }
            
        } catch {
            print("[VISION] error: \(error)")
        }
    }
    
    private func distance(_ p1: CGPoint, _ p2: CGPoint) -> CGFloat {
        return hypot(p1.x - p2.x, p1.y - p2.y)
    }
    
    private func updateWristHistory(_ pt: CGPoint) {
        wristHistory.append(pt)
        if wristHistory.count > historyLimit {
            wristHistory.removeFirst()
        }
    }
    
    private func calculateVelocity() -> CGVector {
        guard wristHistory.count >= 2,
              let first = wristHistory.first,
              let last = wristHistory.last else { return .zero }
        return CGVector(dx: last.x - first.x, dy: last.y - first.y)
    }
    
    // MARK: - Window Helpers
    private func resolveTargetWindow() -> (pid: pid_t, name: String, window: AXUIElement)? {
        guard ensureAccessibilityAccess(promptIfNeeded: false) else {
            print("[AX] blocked: AXIsProcessTrusted() == false")
            return nil
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            print("[AX] skip: no frontmostApplication")
            return nil
        }
        if frontApp.processIdentifier == NSRunningApplication.current.processIdentifier {
            print("[AX] skip: frontmost app is self")
            return nil
        }
        
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        var focusedWindow: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        if focusErr == .success, let window = focusedWindow {
            return (frontApp.processIdentifier, frontApp.localizedName ?? "App", window as! AXUIElement)
        }
        
        var windowsRef: CFTypeRef?
        let listErr = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        if listErr == .success, let windows = windowsRef as? [AXUIElement], let firstWindow = windows.first {
            return (frontApp.processIdentifier, frontApp.localizedName ?? "App", firstWindow)
        }
        
        print("[AX] no window found for \(frontApp.localizedName ?? "App") (focusErr=\(focusErr.rawValue), listErr=\(listErr.rawValue))")
        return nil
    }
    
    private func fetchActiveWindowRect() -> CGRect? {
        guard let target = resolveTargetWindow() else { return nil }
        return getWindowRect(target.window)
    }
    
    private func getWindowRect(_ window: AXUIElement) -> CGRect {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef)
        AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef)
        
        var origin = CGPoint.zero
        var size = CGSize.zero
        if let posRef = posRef { AXValueGetValue(posRef as! AXValue, .cgPoint, &origin) }
        if let sizeRef = sizeRef { AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }
    
    private func teleportActiveWindow(direction: ScreenDirection) {
        guard let target = resolveTargetWindow() else { return }
        moveWindow(target.window, appName: target.name, direction: direction)
    }

    private func moveWindow(_ window: AXUIElement, appName: String, direction: ScreenDirection) {
        let currentRect = getWindowRect(window)
        
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)
        
        let screenFrames = displays.map { CGDisplayBounds($0) }
        print("[THROW] app=\(appName) dir=\(direction) rect=\(currentRect) displays=\(screenFrames.count)")
        
        guard !screenFrames.isEmpty else { return }
        
        if screenFrames.count == 1 {
            guard allowSingleDisplayOffset else {
                print("[THROW] aborted: only 1 display active")
                return
            }
            let deltaX: CGFloat = (direction == .right) ? 120 : -120
            var newOrigin = CGPoint(x: currentRect.origin.x + deltaX, y: currentRect.origin.y)
            if let posVal = AXValueCreate(.cgPoint, &newOrigin) {
                let err = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
                print("[THROW] single-display move err=\(err.rawValue) newOrigin=\(newOrigin)")
            }
            return
        }
        
        let windowCenter = CGPoint(x: currentRect.midX, y: currentRect.midY)
        let currentScreenFrame = screenFrames.first(where: { $0.contains(windowCenter) })
            ?? screenFrames.min(by: {
                hypot($0.midX - windowCenter.x, $0.midY - windowCenter.y) <
                hypot($1.midX - windowCenter.x, $1.midY - windowCenter.y)
            })!
        
        let sortedScreens = screenFrames.sorted(by: { $0.origin.x < $1.origin.x })
        guard let currentIndex = sortedScreens.firstIndex(where: { $0 == currentScreenFrame }) else { return }
        
        let targetScreenFrame: CGRect
        if direction == .right {
            let nextIndex = currentIndex + 1
            targetScreenFrame = nextIndex < sortedScreens.count ? sortedScreens[nextIndex] : sortedScreens.first!
        } else {
            let prevIndex = currentIndex - 1
            targetScreenFrame = prevIndex >= 0 ? sortedScreens[prevIndex] : sortedScreens.last!
        }
        
        guard targetScreenFrame != currentScreenFrame else {
            print("[THROW] aborted: dest equals current screen")
            return
        }
        
        let newX = targetScreenFrame.origin.x + (targetScreenFrame.width - currentRect.width) / 2
        let newY = targetScreenFrame.origin.y + (targetScreenFrame.height - currentRect.height) / 2
        
        var newOrigin = CGPoint(x: newX, y: newY)
        if let newPosValue = AXValueCreate(.cgPoint, &newOrigin) {
            let err = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, newPosValue)
            print("[THROW] AXSetPosition err=\(err.rawValue) dest=\(targetScreenFrame) newOrigin=\(newOrigin)")
        }
    }
}
