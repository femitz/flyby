import AppKit
import Foundation

enum TopProcessMetric: String, Equatable, Sendable {
    case cpu
    case memory
}

/// Aggregated process usage entry for the on-demand "why is it high?" view.
struct ProcessEntry: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
}

/// The top consumers of both metrics, read from a single `ps` run.
struct ProcessSnapshot: Equatable, Sendable {
    let cpu: [ProcessEntry]
    let memory: [ProcessEntry]

    subscript(metric: TopProcessMetric) -> [ProcessEntry] {
        switch metric {
        case .cpu: return cpu
        case .memory: return memory
        }
    }
}

enum ProcessMonitor {
    /// Reads the process list off the main thread using `/bin/ps`.
    nonisolated static func snapshot(limit: Int = 4) async -> ProcessSnapshot {
        await Task.detached(priority: .userInitiated) {
            let output = runPS()
            return ProcessSnapshot(
                cpu: topProcesses(fromPSOutput: output, for: .cpu, limit: limit),
                memory: topProcesses(fromPSOutput: output, for: .memory, limit: limit)
            )
        }.value
    }

    @MainActor
    static func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Parses `ps -axo pid=,pcpu=,rss=,comm=` output, groups helper processes under their
    /// owning `.app` name when present, and returns the top `limit` consumers.
    nonisolated static func topProcesses(
        fromPSOutput output: String,
        for metric: TopProcessMetric,
        limit: Int = 4
    ) -> [ProcessEntry] {
        var totals: [String: (cpu: Double, memoryBytes: UInt64)] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Columns: pid, %cpu, rss (in KiB), comm (may contain spaces).
            let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 4,
                  let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")),
                  let rssKiB = UInt64(parts[2]) else { continue }

            let command = String(parts[3])
            let name = displayName(forCommandPath: command)
            guard !name.isEmpty, name != "ps" else { continue }

            var current = totals[name] ?? (0, 0)
            current.cpu += max(0, cpu)
            current.memoryBytes += rssKiB * 1024
            totals[name] = current
        }

        let entries = totals.map { name, values in
            ProcessEntry(id: name, name: name, cpuPercent: values.cpu, memoryBytes: values.memoryBytes)
        }

        let sorted: [ProcessEntry] = switch metric {
        case .cpu:
            entries
                .filter { $0.cpuPercent > 0.05 }
                .sorted { ($0.cpuPercent, $0.memoryBytes) > ($1.cpuPercent, $1.memoryBytes) }
        case .memory:
            entries
                .filter { $0.memoryBytes > 0 }
                .sorted { ($0.memoryBytes, $0.cpuPercent) > ($1.memoryBytes, $1.cpuPercent) }
        }
        return Array(sorted.prefix(max(0, limit)))
    }

    /// Extracts the `.app` bundle name when a command lives inside an app bundle (grouping
    /// browser/Electron helpers under their app), otherwise falls back to the executable name.
    nonisolated static func displayName(forCommandPath path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        if let appComponent = components.first(where: { $0.hasSuffix(".app") }) {
            return String(appComponent.dropLast(4))
        }
        return components.last ?? path
    }

    nonisolated private static func runPS() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,pcpu=,rss=,comm="]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }
}
