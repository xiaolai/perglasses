import Foundation
import Testing
@testable import PerglassesControl

/// CI architectural invariant tests permanently locking:
/// 1. Compile-time target isolation (`PerglassesCLI` and `PerglassesControlBroker` NEVER directly or
///    transitively depend on `PerglassesLauncher` / `RecipeIR` / `HumanGestureIssuer`).
/// 2. Minimal entitlements (`Resources/Perglasses.entitlements` has zero FDA / EndpointSecurity / NetworkExtension sprawl).
/// 3. Canonical `contracts/constitution-epoch.schema.json` contract integrity.
@Suite("CI Architectural Wall: Target Isolation, Minimal Entitlements & ConstitutionEpoch Schema")
struct TargetIsolationAndEntitlementsTests {
    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Strips `//` and `/* */` comments from Swift source while preserving string literals.
    private static func stripSwiftComments(_ source: String) -> String {
        var out = ""
        let chars = Array(source)
        var i = 0
        var inString = false
        while i < chars.count {
            let ch = chars[i]
            if inString {
                out.append(ch)
                if ch == "\\" && i + 1 < chars.count {
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                if ch == "\"" { inString = false }
                i += 1
                continue
            }
            if ch == "\"" {
                inString = true
                out.append(ch)
                i += 1
                continue
            }
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if ch == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    /// Parses all target declarations and their direct dependencies from `Package.swift`.
    private static func parseTargetDependencyGraph(from packageSwift: String) -> [String: Set<String>] {
        let clean = stripSwiftComments(packageSwift)
        let targetRegex = try! NSRegularExpression(
            pattern: #"\.(?:systemLibrary|target|executableTarget|testTarget)\s*\("#,
            options: []
        )
        let ns = clean as NSString
        let matches = targetRegex.matches(in: clean, range: NSRange(location: 0, length: ns.length))
        var graph: [String: Set<String>] = [:]

        for match in matches {
            let openParen = match.range.location + match.range.length - 1
            guard let block = extractBalancedParens(in: ns, openIndex: openParen) else { continue }
            guard let name = firstCapture(pattern: #"name\s*:\s*"([^"]+)""#, in: block) else { continue }

            var deps = Set<String>()
            if let depRange = block.range(of: #"dependencies\s*:\s*\["#, options: .regularExpression) {
                let depNS = block as NSString
                let openBracket = depNS.range(of: "[", options: [], range: NSRange(depRange, in: block)).location
                if openBracket != NSNotFound,
                   let depList = extractBalancedBrackets(in: depNS, openIndex: openBracket) {
                    // Match both bare string target deps ("PerglassesCore") and `.target(name: "...")`
                    let quoted = allCaptures(pattern: #""([^"]+)""#, in: depList)
                    for q in quoted {
                        deps.insert(q)
                    }
                }
            }
            graph[name] = deps
        }
        return graph
    }

    private static func transitiveDependencies(of target: String, in graph: [String: Set<String>]) -> Set<String> {
        var visited = Set<String>()
        var stack = Array(graph[target] ?? [])
        while let current = stack.popLast() {
            if visited.insert(current).inserted {
                if let children = graph[current] {
                    stack.append(contentsOf: children)
                }
            }
        }
        return visited
    }

    private static func extractBalancedParens(in ns: NSString, openIndex: Int) -> String? {
        var depth = 0
        for i in openIndex..<ns.length {
            let c = ns.character(at: i)
            if c == 40 { depth += 1 }       // '('
            else if c == 41 {               // ')'
                depth -= 1
                if depth == 0 {
                    return ns.substring(with: NSRange(location: openIndex + 1, length: i - openIndex - 1))
                }
            }
        }
        return nil
    }

    private static func extractBalancedBrackets(in ns: NSString, openIndex: Int) -> String? {
        var depth = 0
        for i in openIndex..<ns.length {
            let c = ns.character(at: i)
            if c == 91 { depth += 1 }       // '['
            else if c == 93 {               // ']'
                depth -= 1
                if depth == 0 {
                    return ns.substring(with: NSRange(location: openIndex + 1, length: i - openIndex - 1))
                }
            }
        }
        return nil
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func allCaptures(pattern: String, in text: String) -> [String] {
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            m.numberOfRanges > 1 ? ns.substring(with: m.range(at: 1)) : nil
        }
    }

    @Test("Package.swift transitive dependency wall: PerglassesCLI and PerglassesControlBroker NEVER link PerglassesLauncher")
    func packageSwiftTargetIsolationTransitiveWall() throws {
        let root = Self.repoRoot()
        let pkgSource = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        let graph = Self.parseTargetDependencyGraph(from: pkgSource)

        // Sanity check that key targets were parsed
        #expect(graph["PerglassesCLI"] != nil)
        #expect(graph["PerglassesControlBroker"] != nil)
        #expect(graph["PerglassesLauncher"] != nil)
        #expect(graph["PerglassesControl"] != nil)
        #expect(graph["PerglassesCore"] != nil)

        // Level 0 leaves must have zero internal dependencies
        #expect(graph["PerglassesControl"]?.isEmpty == true)
        #expect(graph["PerglassesCore"]?.isEmpty == true)

        // PerglassesCLI MUST NEVER directly or transitively depend on PerglassesLauncher or PerglassesApp
        let cliTransitive = Self.transitiveDependencies(of: "PerglassesCLI", in: graph)
        #expect(!cliTransitive.contains("PerglassesLauncher"))
        #expect(!cliTransitive.contains("PerglassesApp"))

        // PerglassesControlBroker MUST depend strictly ONLY on PerglassesControl (least-privilege TCB)
        let brokerTransitive = Self.transitiveDependencies(of: "PerglassesControlBroker", in: graph)
        #expect(brokerTransitive == ["PerglassesControl"])
        #expect(!brokerTransitive.contains("PerglassesLauncher"))
        #expect(!brokerTransitive.contains("PerglassesCore"))
        #expect(!brokerTransitive.contains("PerglassesRuntime"))
        #expect(!brokerTransitive.contains("CLlama"))

        // Source-level import wall: zero `import PerglassesLauncher` or `HumanGestureIssuer` in CLI/Broker sources
        for relDir in ["Sources/PerglassesCLI", "Sources/PerglassesControlBroker"] {
            let dirURL = root.appendingPathComponent(relDir, isDirectory: true)
            let enumerator = FileManager.default.enumerator(at: dirURL, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                let src = try String(contentsOf: fileURL, encoding: .utf8)
                let clean = Self.stripSwiftComments(src)
                #expect(!clean.contains("import PerglassesLauncher"), "Forbidden import in \(fileURL.path)")
                #expect(!clean.contains("HumanGestureIssuer"), "Forbidden HumanGestureIssuer reference in \(fileURL.path)")
                #expect(!clean.contains("RecipeIR"), "Forbidden RecipeIR reference in \(fileURL.path)")
            }
        }
    }

    @Test("Resources/Perglasses.entitlements stays strictly minimal with zero FDA, EndpointSecurity, or NetworkExtension sprawl")
    func entitlementsStayMinimalWithoutSprawl() throws {
        let root = Self.repoRoot()
        let entURL = root.appendingPathComponent("Resources/Perglasses.entitlements")
        let data = try Data(contentsOf: entURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dict = try #require(plist as? [String: Any])

        // Strictly only the 4 minimal Hardened Runtime TCC entitlements required by shipped features
        // (Automation/AppleEvents, Microphone voice dictation, opt-in Contacts, opt-in Calendar/Reminders)
        let allowedKeys: Set<String> = [
            "com.apple.security.automation.apple-events",
            "com.apple.security.device.audio-input",
            "com.apple.security.personal-information.addressbook",
            "com.apple.security.personal-information.calendars",
        ]
        #expect(Set(dict.keys) == allowedKeys)
        for key in allowedKeys {
            #expect(dict[key] as? Bool == true, "Expected \(key) to be true")
        }

        let forbiddenKeys = [
            "com.apple.developer.endpoint-security.client",
            "com.apple.developer.networking.networkextension",
            "com.apple.security.files.all",
            "com.apple.security.files.user-selected.read-write",
            "com.apple.security.app-sandbox",
            "com.apple.security.cs.disable-library-validation",
            "com.apple.security.cs.allow-unsigned-executable-memory",
            "com.apple.security.temporary-exception.files.absolute-path.read-write",
        ]
        for forbidden in forbiddenKeys {
            #expect(dict[forbidden] == nil, "Forbidden entitlement sprawl detected: \(forbidden)")
        }
    }

    @Test("contracts/constitution-epoch.schema.json publishes all 5 required Sovereign ABI epoch fields")
    func constitutionEpochSchemaContractIntegrity() throws {
        let root = Self.repoRoot()
        let schemaURL = root.appendingPathComponent("contracts/constitution-epoch.schema.json")
        let data = try Data(contentsOf: schemaURL)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let required = Set((obj["required"] as? [String]) ?? [])
        let props = try #require(obj["properties"] as? [String: Any])

        for field in ["schema_version", "machine_id", "index_gen_id", "world_digest", "reflex_digest", "grant_ledger_hash", "issued_at"] {
            #expect(required.contains(field), "Missing required field \(field) in constitution-epoch.schema.json")
            #expect(props[field] != nil, "Missing property \(field) in constitution-epoch.schema.json")
        }
    }
}
