import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  private let message = UILabel()
  private let done = UIButton(type: .system)
  private let russian = Locale.preferredLanguages.first?.hasPrefix("ru") == true

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    preferredContentSize = CGSize(width: 360, height: 220)
    message.numberOfLines = 0
    message.textAlignment = .center
    message.text = russian ? "Копирование в Walone…" : "Copying to Walone…"
    done.setTitle(russian ? "Готово" : "Done", for: .normal)
    done.addTarget(self, action: #selector(close), for: .touchUpInside)
    done.isHidden = true
    let stack = UIStackView(arrangedSubviews: [message, done])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
    ])
    Task {
      do {
        try await receive()
        message.text = russian ? "Откройте Walone для импорта музыки." : "Open Walone to import your music."
      } catch {
        message.text = russian
          ? "Не удалось скопировать аудио. Максимум 50 файлов и 2 ГиБ за раз."
          : "Could not copy audio. Share up to 50 files and 2 GiB at a time."
      }
      done.isHidden = false
    }
  }

  @objc private func close() {
    extensionContext?.completeRequest(returningItems: nil)
  }

  private func receive() async throws {
    let fm = FileManager.default
    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let files = items.flatMap { $0.attachments ?? [] }
    guard (1...50).contains(files.count),
          let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.soyjanks.walone")
    else { throw CocoaError(.fileReadUnknown) }
    var inbox = group.appendingPathComponent("Incoming", isDirectory: true)
    try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try inbox.setResourceValues(values)
    let id = UUID().uuidString
    let staging = inbox.appendingPathComponent(".\(id).partial")
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    var remaining = 2_147_483_648
    for (index, provider) in files.enumerated() {
      guard let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) })
        .first(where: { $0.conforms(to: .audio) }) else { throw CocoaError(.fileReadUnknown) }
      let folder = staging.appendingPathComponent(String(index))
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      let suggested = provider.suggestedName
      let limit = remaining
      let size: Int = try await withCheckedThrowingContinuation { continuation in
        // The provider removes its temporary URL when this callback returns.
        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
          do {
            guard let url else { throw CocoaError(.fileReadUnknown) }
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  let bytes = info.fileSize, bytes > 0, bytes <= limit
            else { throw CocoaError(.fileReadTooLarge) }
            var name = (suggested as NSString?)?.lastPathComponent ?? url.lastPathComponent
            if name.isEmpty || name == "." || name == ".." || name.contains("/") { name = "Audio" }
            if (name as NSString).pathExtension.isEmpty {
              let ext = url.pathExtension.isEmpty ? type.preferredFilenameExtension : url.pathExtension
              guard let ext else { throw CocoaError(.fileReadUnknown) }
              name += "." + ext
            }
            try fm.copyItem(at: url, to: folder.appendingPathComponent(name))
            continuation.resume(returning: bytes)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
      remaining -= size
    }
    try fm.moveItem(at: staging, to: inbox.appendingPathComponent(id))
  }
}
