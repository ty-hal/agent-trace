import Foundation

enum RouteAccess {
    struct Row: Codable, Equatable {
        let name: String
        let primary: String
        let secondary: String
    }

    static func compare(primary: URL, secondary: URL, project: URL? = nil) -> [Row] {
        let a = inventory(primary, project: project)
        let b = inventory(secondary, project: project)
        return Set(a.keys).union(b.keys).sorted().map {
            Row(name: $0, primary: a[$0] ?? "absent", secondary: b[$0] ?? "absent")
        }
    }

    static func inventory(_ home: URL, project: URL?) -> [String: String] {
        let fm = FileManager.default
        var values = [String: String]()
        var seen = Set<String>()
        func scan(_ folder: URL, inherited: Bool) {
            let origin = inherited ? "project" : "configured"
            for name in ["AGENTS.md", "instructions.md"] where fm.isReadableFile(atPath: folder.appendingPathComponent(name).path) {
                values["Instructions · " + name] = origin
            }
            let skills = folder.appendingPathComponent("skills").resolvingSymlinksInPath()
            for skill in ((try? fm.contentsOfDirectory(at: skills, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) {
                let file = skill.appendingPathComponent("SKILL.md")
                guard seen.insert(file.resolvingSymlinksInPath().path).inserted else { continue }
                values["Skill · " + skill.lastPathComponent] = fm.isReadableFile(atPath: file.path) ? origin : "unavailable"
            }
            let config = folder.appendingPathComponent("config.toml")
            guard let content = try? String(contentsOf: config, encoding: .utf8) else {
                if !inherited { values["Configuration"] = "unavailable" }
                return
            }
            var server: String?
            var section = ""
            for raw in content.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") {
                    server = nil
                    section = line
                    if let match = line.firstMatch(of: #/^\[mcp_servers\.(?:"([^"]+)"|'([^']+)'|([A-Za-z0-9_-]+))(?:\.[^\]]+)?\]\s*(?:#.*)?$/#),
                       let name = match.1 ?? match.2 ?? match.3 {
                        server = "MCP · " + name
                        if let server, values[server] == nil { values[server] = origin }
                    } else if line.hasPrefix("[mcp_servers") { values["MCP syntax"] = "unknown" }
                } else if let server, line.firstMatch(of: #/^enabled\s*=\s*false\s*(?:#.*)?$/#) != nil {
                    values[server] = "disabled"
                } else if let project, section == "[projects.\"\(project.path)\"]", line.hasPrefix("trust_level") {
                    values["Project trust"] = line.contains("\"trusted\"") ? "trusted" : "unknown"
                }
            }
        }
        scan(home, inherited: false)
        if let project {
            scan(project.appendingPathComponent(".codex"), inherited: true)
            scan(project.appendingPathComponent(".agents"), inherited: true)
            if fm.isReadableFile(atPath: project.appendingPathComponent("AGENTS.md").path) {
                values["Project · AGENTS.md"] = "project"
            }
        }
        return values
    }
}
