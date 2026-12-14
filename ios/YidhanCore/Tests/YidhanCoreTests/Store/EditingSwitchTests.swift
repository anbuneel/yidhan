import Foundation
import Testing
@testable import YidhanCore

// 168-5: the editing switch stays off. Nothing in the sync engine has run against a real
// server yet, and the two-device test is the owner's. Until it passes, every account but
// the configured test account keeps the read-only library: no local database, no queue,
// no sync, no realtime, no server write.
//
// To turn editing on for real accounts, after the two-device test in
// docs/setup/ios-build.md passes: set `EditingPermission.realAccountsMayEdit` to true and
// change the expectations below in the same commit. These tests fail until then, on
// purpose.
@Suite("The editing switch")
struct EditingSwitchTests {
    private let testUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168f5")!
    private let realUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168f6")!

    @Test func theSwitchIsOff() {
        #expect(
            EditingPermission.realAccountsMayEdit == false,
            "Editing for real accounts turns on only after the owner's two-device test. Update this test in the same commit."
        )
    }

    @Test func aRealAccountMayNotEditWhenATestAccountIsSet() {
        #expect(!EditingPermission.allowsEditing(userId: realUser, testAccount: TestAccountSetting(userId: testUser)))
    }

    @Test func noAccountMayEditWhenNoTestAccountIsSet() {
        #expect(!EditingPermission.allowsEditing(userId: realUser, testAccount: .none))
        #expect(!EditingPermission.allowsEditing(userId: testUser, testAccount: .none))
    }

    @Test func onlyTheTestAccountMayEdit() {
        #expect(EditingPermission.allowsEditing(userId: testUser, testAccount: TestAccountSetting(userId: testUser)))
        #expect(!EditingPermission.allowsEditing(userId: nil, testAccount: TestAccountSetting(userId: testUser)))
    }
}
