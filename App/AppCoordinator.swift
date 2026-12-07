import UIKit

@MainActor
final class AppCoordinator {
    static let filesChanged = Notification.Name("NtoniaFilesChanged")
    static func makeRoot() -> UITabBarController {
        let tabs = UITabBarController()
        let files = UINavigationController(rootViewController: BrowserViewController(folder: FileStore.shared.documentsURL))
        files.tabBarItem = UITabBarItem(title: "文件", image: UIImage(systemName: "folder"), selectedImage: UIImage(systemName: "folder.fill"))
        let locations = UINavigationController(rootViewController: LocationsViewController(style: .insetGrouped))
        locations.tabBarItem = UITabBarItem(title: "位置", image: UIImage(systemName: "externaldrive"), selectedImage: UIImage(systemName: "externaldrive.fill"))
        let trash = UINavigationController(rootViewController: TrashViewController(style: .insetGrouped))
        trash.tabBarItem = UITabBarItem(title: "回收站", image: UIImage(systemName: "trash"), selectedImage: UIImage(systemName: "trash.fill"))
        [files, locations, trash].forEach { $0.navigationBar.prefersLargeTitles = true }
        tabs.setViewControllers([files, locations, trash], animated: false)
        tabs.view.tintColor = .systemTeal
        return tabs
    }
}
