import Foundation

public enum CaptureKey {
    public static let preset = "capture.preset"
    public static let folder = "capture.folder"
    public static let watchFolder = "capture.watchFolder"
    public static let watch = "capture.watch"
    public static let accurateOCR = "capture.accurateOCR"
    public static let replacesOriginal = "capture.serviceReplacesOriginal"
    public static let timeout = "capture.timeout"
    public static let shortcutFamily = "capture.keys"
    public static let retention = "capture.retention"
    public static let recentFiles = "capture.recentFiles"
    public static let drawGesture = "capture.drawGesture"
    public static let videoRecordGesture = "capture.videoRecordGesture"
    public static let drawTools = "capture.drawTools"
    public static let recordSound = "capture.recordSound"
    public static let recordMic = "capture.recordMic"
    public static let recordMicDevice = "capture.recordMicDevice"
    public static let recordSoundDefault = true
    public static let recordMicDefault = true

    public static func corner(_ displayID: UInt32) -> String { "capture.corner-\(displayID)" }
    public static func lastRegion(_ displayID: UInt32) -> String { "capture.last-\(displayID)" }
}
