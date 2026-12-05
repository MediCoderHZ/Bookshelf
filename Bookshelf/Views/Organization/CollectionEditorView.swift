import AppKit
import SwiftUI

enum InlineFolderRenameTarget {
  case folder(ManualCollectionRecord)
  case smart(SmartCollectionArchive)

  var item: CollectionOrderingItem {
    switch self {
    case .folder(let record): CollectionOrderingItem(record)
    case .smart(let record): CollectionOrderingItem(record)
    }
  }
}

/// A fresh editing-session ID rejects delayed callbacks from a previous editor.
/// The displayed row keeps the existing folder ID, hierarchy and position.
struct InlineFolderDraft: Identifiable {
  let id = UUID()
  let parentID: UUID?
  let sortOrder: Int
  let existing: InlineFolderRenameTarget?
  var name: String
  var errorMessage: String?

  init(parentID: UUID?, items: [CollectionOrderingItem]) {
    self.parentID = parentID; existing = nil
    sortOrder = CollectionOrdering.nextOrder(in: items, parentID: parentID)
    let names = Set(items.map { MetadataNormalizer.normalizedName($0.name) })
    var candidate = L10n.tr("新建文件夹"), suffix = 2
    while names.contains(MetadataNormalizer.normalizedName(candidate)) {
      candidate = L10n.tr("新建文件夹 \(suffix)"); suffix += 1
    }
    name = candidate
  }
  init(renaming existing: InlineFolderRenameTarget) {
    self.existing = existing
    let item = existing.item
    parentID = item.parentID; sortOrder = item.sortOrder; name = item.name
  }
  var item: CollectionOrderingItem {
    existing?.item ?? CollectionOrderingItem(id: id, name: name, parentID: parentID,
      sortOrder: sortOrder, updatedAt: .distantPast)
  }
  var isNew: Bool { existing == nil }
  var accessibilityLabel: String { isNew ? L10n.tr("新建文件夹名称") : L10n.tr("重命名文件夹") }
}

struct InlineFolderEditorRow: View {
  @Environment(\.libraryDisplay) private var display
  let draft: InlineFolderDraft
  let onName: (String) -> Void
  let onCommit: (Bool) -> Bool
  let onCancel: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      LibraryIcon(systemName: draft.item.isSmart ? "folder.badge.gearshape" : "folder")
        .foregroundStyle(.secondary)
        .frame(width: display.iconSlotSize, height: display.iconSlotSize)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        InlineFolderNameField(text: Binding(get: { draft.name }, set: { onName($0) }), fontSize: display.fontSize,
          accessibilityLabel: draft.accessibilityLabel, onCommit: onCommit, onCancel: onCancel)
          .frame(height: max(22, display.fontSize + 7))
        if let error = draft.errorMessage {
          Text(error).font(display.caption).foregroundStyle(.red)
            .lineLimit(nil).fixedSize(horizontal: false, vertical: true).help(error)
        }
      }
    }.frame(minHeight: display.sidebarRowHeight - 2 * display.rowPadding)
  }
}

/// AppKit editing keeps Chinese composition intact and selects the proposed name
/// only once, after the row is attached to the native outline's window.
private struct InlineFolderNameField: NSViewRepresentable {
  @Environment(\.locale) private var locale
  @Binding var text: String
  let fontSize: CGFloat
  let accessibilityLabel: String
  let onCommit: (Bool) -> Bool
  let onCancel: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> MetadataTextField {
    let field = MetadataTextField(string: text)
    field.isBordered = true; field.isBezeled = true; field.bezelStyle = .roundedBezel
    field.drawsBackground = true; field.backgroundColor = .textBackgroundColor
    field.usesSingleLineMode = true; field.cell?.isScrollable = true
    field.font = .systemFont(ofSize: fontSize)
    field.setAccessibilityLabel(accessibilityLabel)
    field.delegate = context.coordinator
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.requestEditingFocus { [weak field] in field?.currentEditor()?.selectAll(nil) }
    return field
  }
  func updateNSView(_ field: MetadataTextField, context: Context) {
    let _ = locale
    field.setAccessibilityLabel(accessibilityLabel)
    context.coordinator.parent = self
    if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
      field.stringValue = text
    }
    field.font = .systemFont(ofSize: fontSize)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: MetadataTextField, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 160, height: max(22, fontSize + 7))
  }

  @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: InlineFolderNameField
    private var finished = false
    init(_ parent: InlineFolderNameField) { self.parent = parent }
    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
    }
    func controlTextDidEndEditing(_ notification: Notification) {
      guard !finished, let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
      DispatchQueue.main.async { [weak self, weak field] in
        guard let self, !self.finished, field?.window != nil, field?.currentEditor() == nil else { return }
        self.finished = self.parent.onCommit(false)
      }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.insertNewline(_:)):
        finished = parent.onCommit(true)
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        finished = true; parent.onCancel()
        return true
      default: return false
      }
    }
  }
}
