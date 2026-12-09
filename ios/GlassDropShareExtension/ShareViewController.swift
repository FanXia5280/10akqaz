import UIKit

/// UIViewController implements NSExtensionRequestHandling; UIKit supplies extensionContext
/// through beginRequest(with:). No storyboard, private API, or host-app URL trampoline is used.
@MainActor
final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()
    private let detailsView = UITextView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let doneButton = UIButton(type: .system)
    private var started = false
    private var finished = false
    private var completionRequested = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 420, height: 400)
        isModalInPresentation = true

        let titleLabel = UILabel()
        titleLabel.text = "GlassDrop"
        titleLabel.font = .preferredFont(forTextStyle: .title1)
        titleLabel.adjustsFontForContentSizeCategory = true
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        statusLabel.text = "正在准备文件…"
        detailsView.font = .preferredFont(forTextStyle: .body)
        detailsView.adjustsFontForContentSizeCategory = true
        detailsView.isEditable = false
        detailsView.backgroundColor = .clear
        detailsView.text = "每次最多 10 个文件，单个最大 4 GiB，合计最大 8 GiB。\n请保持此窗口打开，等待文件复制完成。"
        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        doneButton.isEnabled = false
        doneButton.addTarget(self, action: #selector(complete), for: .touchUpInside)
        spinner.startAnimating()

        let stack = UIStackView(arrangedSubviews: [titleLabel, statusLabel, spinner, detailsView, doneButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let context = extensionContext else { return }
        started = true
        // Each provider is one attachment. Never duplicate its alternate representations.
        let providers = context.inputItems.compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
        let attachments = providers.prefix(ShareInboxWriter.maximumFiles).map { ShareAttachment(provider: $0) }
        let omitted = max(0, providers.count - attachments.count)
        Task { [weak self] in
            let report = await Task.detached(priority: .userInitiated) {
                await ShareInboxWriter.receive(attachments, omitted: omitted)
            }.value
            guard let self else { return }
            self.spinner.stopAnimating()
            self.finished = true
            self.statusLabel.text = report.count > 0 ? "已加入 \(report.count) 个文件" : "未能加入文件"
            var messages = [String]()
            if report.count > 0 {
                messages.append("文件已安全保存。打开 GlassDrop 后会自动进入发送队列；尚未配对时，请先连接 Windows。")
            }
            messages.append(contentsOf: report.errors)
            self.detailsView.text = messages.joined(separator: "\n\n")
            self.doneButton.isEnabled = true
            UIAccessibility.post(notification: .announcement, argument: self.statusLabel.text)
        }
    }

    @objc private func complete() {
        guard finished, !completionRequested, let context = extensionContext else { return }
        completionRequested = true
        doneButton.isEnabled = false
        // Share extensions cannot force-launch their containing app with a supported API.
        // Keep the result visible until acknowledged, then return control to Photos / Files.
        context.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
