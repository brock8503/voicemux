import SwiftUI
import UIKit

/// The sheet's temporary files (the shared copies and the picture Mark Up reads), removed when it closes.
final class FeedbackTempFiles {
    private var urls: [URL] = []

    func add(_ url: URL) {
        urls.append(url)
    }

    func removeAll() {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
        urls = []
    }

    deinit {
        removeAll()
    }
}

struct FeedbackShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

/// The system share sheet for the report's parts.
struct FeedbackActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
