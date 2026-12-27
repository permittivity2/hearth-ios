import SwiftUI
import VisionKit

/// The connect link's QR, read with VisionKit's scanner (the camera; not in the Simulator, where the link is opened
/// with `xcrun simctl openurl` instead).
struct QRScannerSheet: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Scanner(found: found).ignoresSafeArea()
                } else {
                    EmptyState(systemImage: "camera.metering.unknown", text: "This device has no camera the scanner can use. Open the connect link instead, or type your suite.")
                        .padding()
                }
            }
            .background(Theme.background)
            .navigationTitle("Scan the QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    struct Scanner: UIViewControllerRepresentable {
        let found: (String) -> Void
        func makeUIViewController(context: Context) -> DataScannerViewController {
            let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, isHighlightingEnabled: true)
            vc.delegate = context.coordinator
            try? vc.startScanning()
            return vc
        }
        func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
        func makeCoordinator() -> Coordinator { Coordinator(found: found) }

        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            let found: (String) -> Void
            var done = false
            init(found: @escaping (String) -> Void) { self.found = found }
            func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
                for item in addedItems {
                    if case .barcode(let b) = item, let s = b.payloadStringValue, !done {
                        done = true
                        found(s)
                    }
                }
            }
        }
    }
}
