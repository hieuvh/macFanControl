//
//  main.swift
//  Fan Control Helper CLI
//

import Foundation

struct FanJSON: Codable {
    let id: Int
    let name: String
    let currentSpeed: Int
    let minSpeed: Int
    let maxSpeed: Int
    let targetSpeed: Int
    let mode: Int
}

struct SystemStatusJSON: Codable {
    let fans: [FanJSON]
    let cpuTemp: Double?
    let gpuTemp: Double?
    let batteryTemp: Double?
}

func printHelp() {
    let help = """
    SMC Fan Control Helper CLI
    Usage:
      smc-helper get
      smc-helper set <fanId> <mode> [<speed>]          (mode: 0 = auto, 1 = manual; speed in RPM)
      smc-helper set-batch <fanId>:<mode>[:<speed>]... (apply multiple fan updates in one process)
      smc-helper reset
    """
    print(help)
}

func getStatus() {
    let smc = SMC.shared
    
    guard let fanCountVal = smc.getValue("FNum") else {
        print("{}")
        return
    }
    
    let fanCount = Int(fanCountVal)
    var fansList: [FanJSON] = []
    
    for i in 0..<fanCount {
        let name: String
        if i == 0 {
            name = fanCount == 1 ? "Fan" : "Left"
        } else if i == 1 {
            name = "Right"
        } else {
            name = "Fan \(i + 1)"
        }
        let current = Int(smc.getValue("F\(i)Ac") ?? 0)
        let minS = Int(smc.getValue("F\(i)Mn") ?? 0)
        let maxS = Int(smc.getValue("F\(i)Mx") ?? 0)
        let target = Int(smc.getValue("F\(i)Tg") ?? 0)
        
        let modeKey = smc.fanModeKey(i)
        let mode = Int(smc.getValue(modeKey) ?? 0)
        
        fansList.append(FanJSON(
            id: i,
            name: name,
            currentSpeed: current,
            minSpeed: minS,
            maxSpeed: maxS,
            targetSpeed: target,
            mode: mode
        ))
    }
    
    // Prioritize Apple Silicon sensor keys, keeping Intel fallbacks at the end
    let cpuKeys = [
        "Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0C", "Tp0g", "Tp0h", "Te0S",
        "TC0P", "TC0D", "TC0F", "TC1C", "TCAD", "TCBD"
    ]
    let gpuKeys = [
        "Tg05", "Tg0j", "Tg0g", "Tg01", "Tg0c",
        "TG0D", "TG0H", "TG0P"
    ]
    let batteryKeys = [
        "TB0T", "TB1T", "TB2T", "Tw0P", "Ts0P", "Th0H"
    ]
    
    func getFirstValidTemp(keys: [String]) -> Double? {
        for key in keys {
            if let val = smc.getValue(key), val > 0 && val < 150 {
                return val
            }
        }
        return nil
    }
    
    let cpuTemp = getFirstValidTemp(keys: cpuKeys)
    let gpuTemp = getFirstValidTemp(keys: gpuKeys)
    let batteryTemp = getFirstValidTemp(keys: batteryKeys)
    
    let status = SystemStatusJSON(
        fans: fansList,
        cpuTemp: cpuTemp,
        gpuTemp: gpuTemp,
        batteryTemp: batteryTemp
    )
    
    if let jsonData = try? JSONEncoder().encode(status),
       let jsonString = String(data: jsonData, encoding: .utf8) {
        print(jsonString)
    } else {
        print("{}")
    }
}

func applyFanSetting(fanId: Int, mode: Int, speed: Int?) -> Bool {
    guard fanId >= 0 && fanId < 10 else {
        print("ERROR: Invalid fanId \(fanId) (must be 0...9)")
        return false
    }
    let smc = SMC.shared
    
    if mode == 0 {
        let success = smc.setFanMode(fanId, mode: .automatic)
        if success {
            print("SUCCESS: Fan \(fanId) set to Automatic")
        } else {
            print("ERROR: Failed to set Fan \(fanId) to Automatic")
        }
        return success
    } else if mode == 1 {
        guard let targetSpeed = speed, targetSpeed >= 0 else {
            print("ERROR: Valid speed in RPM is required for manual mode")
            return false
        }
        
        // setFanSpeed automatically ensures forced mode & Ftst unlock before writing target RPM
        let speedSuccess = smc.setFanSpeed(fanId, speed: targetSpeed)
        if speedSuccess {
            print("SUCCESS: Fan \(fanId) set to Manual (\(targetSpeed) RPM)")
        } else {
            print("ERROR: Failed to set Fan \(fanId) speed to \(targetSpeed) RPM")
        }
        return speedSuccess
    } else {
        print("ERROR: Invalid mode. Use 0 for auto, 1 for manual.")
        return false
    }
}

func main() {
    let args = CommandLine.arguments
    guard args.count > 1 else {
        printHelp()
        return
    }
    
    let cmd = args[1].lowercased()
    
    switch cmd {
    case "get":
        getStatus()
    case "set":
        guard args.count >= 4 else {
            print("ERROR: Missing arguments for 'set'")
            printHelp()
            exit(1)
        }
        guard let fanId = Int(args[2]), let mode = Int(args[3]) else {
            print("ERROR: Invalid fanId or mode")
            exit(1)
        }
        let speed = args.count > 4 ? Int(args[4]) : nil
        if !applyFanSetting(fanId: fanId, mode: mode, speed: speed) {
            exit(1)
        }
    case "set-batch":
        guard args.count >= 3 else {
            print("ERROR: Missing arguments for 'set-batch'")
            printHelp()
            exit(1)
        }
        var allSucceeded = true
        for spec in args.dropFirst(2) {
            let parts = spec.split(separator: ":")
            guard parts.count >= 2,
                  let fanId = Int(parts[0]),
                  let mode = Int(parts[1]) else {
                print("ERROR: Invalid batch spec '\(spec)'")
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
    case "reset":
        let success = SMC.shared.resetFanControl()
        if success {
            print("SUCCESS: Reset fan controls")
        } else {
            print("ERROR: Failed to reset fan controls")
            exit(1)
        }
    default:
        print("ERROR: Unknown command '\(cmd)'")
        printHelp()
        exit(1)
    }
}

main()
