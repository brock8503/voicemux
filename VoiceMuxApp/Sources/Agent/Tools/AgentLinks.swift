import Foundation

/// `list_links` and `open_link`: the paths and addresses in a pane's recent output, found by the matchers a tap uses,
/// and the one the agent names opened in the preview drawer as a tap on it opens it.
enum AgentLinks {
    static let listName = "list_links"
    static let openName = "open_link"
    /// How far back the links are looked for, in lines (the capture is also capped at 4 KB).
    static let captureLines = 300
    static let maxLinks = 20

    enum Kind: String {
        case web, file, local
    }

    struct Link: Equatable {
        /// From 1, the newest first.
        let number: Int
        let text: String
        let kind: Kind
        let candidate: TerminalPreviewCandidate

        var json: JSONValue {
            .object(["n": .number(Double(number)), "text": .string(text), "kind": .string(kind.rawValue)])
        }
    }

    /// A link found in a line, before it is numbered.
    private struct Found {
        let text: String
        let kind: Kind
        let candidate: TerminalPreviewCandidate
    }

    /// The links in `text` (a pane's output, oldest line first), newest first and numbered from 1, each once, at
    /// most `maxLinks`.
    static func links(in text: String) -> [Link] {
        var seen: Set<String> = []
        var found: [Found] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            for link in links(inLine: Array(line)).reversed() where seen.insert(link.text).inserted {
                found.append(link)
                if found.count == maxLinks { break }
            }
            if found.count == maxLinks { break }
        }
        return found.enumerated().map { Link(number: $0 + 1, text: $1.text, kind: $1.kind, candidate: $1.candidate) }
    }

    /// One line's links, left to right: its addresses, `http(s)` or a bare local one, and its paths, each a run of
    /// the characters an address runs through.
    private static func links(inLine line: [Character]) -> [Found] {
        var result: [Found] = []
        var index = 0
        while index < line.count {
            guard TerminalWebLink.isURLCharacter(line[index]) else {
                index += 1
                continue
            }
            var end = index
            while end < line.count, TerminalWebLink.isURLCharacter(line[end]) { end += 1 }
            result += links(inRun: Array(line[index..<end]))
            index = end
        }
        return result
    }

    private static func links(inRun run: [Character]) -> [Found] {
        let lowered = String(run).lowercased()
        let schemeStarts = ["http://", "https://"].flatMap { scheme in
            lowered.ranges(of: scheme).map { lowered.distance(from: lowered.startIndex, to: $0.lowerBound) }
        }.sorted()
        let addresses = schemeStarts.isEmpty
            ? [TerminalWebLink.localMatch(in: run, covering: run.firstIndex { !"([']".contains($0) } ?? 0)?.match]
            : schemeStarts.map { TerminalWebLink.match(in: run, covering: $0)?.match }
        let matched = addresses.compactMap { $0 }
        guard matched.isEmpty else {
            return matched.map { match in
                // A local address previews through the server, as a tap on one does.
                if TerminalPreviewLocalhostTarget(selection: match.printed) != nil,
                   let local = TerminalPreviewCandidate(selection: match.printed) {
                    return Found(text: match.printed, kind: .local, candidate: local)
                }
                return Found(text: match.printed, kind: .web, candidate: TerminalPreviewCandidate(web: match))
            }
        }
        guard let candidate = TerminalPreviewTapTarget.candidate(for: String(run)) else { return [] }
        let kind: Kind = candidate.localhostTarget == nil ? .file : .local
        return [Found(text: candidate.selectionText, kind: kind, candidate: candidate)]
    }

    enum Pick: Equatable {
        case link(Link)
        /// Text that two or more links contain.
        case ambiguous([Link])
        case notFound
    }

    /// The link `spec` names: the newest with none, its number from `list_links`, or else the one link containing
    /// that text, case ignored.
    static func pick(_ spec: String?, from links: [Link]) -> Pick {
        let wanted = (spec ?? "").trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return links.first.map(Pick.link) ?? .notFound }
        // A number no link has is text, as the port in localhost:3000.
        if let number = Int(wanted.hasPrefix("#") ? String(wanted.dropFirst()) : wanted),
           let link = links.first(where: { $0.number == number }) {
            return .link(link)
        }
        let matching = links.filter { $0.text.range(of: wanted, options: [.caseInsensitive]) != nil }
        switch matching.count {
        case 0: return .notFound
        case 1: return .link(matching[0])
        default: return .ambiguous(matching)
        }
    }

    static let paneParameter = JSONSchema.string(description: "Pane id such as %3. Defaults to the focused pane.")

    static let definitions: [VoiceMuxToolDefinition] = [
        VoiceMuxToolDefinition(
            name: listName,
            description: "Lists the links in the focused pane's recent output: web addresses, local addresses such "
                + "as localhost:3000, and file paths, newest first, numbered from 1 (at most 20). Use before "
                + "open_link when unsure which link the user means.",
            tier: .navigate,
            parameters: .object(properties: ["pane": paneParameter], required: []),
            needsTerminal: true,
            handler: { args, control in
                let links = try await linking(control).listLinks(pane: try args.stringIfPresent("pane"))
                return AgentToolOutput(["ok": .bool(true), "links": .array(links.map(\.json))])
            }
        ),
        VoiceMuxToolDefinition(
            name: openName,
            description: "Opens a link from the focused pane's output in the preview drawer, as the user's tap on it "
                + "would; never Safari. link is a number from list_links or text that's part of the link; with no "
                + "link, opens the newest one. Call list_links when unsure which. You drop to the pill so the "
                + "preview shows.",
            tier: .navigate,
            parameters: .object(
                properties: [
                    "link": .string(description: "A number from list_links, or text that's part of the link."),
                    "pane": paneParameter
                ],
                required: []
            ),
            needsTerminal: true,
            handler: { args, control in
                let link = try await linking(control).openLink(
                    try spec(args), pane: try args.stringIfPresent("pane")
                )
                return AgentToolOutput(["ok": .bool(true), "opened": link.json])
            }
        )
    ]

    /// The `link` argument as text: a number the agent sent as a number reads as that number.
    static func spec(_ args: AgentToolArguments) throws -> String? {
        if let number = try? args.intIfPresent("link") { return String(number) }
        return try args.stringIfPresent("link")
    }

    private static func linking(_ control: any VoiceMuxAppControlling) throws -> AgentLinking {
        guard let linking = control as? AgentLinking else {
            throw AgentControlError.failed("Links aren't available here.")
        }
        return linking
    }

    /// What the agent hears when `spec` picks no one link.
    static func failure(for pick: Pick, spec: String?) -> AgentControlError {
        switch pick {
        case .ambiguous(let links):
            let named = links.map { "\($0.number). \($0.text)" }.joined(separator: "; ")
            return .failed("More than one link matches: \(named). Ask the user which, then pass its number.")
        case .notFound where spec == nil:
            return .failed("No links in the pane's recent output.")
        default:
            return .failed("No link matches that. Call list_links to see them.")
        }
    }
}

/// What `list_links` and `open_link` need of the app: the live control has it, the UI tests' recording control
/// doesn't.
@MainActor protocol AgentLinking {
    func listLinks(pane: String?) async throws -> [AgentLinks.Link]
    func openLink(_ spec: String?, pane: String?) async throws -> AgentLinks.Link
}
