import UIKit
import AVKit
import AVFoundation
import QuickLook
import UniformTypeIdentifiers

struct FilePreviewError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Call only from a worker queue. The browser, not a preview, owns security scope.
enum FilePreviewAccess {
    static func read<T>(_ url: URL, _ body: @escaping (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            result = Result { try body(coordinatedURL) }
        }
        if let error = coordinationError { throw error }
        guard let value = result else { throw FilePreviewError("无法取得文件的读取权限。") }
        return try value.get()
    }

    static func replace<T>(_ url: URL, _ body: @escaping (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            result = Result { try body(coordinatedURL) }
        }
        if let error = coordinationError { throw error }
        guard let value = result else { throw FilePreviewError("无法取得文件的写入权限。") }
        return try value.get()
    }

    static func readableValues(_ url: URL) throws -> URLResourceValues {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                      .isReadableKey, .fileSizeKey, .contentTypeKey])
        guard values.isDirectory != true, values.isRegularFile != false else {
            throw FilePreviewError("只能预览普通文件，不能预览文件夹或特殊设备。")
        }
        guard values.isReadable != false else { throw FilePreviewError("没有读取此文件的权限。") }
        return values
    }
}

@MainActor
enum PreviewUI {
    static func error(_ error: Error, title: String = "无法打开文件", from presenter: UIViewController) {
        let alert = UIAlertController(title: title, message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        presenter.present(alert, animated: true)
    }

    static func share(_ url: URL, from presenter: UIViewController, anchor: UIBarButtonItem? = nil) {
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            if let anchor = anchor {
                popover.barButtonItem = anchor
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                            y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(activity, animated: true)
    }

    static func after(_ alert: UIAlertController?, perform action: @escaping () -> Void) {
        guard let alert = alert, alert.presentingViewController != nil else { action(); return }
        alert.dismiss(animated: true, completion: action)
    }
}

@MainActor
enum PreviewCoordinator {
    private final class Request { var cancelled = false }

    static func open(_ url: URL, from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        guard url.isFileURL else {
            PreviewUI.error(FilePreviewError("仅支持本地文件。"), from: presenter)
            return
        }
        let request = Request()
        let loading = UIAlertController(title: "正在打开", message: "正在读取文件信息…", preferredStyle: .alert)
        loading.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in request.cancelled = true })
        presenter.present(loading, animated: true) {
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result {
                    try FilePreviewAccess.read(url) { try FilePreviewAccess.readableValues($0).contentType }
                }
                DispatchQueue.main.async {
                    guard !request.cancelled else { return }
                    loading.dismiss(animated: true) {
                        guard !request.cancelled, presenter.viewIfLoaded?.window != nil else { return }
                        switch result {
                        case .success(let type): route(url, type: type, from: presenter)
                        case .failure(let error): PreviewUI.error(error, from: presenter)
                        }
                    }
                }
            }
        }
    }

    private static func route(_ url: URL, type: UTType?, from presenter: UIViewController) {
        let ext = url.pathExtension.lowercased()
        let fileType = type ?? UTType(filenameExtension: ext)
        let textExtensions: Set<String> = ["txt", "text", "log", "csv", "tsv", "json", "jsonl", "ndjson",
            "xml", "html", "htm", "xhtml", "svg", "md", "markdown", "yaml", "yml", "toml", "ini", "cfg",
            "conf", "properties", "swift", "c", "h", "cpp", "hpp", "m", "mm", "py", "js", "mjs", "jsx",
            "ts", "tsx", "css", "scss", "less", "sh", "bash", "zsh", "sql", "rb", "go", "rs", "java", "kt"]
        let textNames: Set<String> = ["readme", "license", "makefile", "dockerfile", ".gitignore", ".env"]
        // Active formats are always source text, never an unrestricted web view.
        if textExtensions.contains(ext) || textNames.contains(url.lastPathComponent.lowercased()) ||
            fileType?.conforms(to: .plainText) == true || fileType?.conforms(to: .sourceCode) == true {
            present(TextEditorViewController(url: url), from: presenter)
        } else if fileType?.conforms(to: .image) == true {
            present(ImagePreviewViewController(url: url), from: presenter)
        } else if fileType?.conforms(to: .audiovisualContent) == true ||
                    ["mp4", "mov", "m4v", "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"].contains(ext) {
            present(FilePlayerViewController(url: url), from: presenter)
        } else {
            presentQuickLook(url, from: presenter)
        }
    }

    private static func present(_ controller: UIViewController, from presenter: UIViewController) {
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        presenter.present(navigation, animated: true)
    }

    static func presentQuickLook(_ url: URL, from presenter: UIViewController) {
        guard QLPreviewController.canPreview(url as NSURL) else {
            let alert = UIAlertController(title: "无法预览", message: "系统不支持预览此格式。可共享给其他应用打开。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "共享", style: .default) { [weak presenter, weak alert] _ in
                PreviewUI.after(alert) {
                    if let presenter = presenter { PreviewUI.share(url, from: presenter) }
                }
            })
            presenter.present(alert, animated: true)
            return
        }
        presenter.present(FileQuickLookController(url: url), animated: true)
    }
}

// Each controller is its own retained data source. Opening a second preview cannot
// replace the URL belonging to an earlier preview in another scene.
@MainActor
private final class FileQuickLookController: QLPreviewController, QLPreviewControllerDataSource {
    private let fileURL: URL
    init(url: URL) {
        fileURL = url
        super.init(nibName: nil, bundle: nil)
        dataSource = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        fileURL as NSURL
    }
}

@MainActor
private final class FilePlayerViewController: UIViewController, UIAdaptivePresentationControllerDelegate {
    private let playerController = AVPlayerViewController()
    private var player: AVPlayer? {
        get { playerController.player }
        set { playerController.player = newValue }
    }
    private let fileURL: URL
    private let asset: AVURLAsset
    private let spinner = UIActivityIndicatorView(style: .large)
    private var statusObservation: NSKeyValueObservation?
    private var failureObserver: NSObjectProtocol?
    private var closed = false
    private var showingFailure = false
    private lazy var shareButton = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareFile))

    init(url: URL) {
        fileURL = url
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        super.init(nibName: nil, bundle: nil)
        title = url.lastPathComponent
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = shareButton
        view.backgroundColor = .systemBackground
        // AVPlayerViewController supports containment, not subclassing.
        addChild(playerController)
        playerController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerController.view)
        NSLayoutConstraint.activate([
            playerController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerController.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            playerController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        playerController.didMove(toParent: self)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        spinner.startAnimating()
        asset.loadValuesAsynchronously(forKeys: ["playable"]) { [weak self] in
            DispatchQueue.main.async { self?.finishLoading() }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
    }

    private func finishLoading() {
        guard !closed else { return }
        spinner.stopAnimating()
        var error: NSError?
        guard asset.statusOfValue(forKey: "playable", error: &error) == .loaded, asset.isPlayable else {
            showFailure(error ?? FilePreviewError("系统无法播放此媒体的格式或编码。") as NSError)
            return
        }
        let item = AVPlayerItem(asset: asset)
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let error = item.error ?? FilePreviewError("媒体读取失败，文件可能已移动或无法访问。")
            DispatchQueue.main.async { self?.showFailure(error) }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
                                                                 object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            DispatchQueue.main.async {
                self?.showFailure(error ?? FilePreviewError("媒体播放中断。"))
            }
        }
        player = AVPlayer(playerItem: item)
        player?.play()
    }

    private func showFailure(_ error: Error) {
        guard !closed, !showingFailure else { return }
        player?.pause()
        showingFailure = true
        let alert = UIAlertController(title: "无法播放", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    @objc private func shareFile() { PreviewUI.share(fileURL, from: self, anchor: shareButton) }
    @objc private func close() {
        stopPlayback()
        dismiss(animated: true)
    }
    private func stopPlayback() {
        closed = true
        player?.pause()
        asset.cancelLoading()
        statusObservation = nil
        if let observer = failureObserver {
            NotificationCenter.default.removeObserver(observer)
            failureObserver = nil
        }
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { stopPlayback() }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true { stopPlayback() }
    }
    deinit {
        asset.cancelLoading()
        if let observer = failureObserver { NotificationCenter.default.removeObserver(observer) }
    }
}
