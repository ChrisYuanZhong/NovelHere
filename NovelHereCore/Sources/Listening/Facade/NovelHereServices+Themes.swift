import CoreModel
import Foundation
import ListeningContracts
import Storage

// The user's reading themes (design-2 §4.1–4.3): the list, the appearance's copies of those
// picked for light and dark mode, and the pictures they name.
extension NovelHereServices {
    /// The user's themes, in the order they were made: now and after every change. The
    /// first call of this launch (or of `readerAppearance()`) starts the reconcile of the
    /// themes.
    public func userThemes() -> AsyncStream<[UserTheme]> {
        startThemeReconcile()
        return storage.lasting { [settings = database.settings] in settings.observe(ReaderSettings.userThemes) }
    }

    /// Adds the theme to the list, or replaces the one with its id. When the
    /// appearance has picked it, the appearance's copy is written in the same
    /// transaction. Its picture is no longer held: the list names it now. A write that
    /// fails is recorded in the diagnostics log, and the streams keep the stored values.
    public func saveUserTheme(_ theme: UserTheme) async {
        do throws(StorageError) {
            try await database.settings.changeThemes { themes, appearance in
                if let index = themes.firstIndex(where: { $0.id == theme.id }) {
                    themes[index] = theme
                } else {
                    themes.append(theme)
                }
                appearance.themes.update(theme)
            }
        } catch {
            database.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            return
        }
        if let picture = theme.picture { themeImages.state.release(picture.fileName) }
        await removeUnusedThemeImages()
    }

    /// Removes the theme from the list. Where it is the theme in use, the reader falls back
    /// to the built-in it was based on, or to the mode's own when it has none. A theme
    /// that is not there is not an error.
    public func deleteUserTheme(id: UUID) async {
        do throws(StorageError) {
            try await database.settings.changeThemes { themes, appearance in
                let deleted = themes.first { $0.id == id } ?? appearance.themes.userTheme(id: id)
                themes.removeAll { $0.id == id }
                appearance.themes.remove(id: id, basedOn: deleted?.basedOn)
            }
        } catch {
            database.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            return
        }
        await removeUnusedThemeImages()
    }

    /// Lets go of a picture taken in for a theme that was not saved (a discarded draft):
    /// its file is removed at once unless a theme or the appearance names it.
    public func releaseThemeImage(_ image: ThemeImage) async {
        themeImages.state.release(image.fileName)
        await removeUnusedThemeImages()
    }

    // MARK: - Reconcile

    /// Starts this launch's reconcile once; later calls return the same task.
    @discardableResult
    func startThemeReconcile() -> Task<Void, Never> {
        themeImages.state.reconcile {
            Task { await self.reconcileThemes() }
        }
    }

    /// Makes the list and the appearance agree, once a launch (design-2 §4.2), then removes
    /// the pictures nothing names:
    /// 1. a selected user theme the list lacks (build 1's custom theme, or one whose list
    ///    write was lost) is added to it;
    /// 2. a selected theme the list holds with other values is copied from the list: the
    ///    list is the truth.
    func reconcileThemes() async {
        do throws(StorageError) {
            try await database.settings.changeThemes { themes, appearance in
                for selected in appearance.themes.userThemes {
                    if let listed = themes.first(where: { $0.id == selected.id }) {
                        appearance.themes.update(listed)
                    } else {
                        themes.append(selected)
                    }
                }
            }
        } catch {
            database.diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            return
        }
        await removeUnusedThemeImages()
    }

    /// Removes the theme pictures no user theme, no held draft and the appearance name.
    /// Nothing is removed when the names cannot be read.
    ///
    /// The names and the held pictures are read in one transaction, which no save can come
    /// between, and a save lets go of its picture only after it committed: so a picture is
    /// either named in what is read or still held, never neither.
    func removeUnusedThemeImages() async {
        let state = themeImages.state
        let kept = try? await database.settings.changeThemes { themes, appearance in
            Self.themeImagesInUse(themes: themes, appearance: appearance).union(state.held)
        }
        guard let kept else { return }
        let store = themeImages
        await Task.detached { store.removeAll(except: kept) }.value
    }

    /// The pictures the list and the appearance name (the held ones are the store's).
    nonisolated static func themeImagesInUse(themes: [UserTheme], appearance: ReaderAppearance) -> Set<String> {
        var names = Set(themes.compactMap { $0.picture?.fileName })
        names.formUnion(appearance.themes.userThemes.compactMap { $0.picture?.fileName })
        return names
    }
}
