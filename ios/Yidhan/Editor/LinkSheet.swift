import SwiftUI
import YidhanCore

/// What the Link button opened the sheet on (171-2): the selection, widened to the whole
/// link it starts in, as the web's popover widens it.
struct LinkSheetRequest: Identifiable {
    let id = UUID()
    let target: EditorLinkTarget
}

/// The web's link popover as a sheet (171-2): an address, Save, and, on a link, Remove
/// and Open. The address is checked as the web checks it (`LinkAddress.parse`), with the
/// web's words when it is refused. Open leaves the app through the system: the app has
/// no web view, and only a target `LinkPolicy` allows opens.
struct LinkSheet: View {
    let controller: NoteEditorController
    let request: LinkSheetRequest
    @State private var address = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(LinkCopy.placeholder, text: $address)
                        .font(SessionFonts.field)
                        .foregroundStyle(Theme.textPrimary)
                        .tint(Theme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(error == nil ? Theme.inputBorder : Theme.error))
                        .focused($focused)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityLabel(LinkCopy.addressLabel)
                        .accessibilityIdentifier("link-address")
                    if let error {
                        Text(verbatim: error)
                            .font(SessionFonts.notice)
                            .foregroundStyle(Theme.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("link-address-error")
                    }
                    if let href = request.target.href {
                        HStack(spacing: 20) {
                            if let url = LinkPolicy.openableURL(for: href) {
                                Button(LinkCopy.open) { controller.openLink(url) }
                                    .font(SessionFonts.quietButton)
                                    .foregroundStyle(Theme.accentText)
                                    .frame(minHeight: 44)
                                    .accessibilityHint(LinkCopy.openHint)
                                    .accessibilityIdentifier("link-open")
                            }
                            Button(LinkCopy.remove, role: .destructive) {
                                controller.removeLink(request)
                                dismiss()
                            }
                            .font(SessionFonts.quietButton)
                            .foregroundStyle(Theme.destructive)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("link-remove")
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bgPrimary)
            .navigationTitle(request.target.href == nil ? LinkCopy.addTitle : LinkCopy.editTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(LinkCopy.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LinkCopy.save, action: save).accessibilityIdentifier("link-save")
                }
            }
        }
        .onAppear {
            address = request.target.href ?? ""
            focused = true
        }
        .onChange(of: address) { error = nil }
        .presentationDetents([.medium])
    }

    private func save() {
        if let refusal = controller.saveLink(address, for: request) {
            error = refusal
        } else {
            dismiss()
        }
    }
}

/// The sheet's words. The refusal is the web's, from `LinkAddress.refusal`.
enum LinkCopy {
    static let addTitle = "Add link"
    static let editTitle = "Edit link"
    static let placeholder = "https://example.com"
    static let addressLabel = "Link address"
    static let save = "Save link"
    static let cancel = "Cancel"
    static let remove = "Remove link"
    static let open = "Open link"
    static let openHint = "Opens outside Yidhan."
}
