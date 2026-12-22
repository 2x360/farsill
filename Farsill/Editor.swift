import Photos
import SwiftUI

private enum Panel: String, CaseIterable {
    case looks = "Looks"
    case adjust = "Adjust"
    case effects = "Effects"
    case frames = "Frames"
}
private struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
private struct Activity: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct Editor: View {
    let draft: Draft
    let close: (Draft?) -> Void
    @State private var history: History<Recipe>
    @State private var current: Recipe
    @State private var panel = Panel.looks
    @State private var adjust = Adjustment.exposure
    @State private var effect = Adjustment.grain
    @State private var comparing = false
    @State private var rendered: CGImage?
    @State private var original: CGImage?
    @State private var thumbs = [Look: CGImage]()
    @State private var deleting = false
    @State private var busy = false
    @State private var error = ""
    @State private var shareItem: ShareItem?
    @State private var sharedURL: URL?
    @State private var saved: Recipe?
    @State private var fallback = false
    @State private var exported: Data?
    @State private var exportedRecipe: Recipe?

    init(draft: Draft, close: @escaping (Draft?) -> Void) {
        self.draft = draft
        self.close = close
        _history = State(initialValue: draft.edits)
        _current = State(initialValue: draft.edits.value)
    }
    private func change(_ recipe: Recipe) {
        history.set(recipe)
        current = recipe
    }
    private var slider: Binding<Double> {
        let key = panel == .effects ? effect : adjust
        return Binding(
            get: { panel == .looks ? current.strength : current[key] },
            set: { v in
                if panel == .looks { current.strength = v } else { current[key] = v }
            })
    }
    private func done() {
        var copy = draft
        history.set(current)
        copy.unsaved = saved != current && (draft.unsaved || draft.edits.value != current)
        copy.edits = history
        copy.latest = rendered ?? draft.preview
        close(copy)
    }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button(action: done) {
                    Label("Camera", systemImage: "chevron.left").font(.subheadline.weight(.medium))
                }
                Spacer()
                Button {
                    history.undo()
                    current = history.value
                } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 40, height: 44)
                }
                .disabled(!history.canUndo).accessibilityLabel("Undo")
                Button {
                    history.redo()
                    current = history.value
                } label: {
                    Image(systemName: "arrow.uturn.forward").frame(width: 40, height: 44)
                }
                .disabled(!history.canRedo).accessibilityLabel("Redo")
                Spacer()
                Button {
                    output(share: true)
                } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                }.accessibilityLabel("Share")
            }.padding(.horizontal, 12)
            GeometryReader { geo in
                let image = comparing ? original ?? draft.preview : rendered ?? draft.latest
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { _ in comparing = true }.onEnded { _ in
                            comparing = false
                        }
                    )
                    .overlay(alignment: .top) {
                        if comparing {
                            Text("Original").font(.caption.bold()).padding(8).background(
                                .black.opacity(0.8), in: Capsule()
                            ).padding()
                        }
                    }
                    .accessibilityLabel("Photo preview. Touch and hold for original.")
            }.padding(.horizontal, 8)
            Picker("Tools", selection: $panel) {
                ForEach(Panel.allCases, id: \.self) { p in Text(p.rawValue).tag(p) }
            }.pickerStyle(.segmented).padding(.horizontal, 18)
            VStack(spacing: 8) {
                options
                controls.frame(height: 40)
            }.frame(height: 128)
            HStack {
                Button {
                    deleting = true
                } label: {
                    Image(systemName: "trash").frame(width: 46, height: 44).background(
                        .white.opacity(0.1), in: Circle())
                }.accessibilityLabel("Delete draft")
                Spacer()
                if busy {
                    ProgressView()
                } else if saved == current {
                    Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(green)
                }
                Spacer()
                Button {
                    if saved == current { done() } else { output(share: false) }
                } label: {
                    Label(saved == current ? "Done" : "Save", systemImage: "checkmark").fontWeight(.semibold)
                        .padding(.horizontal, 24).frame(height: 46).background(gold, in: Capsule())
                        .foregroundStyle(.black)
                }
            }.padding(.horizontal, 22).padding(.bottom, 6)
        }
        .tint(gold).buttonStyle(.plain)
        .disabled(busy)
        .task(id: current) {
            let recipe = current
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            let photo = draft
            let result = await Task.detached(priority: .userInitiated) { Darkroom.preview(photo, recipe) }.value
            if !Task.isCancelled && current == recipe {
                if let result {
                    rendered = result
                } else {
                    error = "Preview unavailable. Undo the last change or try again."
                }
            }
        }
        .task {
            let photo = draft
            original = await Task.detached { Darkroom.preview(photo, Recipe()) }.value
            for look in Look.allCases {
                if Task.isCancelled { return }
                thumbs[look] = await Task.detached { Darkroom.preview(photo, Recipe(look: look), thumbnail: true) }
                    .value
            }
        }
        .confirmationDialog("Discard this draft?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete draft", role: .destructive) { close(nil) }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("Copies already saved to Photos won’t change.")
        }
        .alert(
            "Photo still in editor", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })
        ) {
            if fallback {
                Button("Share JPEG") { output(share: true) }
                Button("Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(error)
        }
        .sheet(
            item: $shareItem,
            onDismiss: {
                if let url = sharedURL { try? FileManager.default.removeItem(at: url) }
                sharedURL = nil
            }
        ) { Activity(url: $0.url) }
    }
    @ViewBuilder private var options: some View {
        switch panel {
        case .looks:
            HStack(spacing: 8) {
                ForEach(Look.allCases, id: \.self) { look in
                    Button {
                        var recipe = current
                        recipe.look = look
                        recipe.strength = 1
                        change(recipe)
                    } label: {
                        VStack(spacing: 5) {
                            Image(decorative: thumbs[look] ?? draft.preview, scale: 1).resizable().scaledToFill()
                                .frame(width: 53, height: 57).clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8).stroke(
                                        current.look == look ? gold : .clear, lineWidth: 2))
                            Text(look.rawValue).font(.caption2.weight(.medium))
                        }.foregroundStyle(current.look == look ? gold : .secondaryLabel)
                    }
                }
            }
        case .frames:
            HStack(spacing: 20) {
                ForEach(Border.allCases, id: \.self) { frame in
                    Button {
                        var recipe = current
                        recipe.frame = frame
                        change(recipe)
                    } label: {
                        VStack {
                            Image(decorative: thumbs[current.look] ?? draft.preview, scale: 1).resizable()
                                .frame(width: 34, height: 44).padding(frame == .none ? 0 : 3)
                                .padding(.bottom, frame == .print ? 5 : 0)
                                .background(frame == .black ? Color.black : .white)
                                .overlay(Rectangle().stroke(.gray, lineWidth: 0.5)).frame(height: 56)
                            Text(frame.rawValue).font(.caption)
                        }.foregroundStyle(frame == current.frame ? gold : .secondaryLabel)
                    }
                }
            }
        case .adjust, .effects:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(
                        Adjustment.allCases.filter { ($0.range.lowerBound == 0) == (panel == .effects) },
                        id: \.self
                    ) { key in
                        let active = key == (panel == .effects ? effect : adjust)
                        Button {
                            if panel == .effects { effect = key } else { adjust = key }
                        } label: {
                            VStack(spacing: 5) {
                                Text("\(Int((current[key]*100).rounded()))").font(.headline.monospacedDigit())
                                Text(key.rawValue.capitalized).font(.caption)
                            }.frame(width: 83, height: 64)
                                .background(
                                    active ? gold.opacity(0.15) : .white.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 14)
                                )
                                .foregroundStyle(active ? gold : .white)
                        }
                    }
                }.padding(.horizontal, 18)
            }.defaultScrollAnchor(.center, for: .alignment).id(panel)
        }
    }
    @ViewBuilder private var controls: some View {
        if panel == .frames {
            Text(draft.imprint.details.isEmpty ? "Print adds available camera settings" : draft.imprint.details)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        } else if panel == .looks && current.look == .original {
            Text("Hold photo to compare with original").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack {
                Button {
                    slider.wrappedValue = panel == .looks ? 1 : 0
                    history.set(current)
                } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 32, height: 40)
                }.accessibilityLabel("Reset value")
                Slider(
                    value: slider, in: panel == .adjust ? -1...1 : 0...1, step: 0.01,
                    onEditingChanged: { moving in
                        if !moving { history.set(current) }
                    }
                ).accessibilityLabel(panel == .looks ? "Strength" : (panel == .effects ? effect : adjust).rawValue)
                Text("\(Int((slider.wrappedValue*100).rounded()))").font(.subheadline.monospacedDigit()).frame(
                    width: 40)
            }.padding(.horizontal, 20)
        }
    }
    private func output(share: Bool) {
        busy = true
        fallback = false
        history.set(current)
        let recipe = current
        let photo = draft
        Task {
            defer { busy = false }
            do {
                let data: Data
                if let exported, recipe == exportedRecipe {
                    data = exported
                } else {
                    data = try await Task.detached(priority: .userInitiated) { try Darkroom.export(photo, recipe) }
                        .value
                    exported = data
                    exportedRecipe = recipe
                }
                if share {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
                        "Farsill-\(UUID().uuidString).jpg")
                    try data.write(to: url, options: .atomic)
                    sharedURL = url
                    shareItem = ShareItem(url: url)
                    return
                }
                fallback = true
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    error = "Photos access is off. Share a full-size copy or enable Add Photos Only in Settings."
                    return
                }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
                saved = recipe
                fallback = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { self.error = "Couldn’t save this copy. Your edits are intact. Try again or use Share." }
        }
    }
}
extension Color {
    static let secondaryLabel = Color(white: 0.72)
}
