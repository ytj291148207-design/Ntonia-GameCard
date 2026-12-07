import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = AppCoordinator.makeRoot()
        self.window = window
        window.makeKeyAndVisible()
        let urls = connectionOptions.urlContexts.map(\.url)
        if !urls.isEmpty { DispatchQueue.main.async { self.importURLs(urls) } }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        importURLs(URLContexts.map(\.url))
    }

    private func importURLs(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        let spinner = UIActivityIndicatorView(style: .large)
        if let view = window?.rootViewController?.view {
            spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            spinner.startAnimating()
            view.addSubview(spinner)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try FileStore.shared.importFiles(files, into: FileStore.shared.documentsURL) }
            DispatchQueue.main.async {
                spinner.removeFromSuperview()
                NotificationCenter.default.post(name: AppCoordinator.filesChanged, object: nil)
                guard let root = self.window?.rootViewController else { return }
                if let tabs = root as? UITabBarController { tabs.selectedIndex = 0 }
                var presenter = root
                while let next = presenter.presentedViewController { presenter = next }
                let title: String
                let message: String
                switch result {
                case .success(let imported): title = "导入完成"; message = "已导入 \(imported.count) 个项目到我的文件。"
                case .failure(let error): title = "导入未完成"; message = error.localizedDescription
                }
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                presenter.present(alert, animated: true)
            }
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        NotificationCenter.default.post(name: AppCoordinator.filesChanged, object: nil)
    }
}
