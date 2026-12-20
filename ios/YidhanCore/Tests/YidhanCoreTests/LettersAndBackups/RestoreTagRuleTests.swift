import Foundation
import Testing
@testable import YidhanCore

/// The restore's tag rule and JSON reading, where they used to differ from the web's
/// importer (`importFile`, `createTagOffline`, `JSON.parse`).
@Suite("Backup restore: tags and JSON as the web reads them")
struct RestoreTagRuleTests {
    private func tag(_ name: String) -> BackupRestorePlan.Tag {
        BackupRestorePlan.Tag(key: name, name: NoteValidation.ecmaScriptTrim(name), color: "stone")
    }

    @Test func tagsThatDifferOnlyInCaseBothMatchATagTheAccountHas() throws {
        // Two devices offline can each make one; the server's unique name is
        // case-sensitive. The web maps both to the existing tag.
        #expect(try BackupRestorePlan.resolveTags([tag("Work"), tag("work")], existingNames: ["WORK"]) == [0, 0])
    }

    @Test func aNewTagWhoseNameIsTakenRefusesTheRestore() {
        for (tags, existing) in [([tag("Work"), tag("work")], [String]()), ([tag("Work"), tag("Work")], []), ([tag("Home"), tag("home")], ["Work"])] {
            #expect(throws: BackupRestorePlan.Refusal.cannotWrite("A tag with this name already exists")) {
                try BackupRestorePlan.resolveTags(tags, existingNames: existing)
            }
        }
    }

    @Test func aKeyWithTrailingSpaceDoesNotMatchButItsTrimmedNameIsTaken() {
        // A 21-unit name cut to 20 ends in a space: the key keeps it, the name does not.
        let key = String(repeating: "a", count: 19) + " "
        let fileTag = BackupRestorePlan.Tag(key: key, name: String(repeating: "a", count: 19), color: "stone")
        #expect(throws: BackupRestorePlan.Refusal.cannotWrite("A tag with this name already exists")) {
            try BackupRestorePlan.resolveTags([fileTag], existingNames: [String(repeating: "a", count: 19)])
        }
    }

    @Test func composedAndDecomposedNamesAreTwoTagsAsInJS() throws {
        let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
        #expect(try BackupRestorePlan.resolveTags([tag(composed), tag(decomposed)], existingNames: []) == [nil, nil])
        #expect(try BackupRestorePlan.resolveTags([tag(decomposed)], existingNames: [composed]) == [nil])
    }

    @Test func aNoteLinksOnlyTheTagWithItsExactCodeUnits() throws {
        let payload = #"{"version":2,"notes":[{"title":"Fake","content":"<p>x</p>","tags":["cafe\u0301"]}],"tags":[{"name":"café","color":"sage"}]}"#
        let plan = try BackupRestorePlan.read(payload: Data(payload.utf8), now: Date())
        #expect(plan.notes[0].tagKeys.isEmpty)
    }

    @Test func aLoneSurrogateEscapeReadsAsTheReplacementCharacter() throws {
        let payload = #"{"version":2,"notes":[{"title":"a\ud83c","content":"<p>\udc00b \ud83c\udf31 \\ud800</p>","tags":[]}],"tags":[{"name":"x\uD83C","color":"stone"}]}"#
        let plan = try BackupRestorePlan.read(payload: Data(payload.utf8), now: Date())
        #expect(plan.notes[0].title == "a\u{FFFD}")
        // A pair stays, and an escaped backslash is not read as an escape.
        #expect(plan.notes[0].content == "<p>\u{FFFD}b \u{1F331} \\ud800</p>")
        #expect(plan.tags[0].name == "x\u{FFFD}")
    }

    @Test func aPayloadWithNoLoneSurrogateIsLeftAsItIs() {
        let payload = Data(#"{"a":"\ud83c\udf31 \\u0041 \u00e9"}"#.utf8)
        #expect(BackupRestorePlan.replacingLoneSurrogateEscapes(payload) == payload)
    }
}
