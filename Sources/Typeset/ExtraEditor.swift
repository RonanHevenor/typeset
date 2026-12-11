import SwiftUI
import AppKit

/// An ad, standalone image or graphic: what it is, how wide it runs, and its caption if it has one.
struct ExtraEditor: View {
    @Environment(IssueStore.self) private var store
    @Binding var extra: Extra

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                kindChip
                TextField("Title", text: $extra.title, prompt: Text(extra.kind == .ad ? "Advertiser" : "Title"))
                    .textFieldStyle(.plain)
                    .font(Theme.headline(32))
                preview
                sizing
                if extra.kind != .ad {
                    VStack(alignment: .leading, spacing: 8) {
                        MarkupField(markup: $extra.caption, placeholder: "Caption", font: HouseStyle.font("MinionPro-Bold", 15))
                        MarkupField(markup: $extra.credit, placeholder: "Credit", font: HouseStyle.font("MyriadPro-It", 14), color: .secondaryLabelColor)
                    }
                }
                HStack {
                    Button("Replace File…") { replaceFile() }
                    Spacer()
                    Button("Delete", role: .destructive) { store.removeExtra(extra.id) }
                }
                .controlSize(.small)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.horizontal, 56)
            .padding(.top, 40)
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity)
        }
        .background(PaperBackground())
        .onChange(of: extra) { store.scheduleSave() }
    }

    private var kindChip: some View {
        Menu {
            ForEach(Extra.Kind.allCases) { k in
                Button { extra.kind = k } label: { Label(k.rawValue, systemImage: k.symbol) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: extra.kind.symbol)
                Text(extra.kind.rawValue.uppercased())
                    .tracking(1.5)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(Theme.rainbow)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(Theme.rainbow.opacity(0.12)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Group {
            if let img = store.composer.image(extra.path) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ContentUnavailableView("File Missing", systemImage: "questionmark.square.dashed", description: Text(extra.path))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: 420)
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
    }

    private var sizing: some View {
        let g = store.grid
        let size = store.extraSize(extra)
        let aspect = store.composer.aspect(path: extra.path)
        let named = extra.width == nil ? nil : AdSize.named(size, aspect: aspect)
        let fromFile = IssueStore.imageURL(for: extra.path).flatMap { AdSize.auto(for: $0) }
        return HStack(spacing: 14) {
            Menu {
                ForEach(AdSize.allCases) { s in
                    Toggle(s.title, isOn: Binding(get: { named == s }, set: { _ in
                        let t = s.size(aspect: aspect); extra.width = t.width; extra.height = t.height
                    }))
                }
                Divider()
                Button("Size of the File") { store.sizeFromFile(&extra) }
                    .disabled(fromFile == nil)
                Divider()
                ForEach(1...max(1, g.columns), id: \.self) { n in
                    Toggle(n == 1 ? "1 Column" : "\(n) Columns", isOn: Binding(get: { extra.width == nil && extra.columns == n }, set: { _ in
                        extra.columns = n; extra.width = nil; extra.height = nil
                    }))
                }
            } label: {
                Text(store.sizeName(extra))
            }
            .fixedSize()
            Text(String(format: "%.2f × %.2f in · %.1f in²", size.width / 72, size.height / 72, size.width * size.height / 5184))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func replaceFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        guard panel.runModal() == .OK, let url = panel.url, let path = store.importImage(url) else { return }
        extra.path = path
        if extra.kind == .ad { store.sizeFromFile(&extra) }
    }
}

struct ExtraRow: View {
    @Environment(IssueStore.self) private var store
    let extra: Extra

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let img = store.composer.image(extra.path) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "questionmark.square.dashed").foregroundStyle(.secondary)
                }
            }
            .frame(width: 40, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(extra.title.isEmpty ? "Untitled \(extra.kind.rawValue.lowercased())" : extra.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Image(systemName: extra.kind.symbol).imageScale(.small)
                    Text(extra.kind.rawValue)
                    Text("·")
                    Text(store.sizeName(extra))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}
