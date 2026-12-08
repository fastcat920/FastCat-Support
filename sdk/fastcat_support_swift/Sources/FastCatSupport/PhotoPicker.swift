#if canImport(UIKit)
  import PhotosUI
  import SwiftUI
  import UniformTypeIdentifiers

  /// System photo selection without full photo-library permission, including iOS 15.
  @MainActor struct FastCatPhotoPicker: UIViewControllerRepresentable {
    let onResult: (Result<Data?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
      var configuration = PHPickerConfiguration()
      configuration.filter = .images
      configuration.selectionLimit = 1
      let controller = PHPickerViewController(configuration: configuration)
      controller.delegate = context.coordinator
      return controller
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
      let onResult: (Result<Data?, Error>) -> Void
      init(onResult: @escaping (Result<Data?, Error>) -> Void) { self.onResult = onResult }
      func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard let provider = results.first?.itemProvider else {
          onResult(.success(nil))
          return
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
          Task { @MainActor in
            if let error {
              self.onResult(.failure(error))
            } else if let data {
              self.onResult(.success(data))
            } else {
              self.onResult(.failure(FastCatError.invalidResponse))
            }
          }
        }
      }
    }
  }
#endif
