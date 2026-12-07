import UIKit
import CoreFoundation

/// Text editing must preserve exact code units, not only Unicode canonical equivalence.
enum TextEditComparison {
    static func differs(_ current: String, from baseline: String) -> Bool {
        !current.utf8.elementsEqual(baseline.utf8)
    }
}

private enum TextFileEncoding: Equatable {
    case utf8(bom: Bool)
    case utf16LE(bom: Bool)
    case utf16BE(bom: Bool)
    case gb18030

    var name: String {
        switch self {
        case .utf8(let bom): return bom ? "UTF-8（BOM）" : "UTF-8"
        case .utf16LE(let bom): return bom ? "UTF-16 LE（BOM）" : "UTF-16 LE"
        case .utf16BE(let bom): return bom ? "UTF-16 BE（BOM）" : "UTF-16 BE"
        case .gb18030: return "GB18030"
        }
    }
    var foundation: String.Encoding {
        switch self {
        case .utf8: return .utf8
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        case .gb18030:
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        }
    }
    var prefix: Data {
        switch self {
        case .utf8(true): return Data([0xEF, 0xBB, 0xBF])
        case .utf16LE(true): return Data([0xFF, 0xFE])
        case .utf16BE(true): return Data([0xFE, 0xFF])
        default: return Data()
        }
    }
}

private struct TextFileSnapshot {
    let data: Data
    let text: String
    let encoding: TextFileEncoding
    let writable: Bool
}

private enum TextFileIO {
    static let maximumBytes = 4 * 1024 * 1024

    static func boundedData(_ url: URL) throws -> Data {
        let values = try FilePreviewAccess.readableValues(url)
        if let size = values.fileSize, size > maximumBytes {
            throw FilePreviewError("为避免内存不足，文本编辑器最多打开 4 MiB 的文件。请使用系统预览或在其他应用中打开。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while true {
            let length = min(64 * 1024, maximumBytes + 1 - data.count)
            guard length > 0 else { throw FilePreviewError("文件在读取期间超过了 4 MiB，已安全停止。") }
            guard let chunk = try handle.read(upToCount: length), !chunk.isEmpty else { break }
            data.append(chunk)
            if data.count > maximumBytes { throw FilePreviewError("文件超过 4 MiB，已安全停止读取。") }
        }
        return data
    }

    static func load(_ url: URL, forced: TextFileEncoding? = nil) throws -> TextFileSnapshot {
        try FilePreviewAccess.read(url) { coordinatedURL in
            let data = try boundedData(coordinatedURL)
            let decoded = try decode(data, forced: forced)
            let writable = try coordinatedURL.resourceValues(forKeys: [.isWritableKey]).isWritable != false
            let parentWritable = (try? coordinatedURL.deletingLastPathComponent()
                .resourceValues(forKeys: [.isWritableKey]).isWritable) != false
            return TextFileSnapshot(data: data, text: decoded.0, encoding: decoded.1,
                                    writable: writable && parentWritable)
        }
    }

    private static func isText(_ string: String) -> Bool {
        !string.unicodeScalars.contains { scalar in
            let value = scalar.value
            return value == 0 || (value < 0x20 && value != 9 && value != 10 && value != 13 && value != 12)
        }
    }

    private static func decoded(_ data: Data, as encoding: TextFileEncoding) -> String? {
        var body = data
        if !encoding.prefix.isEmpty, body.starts(with: encoding.prefix) { body.removeFirst(encoding.prefix.count) }
        guard let string = String(data: body, encoding: encoding.foundation), isText(string) else { return nil }
        // Reject malformed surrogate sequences or implicit lossy decoder replacement.
        guard string.data(using: encoding.foundation, allowLossyConversion: false) == body else { return nil }
        return string
    }

    private static func decode(_ data: Data, forced: TextFileEncoding?) throws -> (String, TextFileEncoding) {
        if let forced = forced {
            var encoding = forced
            switch forced {
            case .utf8: encoding = .utf8(bom: data.starts(with: [0xEF, 0xBB, 0xBF]))
            case .utf16LE: encoding = .utf16LE(bom: data.starts(with: [0xFF, 0xFE]))
            case .utf16BE: encoding = .utf16BE(bom: data.starts(with: [0xFE, 0xFF]))
            case .gb18030: break
            }
            guard let text = decoded(data, as: encoding) else {
                throw FilePreviewError("不能以 \(encoding.name) 无损读取此文件；可能是编码不符、文件损坏或二进制文件。")
            }
            return (text, encoding)
        }
        if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) {
            throw FilePreviewError("此文件使用 UTF-32。编辑器支持 UTF-8、UTF-16 和 GB18030，请使用系统预览。")
        }
        let bomEncoding: TextFileEncoding?
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { bomEncoding = .utf8(bom: true) }
        else if data.starts(with: [0xFF, 0xFE]) { bomEncoding = .utf16LE(bom: true) }
        else if data.starts(with: [0xFE, 0xFF]) { bomEncoding = .utf16BE(bom: true) }
        else { bomEncoding = nil }
        if let encoding = bomEncoding {
            guard let text = decoded(data, as: encoding) else { throw FilePreviewError("文件编码标记存在，但文本内容损坏或包含二进制数据。") }
            return (text, encoding)
        }
        // BOM-less UTF-16: use the alternating NUL pattern before considering UTF-8.
        if data.count >= 2, data.count % 2 == 0 {
            let sample = Array(data.prefix(8192))
            var evenZeros = 0, oddZeros = 0
            for index in sample.indices where sample[index] == 0 {
                if index % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
            }
            let threshold = max(1, sample.count / 10)
            let candidates: [TextFileEncoding] = oddZeros >= evenZeros ? [.utf16LE(bom: false), .utf16BE(bom: false)] : [.utf16BE(bom: false), .utf16LE(bom: false)]
            if max(evenZeros, oddZeros) >= threshold, max(evenZeros, oddZeros) > min(evenZeros, oddZeros) * 2 {
                for encoding in candidates {
                    if let text = decoded(data, as: encoding) { return (text, encoding) }
                }
            }
        }
        for encoding in [TextFileEncoding.utf8(bom: false), .gb18030] {
            if let text = decoded(data, as: encoding) { return (text, encoding) }
        }
        throw FilePreviewError("无法识别为安全的纯文本。支持 UTF-8、UTF-16、GB18030；二进制内容不会进入编辑器。")
    }

    static func encoded(_ text: String, as encoding: TextFileEncoding) -> Data? {
        guard let body = text.data(using: encoding.foundation, allowLossyConversion: false),
              let roundTrip = String(data: body, encoding: encoding.foundation),
              !TextEditComparison.differs(roundTrip, from: text) else { return nil }
        var result = encoding.prefix
        result.append(body)
        return result
    }

    static func save(_ data: Data, to url: URL, baseline: Data) throws {
        guard data.count <= maximumBytes else { throw FilePreviewError("编码后的文本超过 4 MiB，未写入文件。请减少内容后重试。") }
        try FilePreviewAccess.replace(url) { coordinatedURL in
            let writable = try coordinatedURL.resourceValues(forKeys: [.isWritableKey]).isWritable
            let parentWritable = try coordinatedURL.deletingLastPathComponent().resourceValues(forKeys: [.isWritableKey]).isWritable
            guard writable != false, parentWritable != false else {
                throw FilePreviewError("此文件或所在位置为只读，无法原子保存。原文件未更改；可复制文本到其他可写位置。")
            }
            guard try boundedData(coordinatedURL) == baseline else {
                throw FilePreviewError("文件已被其他应用更改。为避免覆盖，未保存；请先复制当前文本，再重新读取文件。")
            }
            // Never fall back to an in-place/truncating write when replacement fails.
            try data.write(to: coordinatedURL, options: .atomic)
        }
    }
}

@MainActor
final class TextEditorViewController: UIViewController, UITextViewDelegate, UIAdaptivePresentationControllerDelegate {
    private enum AfterSave { case stay, close, share }
    private enum SaveResult { case saved(Data), needsUTF8, failed(Error) }
    private let fileURL: URL
    private let textView = UITextView()
    private let statusLabel = UILabel()
    private var snapshot: TextFileSnapshot?
    private var loading = false
    private var saving = false
    private var dirtyHint = false
    private var closed = false
    private var loadGeneration = UUID()
    private lazy var closeButton = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(requestClose))
    private lazy var saveButton = UIBarButtonItem(title: "保存", style: .done, target: self, action: #selector(saveTapped))
    private lazy var shareButton = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareTapped))
    private lazy var encodingButton = UIBarButtonItem(title: "编码", style: .plain, target: self, action: #selector(chooseEncoding))

    init(url: URL) {
        fileURL = url
        super.init(nibName: nil, bundle: nil)
        title = url.lastPathComponent
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = closeButton
        navigationItem.rightBarButtonItems = [saveButton, shareButton, encodingButton]
        statusLabel.font = .preferredFont(forTextStyle: .caption1)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.delegate = self
        textView.backgroundColor = .systemBackground
        textView.textColor = .label
        textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        textView.adjustsFontForContentSizeCategory = true
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.keyboardDismissMode = .interactive
        textView.accessibilityLabel = "文件文本"
        view.addSubview(statusLabel)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 6),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        load()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
        updateControls()
    }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(saveTapped)),
         UIKeyCommand(input: "w", modifierFlags: .command, action: #selector(requestClose))]
    }

    private var hasUnsavedChanges: Bool {
        guard let snapshot = snapshot else { return false }
        let current = textView.text ?? ""
        return TextEditComparison.differs(current, from: snapshot.text)
    }
    private func updateControls() {
        let busy = loading || saving
        saveButton.isEnabled = snapshot?.writable == true && dirtyHint && !busy
        shareButton.isEnabled = !busy
        encodingButton.isEnabled = !busy
        closeButton.isEnabled = !saving
        textView.isEditable = snapshot?.writable == true && !busy
        isModalInPresentation = saving || dirtyHint
        navigationController?.isModalInPresentation = saving || dirtyHint
        title = fileURL.lastPathComponent + (dirtyHint ? " •" : "")
        if loading { statusLabel.text = "正在协调读取文件…" }
        else if saving { statusLabel.text = "正在原子保存，请稍候…" }
        else if let snapshot = snapshot {
            let size = ByteCountFormatter.string(fromByteCount: Int64(snapshot.data.count), countStyle: .file)
            statusLabel.text = "\(snapshot.encoding.name) · \(size) · \(snapshot.writable ? (dirtyHint ? "未保存" : "已保存") : "只读，无法在此位置保存")"
        } else { statusLabel.text = "未能读取。可选择其他编码、系统预览或共享原文件。" }
    }

    private func load(forced: TextFileEncoding? = nil) {
        guard !saving, !closed else { return }
        loading = true
        let generation = UUID()
        loadGeneration = generation
        updateControls()
        let url = fileURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try TextFileIO.load(url, forced: forced) }
            DispatchQueue.main.async {
                guard let self = self, !self.closed, self.loadGeneration == generation else { return }
                self.loading = false
                switch result {
                case .success(let snapshot):
                    self.snapshot = snapshot
                    self.textView.text = snapshot.text
                    self.textView.undoManager?.removeAllActions()
                    self.dirtyHint = false
                case .failure(let error):
                    // Keep the previous buffer if a user-requested reinterpretation fails.
                    PreviewUI.error(error, title: "读取文本失败", from: self)
                }
                self.updateControls()
            }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        dirtyHint = true
        updateControls()
    }
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let count = (textView.text as NSString).length - range.length + (text as NSString).length
        guard count <= TextFileIO.maximumBytes else {
            PreviewUI.error(FilePreviewError("文本过长。编辑内容最多为 4 Mi 个 UTF-16 代码单元，保存时还须满足编码后不超过 4 MiB。"), title: "无法插入文本", from: self)
            return false
        }
        return true
    }

    @objc private func saveTapped() { save(after: .stay) }

    private func save(after: AfterSave, convertToUTF8: Bool = false) {
        guard !loading, !saving, !closed, let baseline = snapshot else { return }
        guard baseline.writable else {
            PreviewUI.error(FilePreviewError("此位置为只读，不能保存。请复制文本到可写位置。"), title: "保存失败", from: self)
            return
        }
        if !hasUnsavedChanges, !convertToUTF8 { complete(after); return }
        let text = textView.text ?? ""
        let encoding: TextFileEncoding = convertToUTF8 ? .utf8(bom: false) : baseline.encoding
        let url = fileURL
        saving = true
        view.endEditing(true)
        updateControls()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: SaveResult
            if let data = TextFileIO.encoded(text, as: encoding) {
                do {
                    try TextFileIO.save(data, to: url, baseline: baseline.data)
                    result = .saved(data)
                } catch { result = .failed(error) }
            } else { result = .needsUTF8 }
            DispatchQueue.main.async {
                guard let self = self, !self.closed else { return }
                self.saving = false
                switch result {
                case .saved(let data):
                    self.snapshot = TextFileSnapshot(data: data, text: text, encoding: encoding, writable: true)
                    self.dirtyHint = false
                    self.updateControls()
                    self.complete(after)
                case .failed(let error):
                    self.updateControls()
                    PreviewUI.error(error, title: "保存失败，编辑内容仍保留", from: self)
                case .needsUTF8:
                    self.updateControls()
                    self.offerUTF8Conversion(original: baseline.encoding, after: after)
                }
            }
        }
    }

    private func offerUTF8Conversion(original: TextFileEncoding, after: AfterSave) {
        let alert = UIAlertController(title: "需要转换编码", message: "当前内容含有无法以 \(original.name) 无损表示的字符。继续将转换为 UTF-8（无 BOM）；取消则不修改原文件。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "转为 UTF-8 并保存", style: .default) { [weak self, weak alert] _ in
            PreviewUI.after(alert) { self?.save(after: after, convertToUTF8: true) }
        })
        present(alert, animated: true)
    }
    private func complete(_ action: AfterSave) {
        switch action {
        case .stay: updateControls()
        case .close: closeWithoutSaving()
        case .share: PreviewUI.share(fileURL, from: self, anchor: shareButton)
        }
    }

    @objc private func requestClose() {
        guard !saving else { return }
        view.endEditing(true)
        guard hasUnsavedChanges else { closeWithoutSaving(); return }
        let alert = UIAlertController(title: "保存更改？", message: "“\(fileURL.lastPathComponent)”有未保存的内容。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "继续编辑", style: .cancel))
        alert.addAction(UIAlertAction(title: "不保存", style: .destructive) { [weak self, weak alert] _ in
            PreviewUI.after(alert) { self?.closeWithoutSaving() }
        })
        alert.addAction(UIAlertAction(title: "保存并关闭", style: .default) { [weak self, weak alert] _ in
            PreviewUI.after(alert) { self?.save(after: .close) }
        })
        present(alert, animated: true)
    }
    private func closeWithoutSaving() {
        closed = true
        loadGeneration = UUID()
        navigationController?.isModalInPresentation = false
        isModalInPresentation = false
        dismiss(animated: true)
    }
    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !saving && !hasUnsavedChanges
    }
    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        guard !saving, presentedViewController == nil else { return }
        requestClose()
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        closed = true
        loadGeneration = UUID()
    }

    @objc private func shareTapped() {
        guard !saving, !loading else { return }
        view.endEditing(true)
        guard hasUnsavedChanges else { PreviewUI.share(fileURL, from: self, anchor: shareButton); return }
        let alert = UIAlertController(title: "共享哪个版本？", message: "磁盘文件尚未包含当前编辑。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "共享磁盘原文件", style: .default) { [weak self, weak alert] _ in
            PreviewUI.after(alert) {
                if let self = self { PreviewUI.share(self.fileURL, from: self, anchor: self.shareButton) }
            }
        })
        alert.addAction(UIAlertAction(title: "保存后共享", style: .default) { [weak self, weak alert] _ in
            PreviewUI.after(alert) { self?.save(after: .share) }
        })
        present(alert, animated: true)
    }

    @objc private func chooseEncoding() {
        guard !saving, !loading else { return }
        view.endEditing(true)
        let alert = UIAlertController(title: "重新读取编码", message: "无 BOM 编码有时无法唯一判断。手动选择会重新读取磁盘文件，不会转换编码。\(hasUnsavedChanges ? "当前未保存的编辑将被丢弃。" : "")", preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "自动检测", style: .default) { [weak self, weak alert] _ in
            PreviewUI.after(alert) { self?.load() }
        })
        let encodings: [TextFileEncoding] = [.utf8(bom: false), .utf16LE(bom: false), .utf16BE(bom: false), .gb18030]
        for encoding in encodings {
            alert.addAction(UIAlertAction(title: encoding.name, style: .default) { [weak self, weak alert] _ in
                PreviewUI.after(alert) { self?.load(forced: encoding) }
            })
        }
        alert.addAction(UIAlertAction(title: "系统预览（不保存）", style: .default) { [weak self, weak alert] _ in
            PreviewUI.after(alert) {
                if let self = self { PreviewCoordinator.presentQuickLook(self.fileURL, from: self) }
            }
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController { popover.barButtonItem = encodingButton }
        present(alert, animated: true)
    }
}
