#if DEBUG
import Foundation

public extension Library {
    /// Puts made-up notes in the library, for the debug galleries. Debug builds only: a
    /// release build cannot fill the library without a pull.
    func showForGallery(_ notes: [LibraryNote]) {
        finishLoad(beginLoad(), with: .success(notes))
    }

    /// Empties the library, as a lock does, for the debug galleries.
    func clearForGallery() {
        clear()
    }
}
#endif
