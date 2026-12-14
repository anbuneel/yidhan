import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YidhanCore

/// "Share as letter" (172-3): the web's share dialog as an iOS sheet. The model
/// (`LetterSheetModel`) does the work and holds the link; this shows it.
///
/// The link is shown once, right after it is made, as on the web. It goes to the
/// pasteboard only when the user taps Copy, marked local-only so it does not travel to
/// other devices through Universal Clipboard, and to the share sheet only when the user
/// taps Share. It is never written anywhere else. Closing the sheet drops it.
struct LetterSheet: View {
    @Bindable var model: LetterSheetModel
    /// Bumped when the store changes, so a note that finishes syncing can be shared.
    let revision: Int
    let onDone: () -> Void

    @State private var copied = false
    @State private var showsTip = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SessionBody(text: LetterCopy.intro)
                    content
                    if let notice = model.notice {
                        Text(verbatim: LetterCopy.notice(notice))
                            .font(SessionFonts.notice)
                            .foregroundStyle(Theme.success)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("letter-notice")
                    }
                    if let problem = model.problem {
                        SessionNotice(text: LetterCopy.problem(problem))
                            .accessibilityIdentifier("letter-problem")
                    }
                }
                .padding(20)
                .frame(maxWidth: 480, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.bgPrimary)
            .navigationTitle(LetterCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(LetterCopy.done, action: onDone)
                        .disabled(model.isBusy && model.phase != .loading)
                        .accessibilityIdentifier("letter-done")
                }
            }
        }
        .tint(Theme.accentText)
        // A write in flight finishes before the sheet can be swiped away, as the web's
        // dialog cannot close while it works.
        .interactiveDismissDisabled(model.phase == .creating || model.phase == .revoking || model.phase == .changingExpiry)
        .task { await model.load() }
        .onChange(of: revision) { Task { await model.sourceChanged() } }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 80)
                .accessibilityIdentifier("letter-loading")
        case .refused(let refusal):
            refusalText(refusal)
        case .loadFailed(let problem):
            VStack(alignment: .leading, spacing: 12) {
                SessionNotice(text: LetterCopy.problem(problem))
                SessionQuietButton(title: LetterCopy.tryAgain) { Task { await model.load() } }
            }
            .accessibilityIdentifier("letter-load-failed")
        case .closed:
            EmptyView()
        case .ready, .creating, .revoking, .changingExpiry:
            if let link = model.link {
                linkSection(link)
            } else if case .live(let ends) = model.state() {
                alreadyShared(ends)
            } else {
                createSection
            }
        }
    }

    // MARK: No live letter

    private var createSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let state = LetterCopy.state(model.state()) {
                Text(verbatim: state)
                    .font(SessionFonts.label)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("letter-state")
            }
            if let refusal = model.createRefusal {
                refusalText(refusal)
            } else {
                createControls
            }
        }
    }

    private var createControls: some View {
        VStack(alignment: .leading, spacing: 18) {
            expiryPicker(label: LetterCopy.expiresIn)
            Toggle(LetterCopy.includeTitle, isOn: $model.includesTitle)
                .font(SessionFonts.body)
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .disabled(model.isBusy)
                .accessibilityIdentifier("letter-include-title")
            Text(verbatim: LetterCopy.keyWarning)
                .font(SessionFonts.label)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            SessionPrimaryButton(
                title: model.phase == .creating ? LetterCopy.creating : LetterCopy.create,
                isBusy: model.phase == .creating,
                isEnabled: model.phase == .ready
            ) { Task { await model.create() } }
                .accessibilityIdentifier("letter-create")
        }
    }

    // MARK: A live letter whose link this phone cannot show

    private func alreadyShared(_ ends: Date) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: LetterCopy.alreadyShared)
                Text(verbatim: LetterCopy.alreadySharedHow)
            }
            .font(SessionFonts.body)
            .foregroundStyle(Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("letter-already-shared")
            Text(verbatim: LetterCopy.expires(ends))
                .font(SessionFonts.label)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier("letter-expires")
            // A note that may not get a new letter can still change the live one's
            // expiry and stop it. A new link gets the expiry chosen here.
            liveExpiryPicker
            if let refusal = model.createRefusal {
                refusalText(refusal)
            } else {
                SessionPrimaryButton(
                    title: model.phase == .creating ? LetterCopy.creating : LetterCopy.makeNewLink,
                    isBusy: model.phase == .creating,
                    isEnabled: model.phase == .ready
                ) { Task { await model.create() } }
                    .accessibilityIdentifier("letter-make-new")
            }
            stopButton
        }
    }

    // MARK: The link, just made

    private func linkSection(_ link: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                Text(verbatim: LetterCopy.linkLabel)
                    .font(SessionFonts.label)
                    .foregroundStyle(Theme.textSecondary)
                Button {
                    showsTip.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(Theme.textSecondary)
                }
                .accessibilityLabel("Privacy information")
                .accessibilityIdentifier("letter-privacy-info")
            }
            if showsTip {
                Text(verbatim: LetterCopy.privacyTip)
                    .font(SessionFonts.label)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
            }
            Text(verbatim: link)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(3)
                .truncationMode(.middle)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.inputBorder))
                .accessibilityIdentifier("letter-link")
            HStack(spacing: 12) {
                SessionPrimaryButton(title: copied ? LetterCopy.copied : LetterCopy.copy) { copy(link) }
                    .accessibilityIdentifier("letter-copy")
                ShareLink(item: link) {
                    Label(LetterCopy.share, systemImage: "square.and.arrow.up")
                        .font(SessionFonts.button)
                        .foregroundStyle(Theme.accentText)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
                }
                .accessibilityIdentifier("letter-share")
            }
            if case .live(let ends) = model.state() {
                liveExpiryPicker
                Text(verbatim: LetterCopy.expires(ends))
                    .font(SessionFonts.label)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("letter-expires")
            }
            stopButton
        }
    }

    private func refusalText(_ refusal: LetterRefusal) -> some View {
        Text(verbatim: LetterCopy.refusal(refusal))
            .font(SessionFonts.body)
            .foregroundStyle(Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("letter-refused")
    }

    private var stopButton: some View {
        Button(role: .destructive) {
            Task { await model.revoke() }
        } label: {
            HStack(spacing: 8) {
                if model.phase == .revoking { ProgressView().tint(Theme.destructive) }
                Text(model.phase == .revoking ? LetterCopy.stopping : LetterCopy.stopSharing)
            }
            .font(SessionFonts.quietButton)
            .foregroundStyle(Theme.destructive)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.phase != .ready)
        .accessibilityIdentifier("letter-stop")
    }

    /// The live letter's expiry, as the web's "Expires in" buttons: the choice that
    /// covers the days left is marked, and every tap, on that one too, sends one change.
    /// A segmented picker would not, because it does not report a tap on the selected
    /// segment, so a letter could not be renewed to its own length. Disabled offline,
    /// while anything runs, and while a new link's outcome is unknown.
    private var liveExpiryPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: LetterCopy.liveExpiresIn)
                    .font(SessionFonts.label)
                    .foregroundStyle(Theme.textSecondary)
                if model.phase == .changingExpiry {
                    ProgressView().controlSize(.mini)
                }
            }
            HStack(spacing: 8) {
                ForEach(LetterExpiry.allCases, id: \.self) { expiry in
                    liveExpiryButton(expiry)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(LetterCopy.liveExpiresIn)
            .accessibilityIdentifier("letter-live-expiry")
            if model.isOffline, model.problem != .offline {
                Text(verbatim: LetterCopy.problem(.offline))
                    .font(SessionFonts.label)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("letter-expiry-offline")
            }
        }
    }

    private func liveExpiryButton(_ expiry: LetterExpiry) -> some View {
        let selected = model.expiry == expiry
        let enabled = model.mayChangeExpiry
        return Button {
            Task { await model.changeExpiry(to: expiry) }
        } label: {
            Text(LetterCopy.days(expiry))
                .font(SessionFonts.label)
                .foregroundStyle(selected ? Theme.onAccent : Theme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(selected ? Theme.accent : Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
                .opacity(enabled ? 1 : 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(LetterCopy.days(expiry))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("letter-live-expiry-\(expiry.days)")
    }

    private func expiryPicker(label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: label)
                .font(SessionFonts.label)
                .foregroundStyle(Theme.textSecondary)
            Picker(label, selection: $model.expiry) {
                ForEach(LetterExpiry.allCases, id: \.self) { expiry in
                    Text(LetterCopy.days(expiry)).tag(expiry)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.isBusy)
            .accessibilityIdentifier("letter-expiry")
        }
    }

    /// The user's own copy: local to this device, never synced to another.
    private func copy(_ link: String) {
        UIPasteboard.general.setItems([[UTType.plainText.identifier: link]], options: [.localOnly: true])
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

extension LetterSheetModel: @retroactive Identifiable {}
