import SafariServices
import SiftCore
import SwiftUI
import UIKit

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIViewController {
        guard let safeURL = WebURL.safariURL(from: url) else {
            return UIViewController()
        }
        let controller = SFSafariViewController(url: safeURL)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
