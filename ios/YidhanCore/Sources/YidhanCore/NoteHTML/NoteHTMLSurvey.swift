/// Counts from running the fidelity gate over many notes. Numbers only: no note text, no
/// title, no id, no excerpt. Nothing is sent anywhere; the owner reads it on the phone.
public struct NoteHTMLSurveyResult: Equatable, Codable, Sendable {
    /// Notes looked at.
    public var total: Int = 0
    /// Notes that open editable.
    public var editable: Int = 0
    /// Editable notes whose first iOS save would change their bytes: they end in a list
    /// or a heading (TrailingNode), or hold spaces the web's parser would drop.
    public var editableChangedBySave: Int = 0
    /// Read-only notes, by reason. Reasons with no notes are absent.
    public var readOnly: [ReadOnlyReason: Int] = [:]

    public init() {}

    /// Notes inside the subset whose bytes the serializer does not reproduce.
    public var byteDiffFailures: Int { readOnly[.notStoredForm] ?? 0 }

    /// All read-only notes.
    public var readOnlyTotal: Int { readOnly.values.reduce(0, +) }
}

/// The survey (plan, milestone 167, "First, the survey"): how many of a writer's notes
/// fall outside the v1 subset. Running it over real notes needs the phone and sign-in.
public enum NoteHTMLSurvey {
    public static func run<Notes: Sequence>(_ storedHTML: Notes) -> NoteHTMLSurveyResult where Notes.Element == String {
        var result = NoteHTMLSurveyResult()
        for html in storedHTML {
            result.total += 1
            switch FidelityGate.check(html) {
            case .editable(let document):
                result.editable += 1
                if !NoteHTMLSerializer.serializeForSave(document).utf8.elementsEqual(html.utf8) {
                    result.editableChangedBySave += 1
                }
            case .readOnly(let reason):
                result.readOnly[reason, default: 0] += 1
            }
        }
        return result
    }
}
