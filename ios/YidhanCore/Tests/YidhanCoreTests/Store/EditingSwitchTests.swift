import Foundation
import Testing
@testable import YidhanCore

// The editing switch is on: every signed-in account edits and syncs. It was off until
// the owner's two-device test in docs/setup/ios-build.md; the pull request that turned
// it on waits on that test.
//
// `theSwitchIsOn` pins the value. Turning it off again means changing that test in the
// same commit, on purpose. The off state is still checked below through the test-only
// `withSwitchOff` setting, so a flip back finds every guard tested.
@Suite("The editing switch")
struct EditingSwitchTests {
    private let testUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168f5")!
    private let realUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168f6")!

    @Test func theSwitchIsOn() {
        #expect(
            EditingPermission.realAccountsMayEdit == true,
            "Editing for real accounts is on. Turning it off is a deliberate change: update this test in the same commit."
        )
    }

    // MARK: Where it must not fire

    @Test func noSignedInUserMayEditWhateverTheSettingOrSwitch() {
        for setting in [TestAccountSetting.none, TestAccountSetting(userId: testUser)] {
            #expect(!EditingPermission.allowsEditing(userId: nil, testAccount: setting))
            #expect(!EditingPermission.allowsEditing(userId: nil, testAccount: setting.withSwitchOff))
        }
    }

    // MARK: Switch on

    @Test func aRealAccountMayEditWithNoTestAccountSet() {
        #expect(EditingPermission.allowsEditing(userId: realUser, testAccount: .none))
    }

    @Test func aRealAccountMayEditWhenAnotherAccountIsTheTestAccount() {
        #expect(EditingPermission.allowsEditing(userId: realUser, testAccount: TestAccountSetting(userId: testUser)))
    }

    @Test func theTestAccountStillMayEdit() {
        #expect(EditingPermission.allowsEditing(userId: testUser, testAccount: TestAccountSetting(userId: testUser)))
    }

    @Test func theAppsSettingNeverCarriesATestOverride() {
        let key = TestAccountSetting.infoDictionaryKey
        for info: [String: Any]? in [nil, [:], [key: ""], [key: testUser.value]] {
            #expect(TestAccountSetting(infoDictionary: info).realAccountsMayEditForTests == nil)
        }
        #expect(TestAccountSetting(userId: testUser).realAccountsMayEditForTests == nil)
        #expect(TestAccountSetting.none.realAccountsMayEditForTests == nil)
    }

    // MARK: Switch off, as it was before

    @Test func switchOffARealAccountMayNotEditWhenATestAccountIsSet() {
        #expect(!EditingPermission.allowsEditing(userId: realUser, testAccount: TestAccountSetting(userId: testUser).withSwitchOff))
    }

    @Test func switchOffNoAccountMayEditWhenNoTestAccountIsSet() {
        #expect(!EditingPermission.allowsEditing(userId: realUser, testAccount: TestAccountSetting.none.withSwitchOff))
        #expect(!EditingPermission.allowsEditing(userId: testUser, testAccount: TestAccountSetting.none.withSwitchOff))
    }

    @Test func switchOffOnlyTheTestAccountMayEdit() {
        let setting = TestAccountSetting(userId: testUser).withSwitchOff
        #expect(EditingPermission.allowsEditing(userId: testUser, testAccount: setting))
        #expect(!EditingPermission.allowsEditing(userId: realUser, testAccount: setting))
    }
}
