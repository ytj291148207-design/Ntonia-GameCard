import UIKit
import UniformTypeIdentifiers

// Shared native presentation and file-row helpers, used by all three tabs.
final class FileScopeAccess {
    private let url: URL
    private let active: Bool
    init(_ url: URL) {
        self.url = url
        active = url.startAccessingSecurityScopedResource()
    }
    deinit { if active { url.stopAccessingSecurityScopedResource() } }
}

struct BrowserBatchError: LocalizedError {
    let operation: String
    let completed: Int
    let failures: [String]
    var errorDescription: String? {
        let details = failures.prefix(4).joined(separator: "\n")
        return "\(operation)成功 \(completed) 项，\(failures.count) 项未完成。\n\n\(details)" +
            (failures.count > 4 ? "\n另有 \(failures.count - 4) 项失败。" : "") +
            "\n\n已完成的项目不会回滚，请刷新后检查。"
    }
}

final class FileTaskRunner {
    private(set) var isBusy = false
    func run<T>(in presenter: UIViewController, title: String,
                work: @escaping () throws -> T,
                completion: @escaping (Result<T, Error>) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        let host = presenter.navigationController?.view ?? presenter.view!
        let overlay = FileBusyOverlay(title: title)
        let pending = DispatchWorkItem {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                overlay.topAnchor.constraint(equalTo: host.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor)
            ])
            UIAccessibility.post(notification: .announcement, argument: title)
        }
        // Avoid flashing a HUD for fast directory reads.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: pending)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async { [self, presenter] in
                pending.cancel()
                overlay.removeFromSuperview()
                isBusy = false
                // The presenter retains its security scope until the IO finishes.
                withExtendedLifetime(presenter) { completion(result) }
            }
        }
    }
}

private final class FileBusyOverlay: UIView {
    init(title: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor.systemBackground.withAlphaComponent(0.65)
        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        panel.layer.cornerRadius = 20
        panel.clipsToBounds = true
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.startAnimating()
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.numberOfLines = 0
        label.textAlignment = .center
        let hint = UILabel()
        hint.text = "正在处理文件，请保持应用打开"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        hint.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [spinner, label, hint])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        addSubview(panel)
        panel.contentView.addSubview(stack)
        panel.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -28)
        ])
        accessibilityViewIsModal = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class FileListCell: UITableViewCell {
    static let reuseID = "FileListCell"
    private let iconBox = UIView()
    private let symbolView = UIImageView()
    private let nameLabel = UILabel()
    private let detailLabel = UILabel()
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        iconBox.layer.cornerRadius = 11
        symbolView.contentMode = .scaleAspectFit
        iconBox.addSubview(symbolView)
        nameLabel.font = .preferredFont(forTextStyle: .body)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .preferredFont(forTextStyle: .caption1)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 2
        [nameLabel, detailLabel].forEach { $0.adjustsFontForContentSizeCategory = true }
        let labels = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
        labels.axis = .vertical
        labels.spacing = 4
        contentView.addSubview(iconBox)
        contentView.addSubview(labels)
        [iconBox, symbolView, labels].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            iconBox.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            iconBox.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: 42),
            iconBox.heightAnchor.constraint(equalToConstant: 42),
            symbolView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            symbolView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            symbolView.widthAnchor.constraint(equalToConstant: 25),
            symbolView.heightAnchor.constraint(equalToConstant: 25),
            labels.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: 12),
            labels.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            labels.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            labels.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 70)
        ])
        editingAccessoryType = .none
    }
    func configure(name: String, detail: String, symbol: String, tint: UIColor,
                   disclosure: Bool = false) {
        nameLabel.text = name
        detailLabel.text = detail
        symbolView.image = UIImage(systemName: symbol)
        symbolView.tintColor = tint
        iconBox.backgroundColor = tint.withAlphaComponent(0.12)
        accessoryType = disclosure ? .disclosureIndicator : .none
        accessibilityLabel = "\(name)，\(detail)"
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class FileSummaryView: UIView {
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let pathLabel = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        titleLabel.font = .preferredFont(forTextStyle: .title3)
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        pathLabel.font = .preferredFont(forTextStyle: .caption1)
        detailLabel.textColor = .secondaryLabel
        pathLabel.textColor = .secondaryLabel
        pathLabel.lineBreakMode = .byTruncatingMiddle
        let labels = [titleLabel, detailLabel, pathLabel]
        labels.forEach { $0.numberOfLines = 2; $0.adjustsFontForContentSizeCategory = true }
        let stack = UIStackView(arrangedSubviews: labels)
        stack.axis = .vertical
        stack.spacing = 6
        addSubview(card)
        card.addSubview(stack)
        card.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])
    }
    func update(title: String, detail: String, path: String) {
        titleLabel.text = title
        detailLabel.text = detail
        pathLabel.text = path
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class FileEmptyStateView: UIView {
    private let button = UIButton(type: .system)
    private var action: (() -> Void)?
    init(symbol: String, title: String, message: String, buttonTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.action = action
        super.init(frame: .zero)
        let image = UIImageView(image: UIImage(systemName: symbol))
        image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 46, weight: .light)
        image.tintColor = .tertiaryLabel
        image.contentMode = .scaleAspectFit
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        let detail = UILabel()
        detail.text = message
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.textColor = .secondaryLabel
        [heading, detail].forEach {
            $0.textAlignment = .center; $0.numberOfLines = 0
            $0.adjustsFontForContentSizeCategory = true
        }
        button.configuration = .tinted()
        button.setTitle(buttonTitle, for: .normal)
        button.isHidden = buttonTitle == nil
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [image, heading, detail, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),
            image.heightAnchor.constraint(equalToConstant: 58)
        ])
    }
    @objc private func tapped() { action?() }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

enum FileUI {
    static let changed = Notification.Name("NtoniaFilesChanged")
    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }
    static func icon(for item: FileItem) -> (String, UIColor) {
        if item.isDirectory { return ("folder.fill", .systemTeal) }
        if item.isArchive { return ("doc.zipper", .systemOrange) }
        let type = UTType(filenameExtension: item.url.pathExtension)
        if type?.conforms(to: .image) == true { return ("photo.fill", .systemPink) }
        if type?.conforms(to: .movie) == true { return ("film.fill", .systemPurple) }
        if type?.conforms(to: .audio) == true { return ("waveform", .systemIndigo) }
        if type?.conforms(to: .pdf) == true { return ("doc.richtext.fill", .systemRed) }
        if type?.conforms(to: .text) == true { return ("doc.text.fill", .systemBlue) }
        return ("doc.fill", .systemGray)
    }
    static func detail(for item: FileItem) -> String {
        let kind = item.isDirectory ? "文件夹" : bytes(item.size)
        return "\(kind) · \(dateFormatter.string(from: item.modified))"
    }
    static func anchor(_ controller: UIViewController, _ presented: UIViewController,
                       barButton: UIBarButtonItem? = nil, source: UIView? = nil) {
        guard let popover = presented.popoverPresentationController else { return }
        if let barButton = barButton { popover.barButtonItem = barButton }
        else {
            let view = source ?? controller.view!
            popover.sourceView = view
            popover.sourceRect = source == nil
                ? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                : view.bounds
            popover.permittedArrowDirections = source == nil ? [] : .any
        }
    }
    static func error(_ error: Error, in presenter: UIViewController,
                      retry: (() -> Void)? = nil) {
        let alert = UIAlertController(title: "操作未完成", message: error.localizedDescription +
            "\n\n请检查访问权限和可用空间；外部位置不可用时，可在“位置”中重新添加文件夹。",
            preferredStyle: .alert)
        if let retry = retry { alert.addAction(UIAlertAction(title: "重试", style: .default) { _ in retry() }) }
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        var host = presenter
        while let next = host.presentedViewController, !next.isBeingDismissed { host = next }
        host.present(alert, animated: true)
    }
    static func confirm(in presenter: UIViewController, title: String, message: String,
                        destructiveTitle: String, barButton: UIBarButtonItem? = nil,
                        source: UIView? = nil, action: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: destructiveTitle, style: .destructive) { _ in action() })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchor(presenter, alert, barButton: barButton, source: source)
        presenter.present(alert, animated: true)
    }
    static func prompt(in presenter: UIViewController, title: String, message: String? = nil,
                       value: String, placeholder: String, submit: String = "保存",
                       completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField {
            $0.text = value
            $0.placeholder = placeholder
            $0.clearButtonMode = .whileEditing
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.accessibilityIdentifier = "file.name"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: submit, style: .default) { _ in
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
                  !name.contains(":"), !name.contains("\0") else {
                let error = NSError(domain: "NtoniaFiles", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "名称不能为空、不能为 . 或 ..，也不能包含 /、: 或空字符。"
                ])
                DispatchQueue.main.async { self.error(error, in: presenter) }
                return
            }
            completion(name)
        })
        presenter.present(alert, animated: true)
    }
    static func share(_ urls: [URL], in presenter: UIViewController,
                      barButton: UIBarButtonItem? = nil, source: UIView? = nil) {
        guard !urls.isEmpty else { return }
        let activity = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        anchor(presenter, activity, barButton: barButton, source: source)
        presenter.present(activity, animated: true)
    }
    static func setHeader(_ header: UIView, on table: UITableView) {
        let width = table.bounds.width
        guard width > 0 else { return }
        let size = header.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                  withHorizontalFittingPriority: .required,
                                                  verticalFittingPriority: .fittingSizeLevel)
        if table.tableHeaderView !== header || header.frame.width != width || abs(header.frame.height - size.height) > 0.5 {
            header.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
            table.tableHeaderView = header
        }
    }
    static func notify() { NotificationCenter.default.post(name: changed, object: nil) }
}

final class BrowserViewController: UIViewController {
    private enum SortOrder: String, CaseIterable {
        case name = "名称", date = "修改日期", size = "大小"
    }
    private let folder: URL
    private let scope: URL?
    private let scopeAccess: FileScopeAccess?
    private let store = FileStore.shared
    private let runner = FileTaskRunner()
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let search = UISearchController(searchResultsController: nil)
    private let summary = FileSummaryView()
    private var items: [FileItem] = []
    private var visibleItems: [FileItem] = []
    private var selectedURLs = Set<URL>()
    private var sortOrder: SortOrder = .name
    private var ascending = true
    private var showHidden = false
    private var reloadPending = false
    private var loadError: Error?
    private var observer: NSObjectProtocol?
    private var addItem: UIBarButtonItem!
    private var selectItem: UIBarButtonItem!
    private var moreItem: UIBarButtonItem!
    private var pasteItem: UIBarButtonItem!
    private var shareItem: UIBarButtonItem?
    private var deleteItem: UIBarButtonItem?
    private var isSelecting: Bool { table.isEditing }
    private var selectedItems: [FileItem] { visibleItems.filter { selectedURLs.contains($0.url) } }
    private var folderTitle: String {
        folder.standardizedFileURL == store.documentsURL.standardizedFileURL ? "我的文件" : folder.lastPathComponent
    }

    init(folder: URL, scope: URL? = nil) {
        self.folder = folder
        self.scope = scope
        scopeAccess = scope.map { FileScopeAccess($0) }
        super.init(nibName: nil, bundle: nil)
        title = folder.standardizedFileURL == FileStore.shared.documentsURL.standardizedFileURL ? "我的文件" : folder.lastPathComponent
        tabBarItem.image = UIImage(systemName: "folder")
        tabBarItem.selectedImage = UIImage(systemName: "folder.fill")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    deinit { if let observer = observer { NotificationCenter.default.removeObserver(observer) } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .automatic
        table.accessibilityIdentifier = "browser.table"
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelectionDuringEditing = true
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 76
        table.keyboardDismissMode = .onDrag
        table.register(FileListCell.self, forCellReuseIdentifier: FileListCell.reuseID)
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(refreshRequested), for: .valueChanged)
        table.refreshControl = refresh
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "搜索当前文件夹"
        search.searchBar.accessibilityIdentifier = "browser.search"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        selectItem = UIBarButtonItem(title: "选择", style: .plain, target: self, action: #selector(toggleSelection))
        selectItem.accessibilityIdentifier = "browser.select"
        addItem = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: nil, action: nil)
        addItem.accessibilityLabel = "新建与导入"
        addItem.accessibilityIdentifier = "browser.add"
        moreItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), style: .plain, target: nil, action: nil)
        moreItem.accessibilityLabel = "排序与显示选项"
        pasteItem = UIBarButtonItem(image: UIImage(systemName: "doc.on.clipboard"), style: .plain,
                                    target: self, action: #selector(pasteClipboard))
        pasteItem.accessibilityIdentifier = "browser.paste"
        pasteItem.accessibilityLabel = "粘贴"
        observer = NotificationCenter.default.addObserver(forName: FileUI.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isViewLoaded else { return }
            if self.view.window != nil { self.reloadFolder() } else { self.reloadPending = true }
        }
        updateChrome()
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(false, animated: animated)
        reloadFolder()
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        FileUI.setHeader(summary, on: table)
    }
    @objc private func refreshRequested() { reloadFolder() }

    private func reloadFolder() {
        guard !runner.isBusy else { reloadPending = true; return }
        reloadPending = false
        let directory = folder, hidden = showHidden
        runner.run(in: self, title: "正在读取文件夹…", work: { [store] in
            try store.list(directory, showHidden: hidden)
        }) { [weak self] result in
            guard let self = self else { return }
            self.table.refreshControl?.endRefreshing()
            switch result {
            case .success(let items):
                self.items = items
                self.loadError = nil
                self.rebuildList()
            case .failure(let error):
                self.items = []
                self.loadError = error
                self.rebuildList()
                FileUI.error(error, in: self, retry: { [weak self] in self?.reloadFolder() })
            }
            if self.reloadPending { self.reloadFolder() }
        }
    }

    private func rebuildList() {
        let query = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        visibleItems = items.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        visibleItems.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let comparison: ComparisonResult
            switch sortOrder {
            case .name: comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .date:
                comparison = lhs.modified == rhs.modified ? lhs.name.localizedStandardCompare(rhs.name)
                    : (lhs.modified < rhs.modified ? .orderedAscending : .orderedDescending)
            case .size:
                comparison = lhs.size == rhs.size ? lhs.name.localizedStandardCompare(rhs.name)
                    : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
            }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        selectedURLs.formIntersection(Set(visibleItems.map(\.url)))
        table.reloadData()
        if isSelecting {
            for (row, item) in visibleItems.enumerated() where selectedURLs.contains(item.url) {
                table.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
            }
        }
        let folders = items.filter(\.isDirectory).count
        let totalSize = items.filter { !$0.isDirectory }.reduce(Int64(0)) { partial, item in
            let (sum, overflow) = partial.addingReportingOverflow(item.size)
            return overflow ? Int64.max : sum
        }
        let count = query.isEmpty ? "\(folders) 个文件夹 · \(items.count - folders) 个文件" : "找到 \(visibleItems.count) 项 · 仅当前文件夹"
        summary.update(title: folderTitle, detail: "\(count) · 文件共 \(FileUI.bytes(totalSize))",
                       path: folder.path)
        FileUI.setHeader(summary, on: table)
        if visibleItems.isEmpty {
            if loadError != nil {
                table.backgroundView = FileEmptyStateView(symbol: "folder.badge.questionmark", title: "无法读取文件夹",
                    message: "检查位置是否仍可访问，或重新添加该位置。", buttonTitle: "重试") { [weak self] in self?.reloadFolder() }
            } else if !query.isEmpty {
                table.backgroundView = FileEmptyStateView(symbol: "magnifyingglass", title: "没有匹配的文件",
                    message: "试试其他名称。搜索不包含子文件夹。")
            } else {
                table.backgroundView = FileEmptyStateView(symbol: "folder", title: "文件夹是空的",
                    message: "轻点右上角 ＋ 新建文件，或从“文件”导入。")
            }
        } else { table.backgroundView = nil }
        updateChrome()
    }

    private func updateChrome() {
        guard isViewLoaded else { return }
        selectItem.title = isSelecting ? "完成" : "选择"
        selectItem.style = isSelecting ? .done : .plain
        selectItem.isEnabled = !runner.isBusy && (!visibleItems.isEmpty || isSelecting)
        addItem.menu = makeAddMenu()
        moreItem.menu = makeOptionsMenu()
        addItem.isEnabled = !runner.isBusy && !isSelecting
        moreItem.isEnabled = !runner.isBusy
        navigationItem.rightBarButtonItems = [selectItem, addItem, moreItem]
        pasteItem.isEnabled = store.hasClipboard && !runner.isBusy
        let flexible = { UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil) }
        if isSelecting {
            let copy = UIBarButtonItem(image: UIImage(systemName: "doc.on.doc"), style: .plain,
                                      target: self, action: #selector(copySelected))
            copy.accessibilityLabel = "复制所选项目"
            let cut = UIBarButtonItem(image: UIImage(systemName: "scissors"), style: .plain,
                                     target: self, action: #selector(cutSelected))
            cut.accessibilityLabel = "剪切所选项目"
            let share = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareSelected))
            share.accessibilityLabel = "共享所选项目"
            let trash = UIBarButtonItem(barButtonSystemItem: .trash, target: self, action: #selector(trashSelected))
            trash.accessibilityLabel = "移到废纸篓"
            [copy, cut, share, trash].forEach { $0.isEnabled = !selectedURLs.isEmpty && !runner.isBusy }
            shareItem = share
            deleteItem = trash
            toolbarItems = [copy, flexible(), cut, flexible(), share, flexible(), trash]
            navigationItem.prompt = "已选择 \(selectedURLs.count) 项"
        } else {
            let count = UIBarButtonItem(title: "\(visibleItems.count) 项", style: .plain, target: nil, action: nil)
            count.isEnabled = false
            let refresh = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(refreshRequested))
            refresh.accessibilityLabel = "刷新文件夹"
            refresh.isEnabled = !runner.isBusy
            toolbarItems = [pasteItem, flexible(), count, flexible(), refresh]
            navigationItem.prompt = nil
            shareItem = nil
            deleteItem = nil
        }
        navigationController?.toolbar.accessibilityIdentifier = "browser.toolbar"
    }

    private func makeAddMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "新建文件夹", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in self?.newFolder() },
            UIAction(title: "新建文本", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in self?.newText() },
            UIAction(title: "导入文件（复制）", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.importFiles() }
        ])
    }
    private func makeOptionsMenu() -> UIMenu {
        let sortActions = SortOrder.allCases.map { order in
            UIAction(title: order.rawValue, state: sortOrder == order ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.sortOrder = order
                self.ascending = order == .name
                self.rebuildList()
            }
        }
        let sort = UIMenu(title: "排序（文件夹优先）", image: UIImage(systemName: "arrow.up.arrow.down"), children: sortActions + [
            UIAction(title: "升序", state: ascending ? .on : .off) { [weak self] _ in self?.ascending = true; self?.rebuildList() },
            UIAction(title: "降序", state: !ascending ? .on : .off) { [weak self] _ in self?.ascending = false; self?.rebuildList() }
        ])
        var actions: [UIMenuElement] = [sort,
            UIAction(title: "显示隐藏项目", image: UIImage(systemName: "eye"), state: showHidden ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.showHidden.toggle()
                self.reloadFolder()
            },
            UIAction(title: "粘贴", image: UIImage(systemName: "doc.on.clipboard"), attributes: store.hasClipboard ? [] : .disabled) { [weak self] _ in self?.pasteClipboard() }
        ]
        if isSelecting {
            let allSelected = !visibleItems.isEmpty && selectedURLs.count == visibleItems.count
            actions.append(UIAction(title: allSelected ? "取消全选" : "全选", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                guard let self = self else { return }
                self.selectedURLs = allSelected ? [] : Set(self.visibleItems.map(\.url))
                self.rebuildList()
            })
            actions.append(UIAction(title: "压缩所选项目", image: UIImage(systemName: "doc.zipper"), attributes: selectedURLs.isEmpty ? .disabled : []) { [weak self] _ in
                guard let self = self else { return }
                self.compress(self.selectedItems.map(\.url))
            })
        }
        return UIMenu(children: actions)
    }

    @objc private func toggleSelection() {
        guard !runner.isBusy else { return }
        selectedURLs.removeAll()
        table.setEditing(!isSelecting, animated: true)
        updateChrome()
    }
    private func finishSelection() {
        selectedURLs.removeAll()
        table.setEditing(false, animated: true)
        updateChrome()
    }
    @objc private func copySelected() { putOnClipboard(selectedItems.map(\.url), mode: .copy) }
    @objc private func cutSelected() { putOnClipboard(selectedItems.map(\.url), mode: .move) }
    private func putOnClipboard(_ urls: [URL], mode: ClipboardMode) {
        guard !runner.isBusy, !urls.isEmpty else { return }
        store.setClipboard(urls, mode: mode, scope: scope)
        finishSelection()
        let verb = mode == .copy ? "已复制" : "已剪切"
        navigationItem.prompt = "\(verb) \(urls.count) 项，请前往目标文件夹粘贴"
        UIAccessibility.post(notification: .announcement, argument: navigationItem.prompt)
        updateChrome()
        navigationItem.prompt = "\(verb) \(urls.count) 项，请前往目标文件夹粘贴"
    }
    @objc private func pasteClipboard() {
        guard !runner.isBusy, store.hasClipboard else { return }
        let paste = { [weak self] in
            guard let self = self else { return }
            let target = self.folder
            self.mutate(title: "正在粘贴…", work: { [store = self.store] in try store.paste(into: target) }) { _ in }
        }
        if store.clipboardMode == .move {
            FileUI.confirm(in: self, title: "移动 \(store.clipboardURLs.count) 个项目？",
                           message: "项目将从原位置移至“\(folderTitle)”。同名项目会保留为不同名称。",
                           destructiveTitle: "移动到这里", barButton: pasteItem, action: paste)
        } else { paste() }
    }
    private func newFolder() {
        guard !runner.isBusy else { return }
        FileUI.prompt(in: self, title: "新建文件夹", value: "", placeholder: "文件夹名称", submit: "创建") { [weak self] name in
            guard let self = self else { return }
            let target = self.folder
            self.mutate(title: "正在创建文件夹…", work: { [store = self.store] in
                try store.createFolder(in: target, name: name)
            }) { _ in }
        }
    }
    private func newText() {
        guard !runner.isBusy else { return }
        FileUI.prompt(in: self, title: "新建文本", message: "使用 UTF-8 编码，创建后可立即编辑。",
                      value: "未命名.txt", placeholder: "文件名称", submit: "创建") { [weak self] name in
            guard let self = self else { return }
            let target = self.folder
            let filename = (name as NSString).pathExtension.isEmpty ? name + ".txt" : name
            self.mutate(title: "正在创建文本…", work: { [store = self.store] in
                try store.createText(in: target, name: filename)
            }) { [weak self] url in
                guard let self = self else { return }
                PreviewCoordinator.open(url, from: self)
            }
        }
    }
    private func rename(_ item: FileItem) {
        guard !runner.isBusy else { return }
        FileUI.prompt(in: self, title: "重命名", value: item.name, placeholder: "新名称") { [weak self] name in
            guard let self = self, name != item.name else { return }
            self.mutate(title: "正在重命名…", work: { [store = self.store] in
                try store.rename(item.url, to: name)
            }) { _ in }
        }
    }
    private func importFiles() {
        guard !runner.isBusy else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        present(picker, animated: true)
    }
    private func mutate<T>(title: String, work: @escaping () throws -> T,
                           success: @escaping (T) -> Void) {
        guard !runner.isBusy else { return }
        search.searchBar.resignFirstResponder()
        runner.run(in: self, title: title, work: work) { [weak self] result in
            guard let self = self else { return }
            self.finishSelection()
            switch result {
            case .success(let value): success(value)
            case .failure(let error): FileUI.error(error, in: self)
            }
            // Even a failed batch can have completed some files.
            self.reloadPending = false
            FileUI.notify()
        }
        updateChrome()
    }
    private func compress(_ urls: [URL]) {
        guard !runner.isBusy, !urls.isEmpty else { return }
        let base = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "归档"
        FileUI.prompt(in: self, title: "压缩为 ZIP", message: "原文件会保留；如有同名归档，将自动使用新名称。",
                      value: base + ".zip", placeholder: "归档名称", submit: "压缩") { [weak self] name in
            guard let self = self else { return }
            let archiveName = name.lowercased().hasSuffix(".zip") ? name : name + ".zip"
            let target = self.folder
            self.mutate(title: "正在压缩…", work: {
                try ArchiveService.shared.compress(urls, into: target, name: archiveName)
            }) { _ in }
        }
    }
    private func extract(_ item: FileItem) {
        guard !runner.isBusy else { return }
        let target = folder
        mutate(title: "正在解压…", work: {
            try ArchiveService.shared.extract(item.url, into: target)
        }) { [weak self] result in
            guard let self = self else { return }
            self.navigationController?.pushViewController(BrowserViewController(folder: result, scope: self.scope), animated: true)
        }
    }
    @objc private func shareSelected() {
        guard !runner.isBusy else { return }
        FileUI.share(selectedItems.map(\.url), in: self, barButton: shareItem)
    }
    @objc private func trashSelected() { trash(selectedItems.map(\.url), barButton: deleteItem) }
    private func trash(_ urls: [URL], barButton: UIBarButtonItem? = nil, source: UIView? = nil) {
        guard !runner.isBusy, !urls.isEmpty else { return }
        FileUI.confirm(in: self, title: "移到回收站？",
                       message: "\(urls.count) 个项目将从当前位置移走，可在“回收站”中恢复。",
                       destructiveTitle: "移到回收站", barButton: barButton, source: source) { [weak self] in
            guard let self = self else { return }
            self.mutate(title: "正在移到回收站…", work: { [store = self.store] in
                try store.moveToTrash(urls)
            }) { _ in }
        }
    }

    private func showInfo(_ item: FileItem) {
        guard !runner.isBusy else { return }
        runner.run(in: self, title: "正在读取信息…", work: {
            try item.url.resourceValues(forKeys: [.creationDateKey, .isSymbolicLinkKey, .typeIdentifierKey])
        }) { [weak self] result in
            guard let self = self else { return }
            self.updateChrome()
            switch result {
            case .failure(let error): FileUI.error(error, in: self)
            case .success(let values):
                let typeName = item.isDirectory ? "文件夹" :
                    (values.typeIdentifier.flatMap { UTType($0)?.localizedDescription } ?? "文件")
                var lines = ["名称：\(item.name)", "类型：\(typeName)",
                             "大小：\(item.isDirectory ? "—（不统计文件夹内容）" : FileUI.bytes(item.size))",
                             "修改：\(FileUI.dateFormatter.string(from: item.modified))"]
                if let date = values.creationDate { lines.append("创建：\(FileUI.dateFormatter.string(from: date))") }
                if values.isSymbolicLink == true { lines.append("这是一个符号链接") }
                lines.append("位置：\(item.url.path)")
                let alert = UIAlertController(title: "项目信息", message: lines.joined(separator: "\n\n"), preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "复制路径", style: .default) { _ in UIPasteboard.general.string = item.url.path })
                alert.addAction(UIAlertAction(title: "完成", style: .cancel))
                self.present(alert, animated: true)
            }
            if self.reloadPending { self.reloadFolder() }
        }
        updateChrome()
    }
    private func open(_ item: FileItem) {
        guard !runner.isBusy else { return }
        if item.isDirectory {
            search.searchBar.resignFirstResponder()
            navigationController?.pushViewController(BrowserViewController(folder: item.url, scope: scope), animated: true)
        } else { PreviewCoordinator.open(item.url, from: self) }
    }
    private func contextMenu(for item: FileItem, source: UIView?) -> UIMenu {
        var actions: [UIMenuElement] = [
            UIAction(title: item.isDirectory ? "打开文件夹" : "预览", image: UIImage(systemName: item.isDirectory ? "folder" : "eye")) { [weak self] _ in self?.open(item) },
            UIAction(title: "重命名", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.rename(item) },
            UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.putOnClipboard([item.url], mode: .copy) },
            UIAction(title: "剪切", image: UIImage(systemName: "scissors")) { [weak self] _ in self?.putOnClipboard([item.url], mode: .move) },
            UIAction(title: "共享", image: UIImage(systemName: "square.and.arrow.up")) { [weak self, weak source] _ in
                guard let self = self, !self.runner.isBusy else { return }
                FileUI.share([item.url], in: self, source: source)
            },
            UIAction(title: "压缩为 ZIP", image: UIImage(systemName: "doc.zipper")) { [weak self] _ in self?.compress([item.url]) }
        ]
        if item.isArchive {
            actions.append(UIAction(title: "解压到新文件夹", image: UIImage(systemName: "archivebox")) { [weak self] _ in self?.extract(item) })
        }
        actions.append(UIAction(title: "信息", image: UIImage(systemName: "info.circle")) { [weak self] _ in self?.showInfo(item) })
        actions.append(UIAction(title: "移到回收站", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self, weak source] _ in self?.trash([item.url], source: source) })
        return UIMenu(title: item.name, children: actions)
    }
}

extension BrowserViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visibleItems.count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: FileListCell.reuseID, for: indexPath) as! FileListCell
        let item = visibleItems[indexPath.row]
        let (symbol, tint) = FileUI.icon(for: item)
        cell.configure(name: item.name, detail: FileUI.detail(for: item), symbol: symbol, tint: tint, disclosure: item.isDirectory)
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let item = visibleItems[indexPath.row]
        if isSelecting { selectedURLs.insert(item.url); updateChrome() }
        else { tableView.deselectRow(at: indexPath, animated: true); open(item) }
    }
    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard isSelecting, indexPath.row < visibleItems.count else { return }
        selectedURLs.remove(visibleItems[indexPath.row].url)
        updateChrome()
    }
    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { true }
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard !isSelecting, !runner.isBusy else { return nil }
        let item = visibleItems[indexPath.row]
        let source = tableView.cellForRow(at: indexPath)
        return UIContextMenuConfiguration(identifier: item.url as NSURL, previewProvider: nil) { [weak self, weak source] _ in
            self?.contextMenu(for: item, source: source)
        }
    }
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !isSelecting, !runner.isBusy else { return nil }
        let item = visibleItems[indexPath.row]
        let source = tableView.cellForRow(at: indexPath)
        let trash = UIContextualAction(style: .destructive, title: "回收站") { [weak self, weak source] _, _, done in
            done(false)
            self?.trash([item.url], source: source)
        }
        trash.image = UIImage(systemName: "trash")
        let info = UIContextualAction(style: .normal, title: "信息") { [weak self] _, _, done in
            done(true)
            self?.showInfo(item)
        }
        info.image = UIImage(systemName: "info.circle")
        info.backgroundColor = .systemTeal
        let configuration = UISwipeActionsConfiguration(actions: [trash, info])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

extension BrowserViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) { rebuildList() }
}

extension BrowserViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !urls.isEmpty else { return }
        let target = folder
        // Keep the picker URLs alive and scoped for the full background copy.
        let access = urls.map { FileScopeAccess($0) }
        let importAction: () -> Void = { [weak self] in
            self?.mutate(title: "正在导入副本…", work: { [store = FileStore.shared, access] in
                try withExtendedLifetime(access) { try store.importFiles(urls, into: target) }
            }) { _ in }
        }
        if controller.presentingViewController != nil {
            controller.dismiss(animated: true, completion: importAction)
        } else { importAction() }
    }
}
