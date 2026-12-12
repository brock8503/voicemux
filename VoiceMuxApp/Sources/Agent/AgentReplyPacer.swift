import Foundation

/// When each character of a stretch of the agent's speech is heard, from the start of that stretch's audio: the
/// SDK's `AudioAlignment`, which comes with each chunk of the agent's audio.
struct AgentSpeechAlignment: Equatable, Sendable {
    /// Seconds from the chunk's start to each character's.
    let characterStarts: [TimeInterval]
    /// Seconds from the chunk's start to its last character's end.
    let duration: TimeInterval

    /// An element of `chars` with more than one character gives each of them its start.
    init(chars: [String], startTimesMs: [Int], durationsMs: [Int]) {
        var starts: [TimeInterval] = []
        var end: TimeInterval = 0
        for (index, element) in chars.enumerated() {
            let start = TimeInterval(index < startTimesMs.count ? startTimesMs[index] : 0) / 1000
            let length = TimeInterval(index < durationsMs.count ? durationsMs[index] : 0) / 1000
            starts.append(contentsOf: repeatElement(start, count: max(element.count, 1)))
            end = max(end, start + length)
        }
        characterStarts = starts
        duration = end
    }

    /// `text` spoken at an even `secondsPerCharacter`, as a scripted conversation speaks.
    init(evenly text: String, secondsPerCharacter: TimeInterval) {
        characterStarts = (0..<text.count).map { TimeInterval($0) * secondsPerCharacter }
        duration = TimeInterval(text.count) * secondsPerCharacter
    }
}

/// How much of one agent reply to show at a time, so its words appear as they are spoken and never run ahead of
/// the voice or of the text received.
///
/// The words follow the reply's audio alignment when it has any. Without it they come at a speech-rate estimate
/// from when the agent started speaking, or `speechWait` after the text came if it never says so. A word shows
/// whole from when its first character is reached. Once the speech has ended (and its aligned audio played) the
/// rest shows. An interruption cuts the reply at what was shown, and a correction after it (the server's account
/// of what was heard) replaces that.
struct AgentReplyPacer: Equatable {
    enum Source: String { case alignment, parts, estimate }

    struct Counts: Equatable {
        var alignmentChunks = 0
        var parts = 0
        var corrections = 0
    }

    static let charactersPerSecond: Double = 15
    static let speechWait: TimeInterval = 2

    private(set) var text = ""
    private(set) var isFinal = false
    private(set) var counts = Counts()
    private(set) var isInterrupted = false
    private var firstTextAt: TimeInterval?
    private var speakingSince: TimeInterval?
    private var speechEndedAt: TimeInterval?
    /// When each aligned character is heard.
    private var spokenAt: [TimeInterval] = []
    /// When the aligned audio received so far ends.
    private var alignedUntil: TimeInterval = 0
    private var cutText: String?

    var source: Source {
        if counts.alignmentChunks > 0 { return .alignment }
        return counts.parts > 0 ? .parts : .estimate
    }

    var hasStartedSpeaking: Bool { speakingSince != nil }
    var hasEndedSpeaking: Bool { speechEndedAt != nil }

    mutating func receive(text newText: String, isFinal newIsFinal: Bool, at time: TimeInterval) {
        guard newText != text || newIsFinal != isFinal else { return }
        if isInterrupted {
            if newText != text { counts.corrections += 1 }
            cutText = newText
        } else if isFinal, newText != text {
            counts.corrections += 1
        } else if !newIsFinal {
            counts.parts += 1
        }
        if firstTextAt == nil, !newText.isEmpty { firstTextAt = time }
        text = newText
        isFinal = newIsFinal
    }

    /// The next chunk of the reply's audio, which plays once the chunks before it have.
    mutating func receive(_ alignment: AgentSpeechAlignment, at time: TimeInterval) {
        counts.alignmentChunks += 1
        let start = max(time, alignedUntil)
        spokenAt.append(contentsOf: alignment.characterStarts.map { start + $0 })
        alignedUntil = start + alignment.duration
    }

    mutating func startSpeaking(at time: TimeInterval) {
        if speakingSince == nil { speakingSince = time }
    }

    mutating func endSpeaking(at time: TimeInterval) {
        if speechEndedAt == nil { speechEndedAt = time }
    }

    mutating func interrupt(at time: TimeInterval) {
        guard !isInterrupted, !shown(at: time).isFinal else { return }
        cutText = shown(at: time).text
        isInterrupted = true
    }

    /// The text to show at `time`, and whether it is the reply's last.
    func shown(at time: TimeInterval) -> (text: String, isFinal: Bool) {
        if isInterrupted { return (cutText ?? "", true) }
        let characters = Array(text)
        let count = reached(at: time)
        if count >= characters.count { return (text, isFinal) }
        return (String(characters[..<Self.wordEnd(in: characters, from: count)]), false)
    }

    /// How many characters the voice has reached.
    private func reached(at time: TimeInterval) -> Int {
        if let speechEndedAt, time >= max(speechEndedAt, alignedUntil) { return text.count }
        if !spokenAt.isEmpty { return min(spokenAt.prefix { $0 <= time }.count, text.count) }
        guard let firstTextAt else { return 0 }
        let start = min(speakingSince ?? .infinity, firstTextAt + Self.speechWait)
        let estimate = ((time - start) * Self.charactersPerSecond).rounded(.down)
        return Int(min(max(estimate, 0), Double(text.count)))
    }

    /// The end of the last word `count` characters reach into, without the space after it.
    private static func wordEnd(in characters: [Character], from count: Int) -> Int {
        var end = count
        if end > 0, !characters[end - 1].isWhitespace {
            while end < characters.count, !characters[end].isWhitespace { end += 1 }
        }
        while end > 0, characters[end - 1].isWhitespace { end -= 1 }
        return end
    }
}
