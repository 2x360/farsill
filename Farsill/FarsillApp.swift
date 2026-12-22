import SwiftUI

@main struct FarsillApp: App {
    var body: some Scene { WindowGroup { Root().preferredColorScheme(.dark) } }
}

struct Root: View {
    @Environment(\.scenePhase) private var activity
    @State private var finder = Viewfinder()
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if finder.phase == .editing, let draft = finder.draft {
                Editor(draft: draft) { edited in
                    finder.draft = edited
                    finder.closeEditor(edited == nil)
                }.id(draft.id)
            } else {
                CameraScreen(model: finder)
            }
        }
        .statusBarHidden()
        .onChange(of: activity, initial: true) { _, value in
            if value == .active && !finder.visible { finder.open() }
            if value == .background { finder.sleep() }
        }
    }
}

private struct CameraScreen: View {
    let model: Viewfinder
    @AppStorage("grid") private var grid = true
    @AppStorage("aiFraming") private var aiFraming = false
    @AppStorage("level") private var level = true
    @State private var help = false
    @State private var replacing = false
    @State private var magnifiedFrom: CGFloat?
    var body: some View {
        GeometryReader { g in
            let width = min(g.size.width, max(120, (g.size.height - 218) * 0.75))
            VStack(spacing: 0) {
                topBar.frame(height: 48)
                Spacer(minLength: 0)
                ZStack {
                    scene
                    if ![.opening, .unavailable].contains(model.phase) {
                        Guide(model: model, grid: grid, level: level)
                        if model.countdown > 0 {
                            Text("\(model.countdown)").font(.system(size: 82, weight: .light)).shadow(radius: 4)
                        }
                        VStack {
                            Spacer()
                            stops.padding(.bottom, 14)
                        }
                    }
                }
                .frame(width: width, height: width * 4 / 3).clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(drawGesture(CGSize(width: width, height: width * 4 / 3)))
                .simultaneousGesture(
                    MagnifyGesture().onChanged { value in
                        guard model.free else { return }
                        let start = magnifiedFrom ?? model.zoom
                        magnifiedFrom = start
                        model.select((start * value.magnification).bounded(model.range.low, model.range.high))
                    }.onEnded { _ in magnifiedFrom = nil })
                if model.phase != .unavailable {
                    HStack(spacing: 6) {
                        if !model.options.isEmpty && aiFraming {
                            Text(model.source == .ai ? "AI" : "Basic")
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(gold.opacity(0.16), in: Capsule())
                        }
                        Text(model.message)
                    }.font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(
                        0.78
                    )
                    .foregroundStyle(model.selectable || model.phase == .ready ? gold : Color.secondaryLabel)
                    .frame(height: 36).padding(.horizontal, 12)
                }
                actions.frame(height: 44)
                Spacer(minLength: 0)
                bar.frame(height: 86).padding(.bottom, 4)
                Spacer(minLength: 0)
            }.frame(width: g.size.width, height: g.size.height)
        }
        .onChange(of: aiFraming) { _, _ in model.framingModeChanged() }
        .sheet(isPresented: $help) { Help(practice: model.practice) }.tint(gold)
        .confirmationDialog("Replace your last draft?", isPresented: $replacing, titleVisibility: .visible) {
            Button("Take a new photo") { model.shutter() }
            Button("Keep draft", role: .cancel) {}
        } message: {
            Text("Farsill keeps one draft. Save or share it to keep a copy.")
        }
    }
    private var topBar: some View {
        HStack {
            Label("3:4", systemImage: "rectangle.portrait").font(.subheadline.monospacedDigit().weight(.medium))
            Spacer()
            Menu {
                Picker(
                    "Shutter timer",
                    selection: Binding(
                        get: { model.timer },
                        set: {
                            model.cancelTimer()
                            model.timer = $0
                        })
                ) {
                    Text("Off").tag(0)
                    Text("3 seconds").tag(3)
                    Text("10 seconds").tag(10)
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                    if model.timer > 0 { Text("\(model.timer)s").font(.caption.bold()) }
                }.frame(minWidth: 44, minHeight: 44).foregroundStyle(model.timer > 0 ? gold : .white)
            }.accessibilityLabel("Shutter timer")
            Menu {
                Toggle(isOn: $aiFraming) {
                    Label("AI framing", systemImage: "sparkles")
                }
                Toggle("Thirds grid", isOn: $grid)
                Toggle("Level", isOn: $level)
                Button {
                    help = true
                } label: {
                    Label("How to frame", systemImage: "questionmark.circle")
                }
                #if !targetEnvironment(simulator)
                    Button {
                        if model.practice {
                            model.practice = false
                            model.open()
                        } else {
                            model.practiceScene()
                        }
                    } label: {
                        Label(
                            model.practice ? "Return to camera" : "Practice scene",
                            systemImage: model.practice ? "camera" : "mountain.2")
                    }
                #endif
            } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
            }.accessibilityLabel("Camera settings")
        }
        .font(.system(size: 19, weight: .medium)).tint(.white).padding(.leading, 20).padding(.trailing, 10)
        .overlay {
            if model.practice {
                Text("PRACTICE").tracking(1.7).font(.system(size: 10, weight: .bold)).foregroundStyle(gold)
                    .padding(.horizontal, 10).padding(.vertical, 6).background(gold.opacity(0.13), in: Capsule())
            } else {
                Text("FARSILL").tracking(2.7).font(.system(size: 12, weight: .bold))
            }
        }.disabled(model.phase == .shooting)
    }
    @ViewBuilder private var scene: some View {
        if model.practice, let image = Lake.picture {
            GeometryReader { geo in
                let rect = model.window
                let w = geo.size.width / rect.width
                let h = geo.size.height / rect.height
                Image(decorative: image, scale: 1).resizable().frame(width: w, height: h)
                    .offset(x: -rect.minX * w, y: -rect.minY * h)
            }
        } else if model.phase == .unavailable {
            VStack(spacing: 22) {
                Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(gold)
                Text(model.note).multilineTextAlignment(.center)
                Button(model.denied ? "Open Settings" : "Retry") {
                    if model.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    } else {
                        model.open()
                    }
                }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button("Try the practice scene") { model.practiceScene() }
            }.padding(26).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.07))
        } else {
            Preview(view: model.preview)
            if model.phase == .opening { ProgressView() }
        }
    }
    private func drawGesture(_ size: CGSize) -> some Gesture {
        func relative(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / size.width, y: p.y / size.height) }
        func inZoomStrip(_ point: CGPoint) -> Bool {
            point.y > size.height - 60 && point.y < size.height - 14
                && abs(point.x - size.width / 2) < CGFloat(model.range.stops.count) * 21.5 + 3
        }
        return DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                if magnifiedFrom == nil && !inZoomStrip(v.startLocation) {
                    model.gesture(
                        from: relative(v.startLocation), to: relative(v.location), size: size, ending: false)
                }
            }.onEnded { v in
                if magnifiedFrom == nil && !inZoomStrip(v.startLocation) {
                    model.gesture(
                        from: relative(v.startLocation), to: relative(v.location), size: size, ending: true)
                }
            }
    }
    private var stops: some View {
        let nearest = model.range.stops.min { abs($0 - model.zoom) < abs($1 - model.zoom) }
        return HStack(spacing: 0) {
            ForEach(model.range.stops, id: \.self) { stop in
                let selected = stop == nearest
                Button {
                    model.select(stop)
                } label: {
                    Text(zoomLabel(selected ? model.zoom : stop)).font(
                        .system(size: 13, weight: .semibold, design: .rounded)
                    )
                    .monospacedDigit().frame(width: 43, height: 40)
                    .background(selected ? Color.white.opacity(0.19) : .clear, in: Capsule())
                    .foregroundStyle(selected ? gold : .white)
                }
            }
        }.buttonStyle(.plain).padding(3).background(.black.opacity(0.58), in: Capsule()).disabled(!model.free)
    }
    @ViewBuilder private var actions: some View {
        if !model.options.isEmpty {
            HStack(spacing: 24) {
                if model.options.count > 1 {
                    Button {
                        model.choose(next: true)
                    } label: {
                        Label(
                            "Next \(model.index+1)/\(model.options.count)",
                            systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                Button {
                    model.lock()
                } label: {
                    Label("Lock " + zoomLabel(model.goal), systemImage: "lock.fill")
                }
                .buttonStyle(.borderedProminent).foregroundStyle(.black)
            }.font(.subheadline.bold())
        } else if model.phase == .lost {
            Button {
                model.lock()
            } label: {
                Label("Retry here", systemImage: "scope")
            }.buttonStyle(.bordered)
        } else if model.phase == .thinking || model.phase == .shooting {
            ProgressView()
        } else if model.phase == .guiding || model.phase == .aligned {
            Label(zoomLabel(model.goal), systemImage: "viewfinder").font(.subheadline.monospacedDigit().bold())
                .foregroundStyle(gold)
        } else if model.phase == .live {
            Button {
                help = true
            } label: {
                Label(
                    aiFraming ? "AI framing on" : "How to frame",
                    systemImage: aiFraming ? "sparkles" : "questionmark.circle"
                ).font(.caption.weight(.medium))
                    .foregroundStyle(aiFraming ? gold : Color.secondaryLabel).frame(height: 42)
            }
        }
    }
    private var bar: some View {
        HStack {
            Button {
                model.edit()
            } label: {
                if let photo = model.draft?.latest {
                    Image(decorative: photo, scale: 1).resizable().scaledToFill().frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12)).overlay(
                            RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.4)))
                } else {
                    Image(systemName: "photo").font(.title3).foregroundStyle(.secondary).frame(
                        width: 52, height: 52
                    ).background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }
            }.accessibilityLabel("Last draft").disabled(model.draft == nil || model.phase == .shooting)
            Spacer()
            Button {
                if model.countdown == 0 && model.draft?.unsaved == true {
                    replacing = true
                } else {
                    model.shutter()
                }
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 3).frame(width: 76, height: 76)
                    if model.countdown > 0 {
                        RoundedRectangle(cornerRadius: 6).fill(gold).frame(width: 30, height: 30)
                    } else {
                        Circle().fill(.white).frame(width: 65, height: 65)
                    }
                }
            }.accessibilityLabel(model.countdown > 0 ? "Cancel timer" : "Take photo")
                .disabled(!model.free && model.phase != .zooming)
            Spacer()
            Button {
                if model.phase == .live { model.suggest(ai: aiFraming) } else { model.reset() }
            } label: {
                let reset = model.phase == .ready || model.phase == .zooming
                let live = model.phase == .live
                Image(systemName: live ? "sparkles" : reset ? "arrow.counterclockwise" : "xmark")
                    .font(.system(size: 23, weight: .semibold)).foregroundStyle(live ? .black : gold)
                    .frame(width: 56, height: 56).background(live ? gold : gold.opacity(0.15), in: Circle())
            }.accessibilityLabel(model.phase == .live ? "Suggest a composition" : "Reset framing")
                .disabled(!model.free && model.phase != .zooming)
        }.buttonStyle(.plain).padding(.horizontal, 38)
    }
}

struct Guide: View {
    let model: Viewfinder
    let grid: Bool
    let level: Bool
    var body: some View {
        GeometryReader { geo in
            let area = CGRect(origin: .zero, size: geo.size)
            let mid = area.center
            let aligned = model.phase == .aligned || (model.phase == .ready && model.note.isEmpty)
            let tint = aligned ? green : gold
            if grid {
                Path { p in
                    for t: CGFloat in [1 / 3, 2 / 3] {
                        p.move(to: CGPoint(x: area.width * t, y: 0))
                        p.addLine(to: CGPoint(x: area.width * t, y: area.height))
                        p.move(to: CGPoint(x: 0, y: area.height * t))
                        p.addLine(to: CGPoint(x: area.width, y: area.height * t))
                    }
                }.stroke(.white.opacity(0.35), lineWidth: 0.65)
            }
            if level, let roll = model.roll {
                ZStack {
                    Capsule().fill(.white.opacity(0.75)).frame(width: 115, height: 1)
                    Capsule().fill(abs(roll) < 0.025 ? gold : .white).frame(width: 72, height: 2).rotationEffect(
                        .radians(roll))
                }.shadow(radius: 2).position(mid)
            }
            if let point = model.dot {
                RoundedRectangle(cornerRadius: 6).stroke(gold, lineWidth: 1.5).frame(width: 62, height: 62)
                    .position(x: point.x * area.width, y: point.y * area.height)
            }
            if let box = model.box {
                let r = box.inRect(area)
                let offscreen = !area.contains(r.center)
                let endpoint = CGPoint(
                    x: r.midX.bounded(21, area.width - 21), y: r.midY.bounded(21, area.height - 21))
                if model.phase == .guiding {
                    Path { p in
                        p.move(to: mid)
                        p.addLine(to: endpoint)
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6])).shadow(
                        radius: 2)
                }
                if offscreen {
                    Image(systemName: "arrow.right.circle.fill").font(.title).foregroundStyle(gold)
                        .rotationEffect(.radians(atan2(r.midY - mid.y, r.midX - mid.x))).position(endpoint)
                } else {
                    RoundedRectangle(cornerRadius: min(10, r.width / 5)).stroke(tint, lineWidth: 2.6)
                        .frame(width: r.width, height: r.height).position(r.center).shadow(radius: 2)
                    if model.phase != .aligned {
                        Circle().fill(gold).stroke(.black.opacity(0.7), lineWidth: 1.5)
                            .frame(width: 17, height: 17).position(x: r.maxX, y: r.maxY)
                    }
                }
            }
            if model.selectable || aligned {
                Image(systemName: aligned ? "checkmark.circle.fill" : "plus")
                    .font(.system(size: aligned ? 28 : 21, weight: .semibold)).foregroundStyle(tint)
                    .shadow(radius: 3).position(mid)
            }
        }.allowsHitTesting(false)
    }
}

private struct Help: View {
    @Environment(\.dismiss) var dismiss
    let practice: Bool
    var body: some View {
        NavigationStack {
            List {
                Section("Find a composition") {
                    Label(
                        "Drag across the scene to draw a frame. Move it from inside or resize with its yellow handle.",
                        systemImage: "viewfinder")
                    Label(
                        "Tap the sparkles for suggestions. Choose Next or Lock, or adjust the frame directly.",
                        systemImage: "sparkles")
                }
                Section("AI framing") {
                    Text(
                        "Turn on AI framing in the sliders menu. Tap the sparkles to look for faces and subjects and compare up to three compositions on this phone."
                    )
                    Text(
                        "Basic framing uses contrast and geometry. It also takes over if the phone gets hot or AI is slow. Manual framing always works."
                    )
                }
                Section("Take the shot") {
                    Label(
                        practice
                            ? "Drag outside the frame to move the lake. Bring the box to the center and pause."
                            : "Pan the phone toward the box until it meets the center. Hold steady for guided zoom.",
                        systemImage: "scope")
                    Label(
                        "Tap the shutter when ready. Pinch for manual zoom or use the arrow to reset.",
                        systemImage: "camera")
                }
                Section("Private by design") {
                    Text(
                        "Everything runs on the phone. Save or share your photo before quitting. Only the latest draft is kept in memory."
                    )
                }
            }.navigationTitle("How to frame").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }.presentationDetents([.large])
    }
}
