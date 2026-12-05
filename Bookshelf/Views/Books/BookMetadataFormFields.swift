import AppKit
import SwiftUI

struct BookMetadataFormFields: View {
  @Environment(\.libraryDisplay) private var display
  @FocusState private var editingPublicationDate: Bool
  @Binding var draft: BookMetadataFormDraft
  var additionalFields: Set<BookField> = []

  var body: some View {
    VStack(alignment: .leading, spacing: display.fieldSpacing) {
      metadataRow(BookField.bookType.label) {
        BookTypePicker(selection: Binding(get: { draft.bookType }, set: { type in
          NSApp.keyWindow?.makeFirstResponder(nil)
          draft.selectBookType(type)
        }))
      }
      ForEach(BookMetadataLayout.informationFields) { field in
        if BookMetadataLayout.allows(field, type: draft.bookType) || additionalFields.contains(field) {
          input(for: field)
        }
      }
    }
    .font(display.font)
    .textFieldStyle(.plain)
  }

  @ViewBuilder private func input(for field: BookField) -> some View {
    switch field {
    case .title: metadataTextField(field.label, text: $draft.title)
    case .subtitle: metadataTextField(field.label, text: $draft.subtitle)
    case .originalTitle: metadataTextField(field.label, text: $draft.originalTitle)
    case .originalLanguage: metadataTextField(field.label, text: $draft.originalLanguageCode)
    case .authors: DraftContributorListField(draft: $draft.authors, field: field)
    case .translators: DraftContributorListField(draft: $draft.translators, field: field)
    case .publisher: metadataRow(field.label) { DraftPublisherMetadataField(value: $draft.publisher) }
    case .publicationDate:
      metadataRow(field.label) {
        TextField("", text: $draft.publicationDate)
          .accessibilityLabel(field.label)
          .focused($editingPublicationDate)
          .onSubmit(normalizePublicationDate)
          .onChange(of: editingPublicationDate) { _, focused in
            if !focused { normalizePublicationDate() }
          }
      }
    case .isbn: metadataTextField(field.label, text: $draft.isbn)
    case .edition: metadataTextField(field.label, text: $draft.edition)
    case .pageCount: metadataTextField(field.label, text: $draft.pageCount)
    case .language: metadataTextField(field.label, text: $draft.languageCode)
    case .bookType, .description: EmptyView()
    }
  }

  private func normalizePublicationDate() {
    draft.publicationDate = PublicationDate.yearMonth(draft.publicationDate) ?? ""
  }

  private func metadataRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(title)
        .foregroundStyle(.secondary)
        .frame(width: display.metadataLabelWidth, alignment: .trailing)
      content()
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .topLeading)
    }
  }

  private func metadataTextField(_ title: String, text: Binding<String>) -> some View {
    metadataRow(title) {
      TextField("", text: text).accessibilityLabel(title)
    }
  }
}
