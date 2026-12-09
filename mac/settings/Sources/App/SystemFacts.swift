// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the diagnostics ask the system about itself: the account's and the computer's names (to take
// them out), the macOS and machine facts of info.json, and the places the logs and crash reports are.

import AppKit
import Darwin
import Foundation
import SystemConfiguration

enum SystemFacts {
    private static func sysctlText(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// The account's own home folder, whatever $HOME says.
    private static func accountHome() -> String? {
        guard let entry = getpwuid(getuid()), let home = entry.pointee.pw_dir else { return nil }
        return String(cString: home)
    }

    private static func computerNames() -> [String] {
        var names: [String] = []
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String? { names.append(name) }
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String? { names.append(name) }
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, 255) == 0 {
            let host = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            names.append(host)
            if let first = host.split(separator: ".").first { names.append(String(first)) }
        }
        // Not a name of this computer.
        return names.filter { $0 != "localhost" && $0 != "local" }
    }

    static func diagnostics(settingsBundle: Bundle, host: InputMethodHost?) -> DiagnosticsFacts {
        let environmentHome = ProcessInfo.processInfo.environment["HOME"]
        var homes: [String] = []
        for home in [environmentHome, accountHome(), NSHomeDirectory()] {
            if let home, home.hasPrefix("/"), home != "/", !homes.contains(home) { homes.append(home) }
        }
        let info = settingsBundle.infoDictionary
        let reports = homes.first.map { URL(fileURLWithPath: $0 + "/Library/Logs/DiagnosticReports", isDirectory: true) }
        let system: [String: JSONValue] = [
            "macos": .string(ProcessInfo.processInfo.operatingSystemVersionString),
            "macos_build": .string(sysctlText("kern.osversion")),
            "machine": .string(sysctlText("hw.model")),
            "processor": .string(sysctlText("machdep.cpu.brand_string")),
            "cpu_count": .int(ProcessInfo.processInfo.processorCount),
            "memory_gb": .int(Int((ProcessInfo.processInfo.physicalMemory + (1 << 29)) >> 30)),
            "preferred_languages": .array(Locale.preferredLanguages.prefix(3).map { .string($0) }),
        ]
        return DiagnosticsFacts(
            homes: homes, userNames: [NSUserName(), NSFullUserName()], computerNames: computerNames(), system: system,
            settingsBundle: settingsBundle.bundleURL, settingsIdentifier: settingsBundle.bundleIdentifier ?? "",
            settingsExecutable: settingsBundle.executableURL?.lastPathComponent ?? "",
            settingsVersion: info?["CFBundleShortVersionString"] as? String ?? "",
            settingsBuild: info?["CFBundleVersion"] as? String ?? "",
            channel: info?[ControlChannelConfig.infoKey] as? String ?? "", host: host,
            crashFolders: reports.map { [$0, $0.appendingPathComponent("Retired", isDirectory: true)] } ?? [],
            engineLogFolder: homes.first.map { URL(fileURLWithPath: $0 + "/Library/Logs/ZhiyiIME", isDirectory: true) })
    }

    /// The data folder a move left a pointer to (read only), in the input method's preferences.
    static func dataFolderPointer(host: InputMethodHost) -> String? {
        guard let name = DiagnosticsAssembly.info(of: host.url)["ZhiyiAppSupportDir"] as? String, !name.isEmpty else { return nil }
        return CFPreferencesCopyAppValue(DiagnosticsAssembly.pointerKey(folderName: name) as CFString,
                                         host.bundleIdentifier as CFString) as? String
    }
}
