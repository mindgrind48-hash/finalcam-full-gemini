import OSLog

/// Centralized OSLog categories for FinalCam modules.
public enum AppLogger {
    private static let subsystem = "com.mindgrind.freshcam"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let permissions = Logger(subsystem: subsystem, category: "permissions")
    public static let camera = Logger(subsystem: subsystem, category: "camera")
    public static let pipeline = Logger(subsystem: subsystem, category: "pipeline")
    public static let modelLab = Logger(subsystem: subsystem, category: "modelLab")
    public static let gallery = Logger(subsystem: subsystem, category: "gallery")
}
