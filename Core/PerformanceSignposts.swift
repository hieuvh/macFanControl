import os

/// Zero-overhead Unified Logging & Instruments Signpost instrumentation.
/// When Instruments is not attached, `OSSignposter` checks compile to a single predicted branch.
enum PerfLog {
    static let subsystem = "com.utility.macfancontrol"
    static let smc = Logger(subsystem: subsystem, category: "smc")
    static let helper = Logger(subsystem: subsystem, category: "helper")
    static let history = Logger(subsystem: subsystem, category: "history")
    static let rules = Logger(subsystem: subsystem, category: "rules")

    static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)
}
