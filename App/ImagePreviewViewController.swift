import UIKit
import ImageIO

private struct ImagePreviewResult {
    let image: CGImage
    let pixelWidth: Int
    let pixelHeight: Int
    let frameCount: Int
}

private enum ImagePreviewIO {
    static func load(_ url: URL) throws -> ImagePreviewResult {
        try FilePreviewAccess.read(url) { coordinatedURL in
            _ = try FilePreviewAccess.readableValues(coordinatedURL)
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(coordinatedURL as CFURL, sourceOptions as CFDictionary),
                  CGImageSourceGetCount(source) > 0,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions as CFDictionary) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
                  width.isFinite, height.isFinite, width > 0, height > 0 else {
                throw FilePreviewError("无法读取图片，文件可能损坏或系统不支持此图片格式。")
            }
            // Refuse pathological metadata before asking ImageIO to decode. Decode a
            // single transformed thumbnail, not UIImage(contentsOfFile:) or all frames.
            guard width <= 100_000, height <= 100_000, width * height <= 80_000_000 else {
                throw FilePreviewError("图片超过 8000 万像素或边长过大。为防止内存不足，已停止解码；可共享给专业图片应用。")
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw FilePreviewError("无法创建安全尺寸的图片预览。")
            }
            guard thumbnail.width <= 2560, thumbnail.height <= 2560,
                  thumbnail.bytesPerRow <= 32 * 1024 * 1024 / max(1, thumbnail.height) else {
                throw FilePreviewError("图片解码结果超出安全内存限制，已停止显示。")
            }
            return ImagePreviewResult(image: thumbnail, pixelWidth: Int(width), pixelHeight: Int(height),
                                      frameCount: CGImageSourceGetCount(source))
        }
    }
}

@MainActor
final class ImagePreviewViewController: UIViewController, UIScrollViewDelegate, UIAdaptivePresentationControllerDelegate {
    private let fileURL: URL
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var imageSize = CGSize.zero
    private var lastViewport = CGSize.zero
    private var closed = false
    private lazy var shareButton = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(shareFile))

    init(url: URL) {
        fileURL = url
        super.init(nibName: nil, bundle: nil)
        title = url.lastPathComponent
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .done, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = shareButton
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.backgroundColor = .secondarySystemBackground
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = fileURL.lastPathComponent
        scrollView.addSubview(imageView)
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(tap)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .caption1)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.text = "正在读取图片…"
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        view.addSubview(statusLabel)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            statusLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -8),
            spinner.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor)
        ])
        spinner.startAnimating()
        let url = fileURL
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try ImagePreviewIO.load(url) }
            DispatchQueue.main.async {
                guard let self = self, !self.closed else { return }
                self.spinner.stopAnimating()
                switch result {
                case .success(let preview):
                    self.imageView.image = UIImage(cgImage: preview.image)
                    self.imageSize = CGSize(width: preview.image.width, height: preview.image.height)
                    let reduced = preview.pixelWidth > 2560 || preview.pixelHeight > 2560
                    self.statusLabel.text = "\(preview.pixelWidth) × \(preview.pixelHeight) · \(reduced ? "已降采样，" : "")双指缩放 / 双击放大\(preview.frameCount > 1 ? " · 仅显示首帧" : "")"
                    self.view.setNeedsLayout()
                    self.view.layoutIfNeeded()
                    self.configureZoom(reset: true)
                case .failure(let error):
                    self.statusLabel.text = "无法显示图片，可共享原文件。"
                    PreviewUI.error(error, title: "图片预览失败", from: self)
                }
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.presentationController?.delegate = self
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if lastViewport != scrollView.bounds.size {
            lastViewport = scrollView.bounds.size
            configureZoom(reset: true)
        } else { centerImage() }
    }

    private func configureZoom(reset: Bool) {
        let viewport = scrollView.bounds.size
        guard imageSize.width > 0, imageSize.height > 0, viewport.width > 0, viewport.height > 0 else { return }
        if reset {
            scrollView.setZoomScale(1, animated: false)
            imageView.frame = CGRect(origin: .zero, size: imageSize)
            scrollView.contentSize = imageSize
        }
        let fit = min(viewport.width / imageSize.width, viewport.height / imageSize.height, 1)
        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = max(4, fit * 4)
        if reset { scrollView.setZoomScale(fit, animated: false) }
        centerImage()
    }
    private func centerImage() {
        guard imageSize != .zero else { return }
        let size = scrollView.bounds.size
        let scaled = imageView.frame.size
        scrollView.contentInset = UIEdgeInsets(top: max(0, (size.height - scaled.height) / 2),
                                               left: max(0, (size.width - scaled.width) / 2),
                                               bottom: max(0, (size.height - scaled.height) / 2),
                                               right: max(0, (size.width - scaled.width) / 2))
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        guard imageSize != .zero else { return }
        if scrollView.zoomScale > scrollView.minimumZoomScale * 1.05 {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
        } else {
            let scale = min(scrollView.maximumZoomScale, max(1, scrollView.minimumZoomScale * 2))
            let point = gesture.location(in: imageView)
            let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                      width: size.width, height: size.height), animated: true)
        }
    }
    @objc private func shareFile() { PreviewUI.share(fileURL, from: self, anchor: shareButton) }
    @objc private func close() {
        closed = true
        dismiss(animated: true)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { closed = true }
}
