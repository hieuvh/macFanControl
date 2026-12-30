//
//  main.swift
//  Fan Control Helper CLI
//

import Darwin

func printHelp() {
    let help = """
    SMC Fan Control Helper CLI
    Usage:
      smc-helper set <fanId> <mode> [<speed>]          (mode: 0 = auto, 1 = manual; speed in RPM)
      smc-helper set-batch <fanId>:<mode>[:<speed>]... (apply multiple fan updates in one process)
      smc-helper reset
    """
    print(help)
}

func applyFanSetting(fanId: Int, mode: Int, speed: Int?) -> Bool {
    guard fanId >= 0 && fanId < 10 else {
        fputs("ERROR: Invalid fanId \(fanId) (must be 0...9)\n", stderr)
        return false
    }
    let smc = SMC.shared

    if mode == 0 {
        let success = smc.setFanMode(fanId, mode: .automatic)
        if !success {
            fputs("ERROR: Failed to set Fan \(fanId) to Automatic\n", stderr)
        }
        return success
    } else if mode == 1 {
        guard let targetSpeed = speed, targetSpeed >= 0 else {
            fputs("ERROR: Valid speed in RPM is required for manual mode\n", stderr)
            return false
        }
        let speedSuccess = smc.setFanSpeed(fanId, speed: targetSpeed)
        if !speedSuccess {
            fputs("ERROR: Failed to set Fan \(fanId) speed to \(targetSpeed) RPM\n", stderr)
        }
        return speedSuccess
    } else {
        fputs("ERROR: Invalid mode. Use 0 for auto, 1 for manual.\n", stderr)
        return false
    }
}

func main() {
    let args = CommandLine.arguments
    guard args.count > 1 else {
        printHelp()
        return
    }

    switch args[1] {
    case "set", "SET":
        guard args.count >= 4 else {
            fputs("ERROR: Missing arguments for 'set'\n", stderr)
            printHelp()
            exit(1)
        }
        guard let fanId = Int(args[2]), let mode = Int(args[3]) else {
            fputs("ERROR: Invalid fanId or mode\n", stderr)
            exit(1)
        }
        let speed = args.count > 4 ? Int(args[4]) : nil
        if !applyFanSetting(fanId: fanId, mode: mode, speed: speed) {
            exit(1)
        }
    case "set-batch", "SET-BATCH":
        guard args.count >= 3 else {
            fputs("ERROR: Missing arguments for 'set-batch'\n", stderr)
            printHelp()
            exit(1)
        }
        var allSucceeded = true
        for spec in args.dropFirst(2) {
            let parts = spec.split(separator: ":")
            guard parts.count >= 2,
                  let fanId = Int(parts[0]),
                  let mode = Int(parts[1]) else {
                fputs("ERROR: Invalid batch spec '\(spec)'\n", stderr)
                allSucceeded = false
                continue
            }
            let speed = parts.count >= 3 ? Int(parts[2]) : nil
            if !applyFanSetting(fanId: fanId, mode: mode, speed: speed) {
                allSucceeded = false
            }
        }
        if !allSucceeded {
            exit(1)
        }
    case "reset", "RESET":
        if !SMC.shared.resetFanControl() {
            fputs("ERROR: Failed to reset fan controls\n", stderr)
            exit(1)
        }
    default:
        fputs("ERROR: Unknown command '\(args[1])'\n", stderr)
        printHelp()
        exit(1)
    }
}

main()
