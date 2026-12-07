import UIKit

final class TrashViewController: UITableViewController {
    private let store = FileStore.shared
    private let runner = FileTaskRunner()
    private var entries: [TrashEntry] = []
    private var selectedIDs = Set<String>()
    private var observer: NSObjectProtocol?
    private var reloadPending = false
    private var emptyButton: UIBarButtonItem!
    private var selectButton: UIBarButtonItem!
    private var deleteButton: UIBarButtonItem?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "回收站"
        tableView.accessibilityIdentifier = "trash.table"
        tableView.register(FileListCell.self, forCellReuseIdentifier: FileListCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 86
        tableView.allowsMultipleSelectionDuringEditing = true
        selectButton = UIBarButtonItem(title: "选择", style: .plain, target: self, action: #selector(toggleSelection))
        selectButton.accessibilityIdentifier = "trash.select"
        emptyButton = UIBarButtonItem(title: "清空", style: .plain, target: self, action: #selector(emptyTrash))
        emptyButton.tintColor = .systemRed
        emptyButton.accessibilityIdentifier = "trash.empty"
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(reloadTrash), for: .valueChanged)
        observer = NotificationCenter.default.addObserver(forName: FileUI.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded, self.view.window != nil else { return }
            self.reloadTrash()
        }
        updateChrome()
    }
    deinit { if let observer = observer { NotificationCenter.default.removeObserver(observer) } }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(!isEditing, animated: animated)
        reloadTrash()
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }
    @objc private func reloadTrash() {
        guard !runner.isBusy else { reloadPending = true; return }
        reloadPending = false
        runner.run(in: self, title: "正在读取回收站…", work: { [store] in try store.trashEntries() }) { [weak self] result in
            guard let self = self else { return }
            self.refreshControl?.endRefreshing()
            switch result {
            case .success(let entries): self.entries = entries.sorted { $0.trashedAt > $1.trashedAt }
            case .failure(let error):
                if let batch = error as? FileBatchError { self.entries = batch.partialTrashEntries }
                FileUI.error(error, in: self, retry: { [weak self] in self?.reloadTrash() })
            }
            self.selectedIDs.formIntersection(Set(self.entries.map(\.id)))
            self.tableView.reloadData()
            for (row, entry) in self.entries.enumerated() where self.isEditing && self.selectedIDs.contains(entry.id) {
                self.tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
            }
            self.tableView.backgroundView = self.entries.isEmpty ? FileEmptyStateView(symbol: "trash", title: "回收站是空的",
                message: "删除的项目会先保存在这里。\n你可以恢复项目，或确认后永久删除。") : nil
            self.updateChrome()
            if self.reloadPending { self.reloadTrash() }
        }
    }
    private func updateChrome() {
        selectButton.title = isEditing ? "完成" : "选择"
        selectButton.isEnabled = !runner.isBusy && (!entries.isEmpty || isEditing)
        emptyButton.isEnabled = !runner.isBusy && !entries.isEmpty
        navigationItem.rightBarButtonItems = [selectButton, emptyButton]
        navigationItem.prompt = isEditing ? "已选择 \(selectedIDs.count) 项" : nil
        let restore = UIBarButtonItem(title: "恢复所选", style: .plain, target: self, action: #selector(restoreSelected))
        let delete = UIBarButtonItem(title: "永久删除", style: .plain, target: self, action: #selector(deleteSelected))
        delete.tintColor = .systemRed
        restore.isEnabled = !selectedIDs.isEmpty && !runner.isBusy
        delete.isEnabled = restore.isEnabled
        deleteButton = delete
        toolbarItems = [restore, UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), delete]
        navigationController?.setToolbarHidden(!isEditing, animated: true)
    }
    @objc private func toggleSelection() {
        guard !runner.isBusy else { return }
        selectedIDs.removeAll()
        setEditing(!isEditing, animated: true)
        updateChrome()
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        entries.isEmpty ? nil : "共 \(entries.count) 项。恢复时会优先放回原位置；原位置不可访问时恢复至“我的文件”。同名文件不会被覆盖。"
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: FileListCell.reuseID, for: indexPath) as! FileListCell
        let entry = entries[indexPath.row]
        cell.configure(name: entry.originalName,
                       detail: "\(FileUI.dateFormatter.string(from: entry.trashedAt))\n原位置：\(entry.originalPath)",
                       symbol: "trash.fill", tint: .systemOrange)
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let entry = entries[indexPath.row]
        if isEditing { selectedIDs.insert(entry.id); updateChrome(); return }
        tableView.deselectRow(at: indexPath, animated: true)
        guard !runner.isBusy else { return }
        let sheet = UIAlertController(title: entry.originalName, message: "原位置：\(entry.originalPath)", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "恢复", style: .default) { [weak self] _ in self?.restore([entry]) })
        sheet.addAction(UIAlertAction(title: "永久删除…", style: .destructive) { [weak self] _ in
            self?.confirmDelete([entry], source: tableView.cellForRow(at: indexPath))
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        FileUI.anchor(self, sheet, source: tableView.cellForRow(at: indexPath))
        present(sheet, animated: true)
    }
    override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard isEditing else { return }
        selectedIDs.remove(entries[indexPath.row].id)
        updateChrome()
    }
    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    private var selectedEntries: [TrashEntry] { entries.filter { selectedIDs.contains($0.id) } }
    @objc private func restoreSelected() { restore(selectedEntries) }
    @objc private func deleteSelected() { confirmDelete(selectedEntries, barButton: deleteButton) }
    private func restore(_ selected: [TrashEntry]) {
        guard !selected.isEmpty, !runner.isBusy else { return }
        run(title: "正在恢复…", work: { [store] in
            var restored: [URL] = [], failures: [String] = []
            for entry in selected {
                do { restored.append(try store.restore(entry)) }
                catch { failures.append("\(entry.originalName)：\(error.localizedDescription)") }
            }
            if !failures.isEmpty { throw BrowserBatchError(operation: "恢复", completed: restored.count, failures: failures) }
            return restored
        }) { [weak self] urls in
            guard let self = self else { return }
            let paths = urls.prefix(3).map(\.path).joined(separator: "\n")
            let alert = UIAlertController(title: "已恢复 \(urls.count) 项", message: "恢复位置：\n\(paths)" + (urls.count > 3 ? "\n…" : ""), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            self.present(alert, animated: true)
        }
    }
    private func confirmDelete(_ selected: [TrashEntry], barButton: UIBarButtonItem? = nil, source: UIView? = nil) {
        guard !selected.isEmpty, !runner.isBusy else { return }
        FileUI.confirm(in: self, title: "永久删除 \(selected.count) 个项目？", message: "此操作无法撤销，文件将无法恢复。",
                       destructiveTitle: "永久删除", barButton: barButton, source: source) { [weak self] in
            guard let self = self else { return }
            self.run(title: "正在永久删除…", work: { [store = self.store] in try store.deleteForever(selected) }) { _ in }
        }
    }
    @objc private func emptyTrash() {
        guard !entries.isEmpty, !runner.isBusy else { return }
        FileUI.confirm(in: self, title: "清空回收站？", message: "将永久删除回收站中的所有项目。此操作无法撤销。",
                       destructiveTitle: "清空回收站", barButton: emptyButton) { [weak self] in
            guard let self = self else { return }
            self.run(title: "正在清空回收站…", work: { [store = self.store] in try store.emptyTrash() }) { _ in }
        }
    }
    private func run<T>(title: String, work: @escaping () throws -> T, success: @escaping (T) -> Void) {
        guard !runner.isBusy else { return }
        runner.run(in: self, title: title, work: work) { [weak self] result in
            guard let self = self else { return }
            self.selectedIDs.removeAll()
            self.setEditing(false, animated: true)
            self.updateChrome()
            switch result {
            case .success(let value): success(value)
            case .failure(let error): FileUI.error(error, in: self)
            }
            FileUI.notify()
        }
        updateChrome()
    }
    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard !runner.isBusy, !isEditing else { return nil }
        let entry = entries[indexPath.row]
        let source = tableView.cellForRow(at: indexPath)
        return UIContextMenuConfiguration(identifier: entry.id as NSString, previewProvider: nil) { [weak self, weak source] _ in
            UIMenu(children: [
                UIAction(title: "恢复", image: UIImage(systemName: "arrow.uturn.backward")) { _ in self?.restore([entry]) },
                UIAction(title: "永久删除…", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.confirmDelete([entry], source: source)
                }
            ])
        }
    }
    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !runner.isBusy, !isEditing else { return nil }
        let entry = entries[indexPath.row]
        let source = tableView.cellForRow(at: indexPath)
        let delete = UIContextualAction(style: .destructive, title: "永久删除") { [weak self, weak source] _, _, done in
            done(false)
            self?.confirmDelete([entry], source: source)
        }
        let restore = UIContextualAction(style: .normal, title: "恢复") { [weak self] _, _, done in
            done(true)
            self?.restore([entry])
        }
        restore.backgroundColor = .systemTeal
        restore.image = UIImage(systemName: "arrow.uturn.backward")
        let configuration = UISwipeActionsConfiguration(actions: [delete, restore])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}
