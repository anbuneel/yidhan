#if DEBUG
import Foundation

public extension AccountDeletionModel {
    /// A model in a given state, for the debug galleries. Its gateway refuses every call
    /// and sends nothing. Debug builds only.
    static func forGallery(
        status: Status = .none,
        step: Step? = nil,
        error: String? = nil,
        isWorking: Bool = false,
        welcomeBack: AccountDeletionStatus? = nil,
        banner: String? = nil
    ) -> AccountDeletionModel {
        let model = AccountDeletionModel(gateway: GalleryDeletionGateway())
        model.status = status
        model.step = step
        model.error = error
        model.isWorking = isWorking
        model.welcomeBack = welcomeBack
        model.banner = banner
        return model
    }
}

/// Answers nothing: every call throws before anything could be sent.
private struct GalleryDeletionGateway: AccountDeletionGateway {
    func identity(for userId: LowercaseUUID) async throws -> DeletionIdentity { throw AuthGatewayError.network }
    func deletionStatus(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? { throw AuthGatewayError.network }
    func confirm(password: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation { throw AuthGatewayError.network }
    func sendCode(for userId: LowercaseUUID) async throws { throw AuthGatewayError.network }
    func confirm(code: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation { throw AuthGatewayError.network }
    func requestDeletion(with confirmation: DeletionConfirmation) async throws -> AccountDeletionStatus { throw AuthGatewayError.network }
    func cancelDeletion(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? { throw AuthGatewayError.network }
}
#endif
