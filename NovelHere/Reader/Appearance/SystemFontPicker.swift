import SwiftUI
import UIKit

/// The system's font picker (`UIFontPickerViewController`, PLAN 4.5 "font picker") for any
/// installed family beyond the font list's short one. It picks families, not faces: the
/// reader sets a family's regular face and its bold for headings. `onPick` gets the
/// family's `UIFont.familyName`; the picker is closed by its presenter either way.
struct SystemFontPicker: UIViewControllerRepresentable {
    let onPick: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIFontPickerViewController {
        let configuration = UIFontPickerViewController.Configuration()
        configuration.includeFaces = false
        let picker = UIFontPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIFontPickerViewController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIFontPickerViewControllerDelegate {
        var parent: SystemFontPicker

        init(parent: SystemFontPicker) {
            self.parent = parent
        }

        func fontPickerViewControllerDidPickFont(_ picker: UIFontPickerViewController) {
            guard let descriptor = picker.selectedFontDescriptor else { return parent.onCancel() }
            parent.onPick(UIFont(descriptor: descriptor, size: 17).familyName)
        }

        func fontPickerViewControllerDidCancel(_ picker: UIFontPickerViewController) {
            parent.onCancel()
        }
    }
}
