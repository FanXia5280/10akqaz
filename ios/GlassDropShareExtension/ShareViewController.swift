import UIKit

/// Foreground sharing uses the same pinned LAN protocol and durable queue as the app.
/// Closing this window preserves unfinished files; only Windows confirmation means success.
@MainActor
final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()
    private let targetLabel = UILabel()
    private let detailsView = UITextView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let actionButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private var started = false
    private var importing = true
    private var hostActive = true
    private var visible = false
    private var completionRequested = false
    private var pauseRequested = false
    private var operation: Task<Void, Never>?
    private var attempt = UUID()
    private var files: [AppGroupInbox.PendingFile] = []
    private var snapshots: [UUID: SharedUpload.Snapshot] = [:]
    private var results: [UUID: SharedUpload.Result] = [:]
    private var importErrors: [String] = []
    private var notice = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 420, height: 560)
        isModalInPresentation = true
        spinner.hidesWhenStopped = true
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidEnterBackground),
            name: .NSExtensionHostDidEnterBackground, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidBecomeActive),
            name: .NSExtensionHostDidBecomeActive, object: nil)

        let titleLabel = UILabel()
        titleLabel.text = "发送到 Windows"
        titleLabel.font = .preferredFont(forTextStyle: .title1)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        targetLabel.font = .preferredFont(forTextStyle: .subheadline)
        targetLabel.adjustsFontForContentSizeCategory = true
        targetLabel.textColor = .secondaryLabel
        targetLabel.numberOfLines = 0
        targetLabel.text = "GlassDrop · 局域网加密传输"
        detailsView.font = .preferredFont(forTextStyle: .body)
        detailsView.adjustsFontForContentSizeCategory = true
        detailsView.isEditable = false
        detailsView.backgroundColor = .clear
        detailsView.textContainerInset = .zero
        progressView.accessibilityLabel = "本次分享传输进度"

        var action = UIButton.Configuration.prominentGlass()
        action.cornerStyle = .capsule
        action.title = "暂停"
        actionButton.configuration = action
        actionButton.addTarget(self, action: #selector(performAction), for: .touchUpInside)
        var done = UIButton.Configuration.glass()
        done.cornerStyle = .capsule
        done.title = "稍后继续"
        doneButton.configuration = done
        doneButton.addTarget(self, action: #selector(complete), for: .touchUpInside)

        // Vertical actions retain comfortable touch targets at large Dynamic Type sizes.
        let stack = UIStackView(arrangedSubviews: [titleLabel, targetLabel, statusLabel,
            spinner, progressView, detailsView, actionButton, doneButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            detailsView.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            doneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        guard !started, let context = extensionContext else { return }
        started = true
        let providers = context.inputItems.compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
        let attachments = providers.prefix(ShareInboxWriter.maximumFiles).map { ShareAttachment(provider: $0) }
        let omitted = max(0, providers.count - attachments.count)
        operation = Task { [weak self] in
            // Provider callbacks must finish their coordinated copy before returning.
            let report = await Task.detached(priority: .userInitiated) {
                await ShareInboxWriter.receive(attachments, omitted: omitted)
            }.value
            guard let self else { return }
            self.files = report.files
            self.importErrors = report.errors
            self.importing = false
            self.operation = nil
            guard !self.completionRequested else { return }
            if self.hostActive && self.visible { self.beginSending() }
            else { self.render() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        if !importing { operation?.cancel() }
    }

    @objc private func hostDidEnterBackground() {
        hostActive = false
        if !importing { operation?.cancel() }
    }

    @objc private func hostDidBecomeActive() {
        hostActive = true
        render()
    }

    private func beginSending() {
        guard operation == nil, !completionRequested, hostActive, visible else { return }
        guard files.contains(where: { results[$0.id] == nil }) else { render(); return }
        let computer: PairedComputer
        do {
            guard let saved = try SecureStore.loadForSharing() else { throw SecureStore.SharingError.notPublished }
            computer = saved
        } catch {
            notice = error.localizedDescription
            render()
            return
        }
        targetLabel.text = "\(computer.name) · \(computer.host):\(computer.port)"
        notice = ""
        pauseRequested = false
        let generation = UUID()
        attempt = generation
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                self.operation = nil
                self.pauseRequested = false
                self.render()
                UIAccessibility.post(notification: .announcement, argument: self.statusLabel.text)
            }
            for file in self.files where self.results[file.id] == nil {
                if Task.isCancelled { break }
                do {
                    let result = try await SharedUpload.send(file, computer: computer) { [weak self] snapshot in
                        Task { @MainActor [weak self] in
                            guard let self, self.attempt == generation, !self.completionRequested else { return }
                            self.snapshots[file.id] = snapshot
                            self.render()
                        }
                    }
                    if result.completed {
                        self.results[file.id] = result
                    } else {
                        self.snapshots[file.id] = SharedUpload.Snapshot(phase: .cancelled, bytes: 0,
                            remoteID: result.remoteID, message: result.message)
                    }
                } catch {
                    self.snapshots[file.id] = SharedUpload.Snapshot(
                        phase: Task.isCancelled ? .paused : .failed,
                        bytes: self.snapshots[file.id]?.bytes ?? 0,
                        remoteID: self.snapshots[file.id]?.remoteID,
                        message: friendlyError(error))
                }
                self.render()
                if Task.isCancelled { break }
            }
        }
        render()
    }

    @objc private func performAction() {
        guard !importing, !completionRequested else { return }
        if let operation {
            pauseRequested = true
            operation.cancel()
            render()
        } else {
            beginSending()
        }
    }

    @objc private func complete() {
        guard !importing, !completionRequested, let context = extensionContext else { return }
        completionRequested = true
        let writer = operation
        writer?.cancel()
        actionButton.isEnabled = false
        doneButton.isEnabled = false
        statusLabel.text = writer == nil ? "正在关闭…" : "正在暂停并保留进度…"
        Task {
            await writer?.value
            // Never return to the host until the writer releases its cross-process lock.
            context.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }

    private func render() {
        guard !completionRequested else { return }
        if importing {
            statusLabel.text = "正在准备文件…"
            detailsView.text = "每次最多 10 个文件，单个最大 4 GiB，合计最大 8 GiB。\n正在保存分享副本，请保持窗口打开。"
            spinner.startAnimating()
            actionButton.isHidden = true
            doneButton.isEnabled = false
            progressView.isHidden = true
            return
        }
        let completed = results.count
        let allCompleted = !files.isEmpty && completed == files.count
        let running = operation != nil
        if running {
            statusLabel.text = pauseRequested ? "正在暂停…" : "正在发送 · \(completed)/\(files.count) 已收到"
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
            if allCompleted { statusLabel.text = "Windows 已收到 \(completed) 个文件" }
            else if files.isEmpty { statusLabel.text = "未能加入文件" }
            else { statusLabel.text = completed > 0 ? "\(completed)/\(files.count) 已收到，其余尚未完成" : "尚未发送完成" }
        }
        actionButton.isHidden = files.isEmpty || allCompleted
        actionButton.isEnabled = !pauseRequested
        actionButton.configuration?.title = running ? "暂停" : "重试发送"
        doneButton.isEnabled = true
        doneButton.configuration?.title = allCompleted || files.isEmpty ? "完成" : "稍后继续"
        let total = files.reduce(UInt64(0)) { $0 + $1.size }
        let bytes = files.reduce(UInt64(0)) { sum, file in
            sum + (results[file.id] != nil ? file.size : min(file.size, snapshots[file.id]?.bytes ?? 0))
        }
        let fraction = total > 0 ? Double(bytes) / Double(total) : (allCompleted ? 1.0 : 0.0)
        progressView.isHidden = files.isEmpty
        progressView.setProgress(Float(fraction), animated: true)
        progressView.accessibilityValue = "\(Int(fraction * 100))%"
        var lines: [String] = []
        for file in files {
            if let result = results[file.id] {
                lines.append("✓ \(file.name)\n\(result.message)")
            } else if let state = snapshots[file.id] {
                let amount = "\(sizeText(min(file.size, state.bytes))) / \(sizeText(file.size))"
                lines.append("\(file.name)\n\(state.phase.title) · \(amount)\n\(state.message)")
            } else {
                lines.append("\(file.name)\n等待发送 · \(sizeText(file.size))")
            }
        }
        if !notice.isEmpty { lines.insert(notice, at: 0) }
        lines.append(contentsOf: importErrors)
        if !allCompleted && !files.isEmpty {
            lines.append("请保持此窗口打开，直到显示「Windows 已收到」。锁屏或离开后可能暂停；文件副本会保留，可在此重试或稍后打开 GlassDrop 继续。")
        }
        detailsView.text = lines.joined(separator: "\n\n")
    }
}
