import UIKit
import UniformTypeIdentifiers

final class LocationsViewController: UITableViewController, UIDocumentPickerDelegate {
    private let runner = FileTaskRunner()
    private let store = FileStore.shared
    private var locations: [FolderBookmark] = []
    private var observer: NSObjectProtocol?
    private var addButton: UIBarButtonItem!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "位置"
        tableView.accessibilityIdentifier = "locations.table"
        tableView.register(FileListCell.self, forCellReuseIdentifier: FileListCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        addButton = UIBarButtonItem(image: UIImage(systemName: "folder.badge.plus"), style: .plain,
                                    target: self, action: #selector(addLocation))
        addButton.accessibilityLabel = "添加文件夹位置"
        addButton.accessibilityIdentifier = "locations.add"
        navigationItem.rightBarButtonItem = addButton
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(refreshLocations), for: .valueChanged)
        observer = NotificationCenter.default.addObserver(forName: FileUI.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded, self.view.window != nil else { return }
            self.refreshLocations()
        }
    }
    deinit { if let observer = observer { NotificationCenter.default.removeObserver(observer) } }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(true, animated: animated)
        refreshLocations()
    }
    @objc private func refreshLocations() {
        guard !runner.isBusy else { refreshControl?.endRefreshing(); return }
        runner.run(in: self, title: "正在读取位置…", work: { [store] in store.bookmarks() }) { [weak self] result in
            guard let self = self else { return }
            self.refreshControl?.endRefreshing()
            if case .success(let bookmarks) = result { self.locations = bookmarks }
            self.tableView.reloadData()
            self.addButton.isEnabled = true
        }
    }
    @objc private func addLocation() {
        guard !runner.isBusy else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        present(picker, animated: true)
    }
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : locations.count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "本机存储" : "已添加的文件夹"
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? (locations.isEmpty
            ? "轻点右上角添加“文件”App 中的文件夹。仅显示你明确授权的位置，无法浏览系统根目录。"
            : "外部文件夹由系统授权。若访问失效，请重新添加。移除位置只移除快捷入口，不会删除文件。") : nil
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: FileListCell.reuseID, for: indexPath) as! FileListCell
        if indexPath.section == 0 {
            cell.configure(name: "我的文件", detail: "应用内的文稿与导入副本", symbol: "iphone", tint: .systemTeal, disclosure: true)
        } else {
            cell.configure(name: locations[indexPath.row].name, detail: "已授权的文件夹 · 轻点打开",
                           symbol: "folder.badge.person.crop", tint: .systemTeal, disclosure: true)
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !runner.isBusy else { return }
        if indexPath.section == 0 {
            navigationController?.pushViewController(BrowserViewController(folder: store.documentsURL), animated: true)
        } else { open(locations[indexPath.row]) }
    }
    private func open(_ bookmark: FolderBookmark) {
        guard !runner.isBusy else { return }
        runner.run(in: self, title: "正在打开位置…", work: { [store] in try store.resolveBookmark(bookmark) }) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let root):
                self.navigationController?.pushViewController(BrowserViewController(folder: root, scope: root), animated: true)
            case .failure(let error): FileUI.error(error, in: self, retry: { [weak self] in self?.addLocation() })
            }
        }
    }
    private func remove(_ bookmark: FolderBookmark, source: UIView?) {
        guard !runner.isBusy else { return }
        FileUI.confirm(in: self, title: "移除“\(bookmark.name)”？", message: "只移除已保存的位置，不会删除其中任何文件。",
                       destructiveTitle: "移除位置", source: source) { [weak self] in
            guard let self = self else { return }
            self.runner.run(in: self, title: "正在移除位置…", work: { [store = self.store] in store.removeBookmark(id: bookmark.id) }) { [weak self] _ in
                self?.refreshLocations()
                FileUI.notify()
            }
        }
    }
    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1, !runner.isBusy else { return nil }
        let bookmark = locations[indexPath.row]
        let source = tableView.cellForRow(at: indexPath)
        let action = UIContextualAction(style: .destructive, title: "移除位置") { [weak self, weak source] _, _, done in
            done(false)
            self?.remove(bookmark, source: source)
        }
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1, !runner.isBusy else { return nil }
        let bookmark = locations[indexPath.row]
        let source = tableView.cellForRow(at: indexPath)
        return UIContextMenuConfiguration(identifier: bookmark.id as NSString, previewProvider: nil) { [weak self, weak source] _ in
            UIMenu(children: [
                UIAction(title: "打开", image: UIImage(systemName: "folder")) { _ in self?.open(bookmark) },
                UIAction(title: "移除位置", image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in
                    self?.remove(bookmark, source: source)
                }
            ])
        }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let root = urls.first else { return }
        let access = FileScopeAccess(root)
        let save = { [weak self] in
            guard let self = self else { return }
            self.runner.run(in: self, title: "正在保存位置…", work: { [store = self.store, access] in
                try withExtendedLifetime(access) { try store.addBookmark(root) }
            }) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.navigationController?.pushViewController(BrowserViewController(folder: root, scope: root), animated: true)
                    FileUI.notify()
                case .failure(let error): FileUI.error(error, in: self, retry: { [weak self] in self?.addLocation() })
                }
            }
        }
        if controller.presentingViewController != nil { controller.dismiss(animated: true, completion: save) }
        else { save() }
    }
}
