import UIKit

/// The extension only stages a local copy. Account selection and transcription belong to Runner.
final class ShareViewController: UIViewController {
  private let progress = UIActivityIndicatorView(style: .medium)
  private let message = UILabel()
  private let done = UIButton(type: .system)
  private let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true

  override func viewDidLoad() {
    super.viewDidLoad()
    preferredContentSize = CGSize(width: 360, height: 264)
    view.backgroundColor = .systemBackground
    let title = UILabel()
    title.font = .preferredFont(forTextStyle: .headline)
    title.text = "MeetingSummary"
    title.adjustsFontForContentSizeCategory = true
    message.textAlignment = .center
    message.numberOfLines = 0
    message.font = .preferredFont(forTextStyle: .body)
    message.adjustsFontForContentSizeCategory = true
    message.text = chinese ? "正在保存副本…" : "Saving a copy…"
    done.configuration = .filled()
    done.setTitle(chinese ? "完成" : "Done", for: .normal)
    done.isHidden = true
    done.addTarget(self, action: #selector(close), for: .touchUpInside)
    progress.startAnimating()

    let stack = UIStackView(arrangedSubviews: [title, progress, message, done])
    stack.axis = .vertical
    stack.spacing = 16
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor, constant: -12),
      stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
    ])

    guard let items = extensionContext?.inputItems as? [NSExtensionItem], items.count == 1,
          let providers = items.first?.attachments, providers.count == 1,
          let provider = providers.first, let inbox = try? AudioInbox.shared()
    else { finish(success: false); return }
    inbox.stage(provider) { [weak self] success in
      DispatchQueue.main.async { self?.finish(success: success) }
    }
  }

  private func finish(success: Bool) {
    progress.stopAnimating()
    if success {
      message.text = chinese
        ? "已保存到本机。打开 MeetingSummary，在「未归档」中选择「收到的文件」以完成导入。"
        : "Saved on this device. Open MeetingSummary and choose Shared files in Unfiled to finish importing."
    } else {
      message.text = chinese
        ? "无法保存副本。请在 MeetingSummary 中使用「导入音频文件」。"
        : "Could not save a copy. Use Import audio file in MeetingSummary."
    }
    done.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message.text)
  }

  @objc private func close() {
    extensionContext?.completeRequest(returningItems: nil)
  }
}
