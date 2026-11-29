// 카메라 뷰어 — 새로 들어온 사진을 바로 띄워 검토하는 창
//
// 보기    ← → ↑ ↓ : 이전/다음   Space : 최신 사진   F/Enter : 전체 화면   Esc : 선택 해제·전체 화면 해제
// 확대    마우스 휠 / 트랙패드 핀치 : 커서 위치로 확대·축소   더블클릭 : 100% ↔ 화면 맞춤
//         ⌘+ ⌘- ⌘0 : 확대 / 축소 / 화면 맞춤   확대 중 끌기 : 이동 (트랙패드 두 손가락 스크롤도 이동)
// 선택    목록에서 ⌘클릭 : 하나씩 추가/해제   ⇧클릭 : 범위 선택   ⌘A : 전체 선택
// 정리    ⌫ : 선택한 사진 휴지통으로   ⌘Z : 되돌리기   끌어다 놓기 : 복사 (여러 장 선택 시 함께)

import AppKit
import ImageIO

let photoRoot = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent("Desktop/cannon200d"))
let imageExts: Set<String> = ["jpg", "jpeg", "cr2", "cr3", "heic", "png", "tif", "tiff"]
/// 지운 사진 목록 — 가져오기 프로그램이 이 사진들은 다시 받지 않음 ("날짜폴더/파일명" 한 줄씩)
let skipFile = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/CanonWifiImport/deleted.txt")

func allPhotos() -> [URL] {
    guard let e = FileManager.default.enumerator(at: photoRoot, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles]) else { return [] }
    return e.compactMap { $0 as? URL }
        .filter { imageExts.contains($0.pathExtension.lowercased()) }
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
}

func relKey(_ u: URL) -> String { u.deletingLastPathComponent().lastPathComponent + "/" + u.lastPathComponent }

func readSkip() -> [String] {
    ((try? String(contentsOfFile: skipFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
}
func writeSkip(_ l: [String]) {
    try? FileManager.default.createDirectory(atPath: (skipFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? (l.joined(separator: "\n") + "\n").write(toFile: skipFile, atomically: true, encoding: .utf8)
}

// MARK: - 끌어서 복사 (Finder·바탕화면·다른 앱에 놓으면 파일 복사)

final class FileDragSource: NSObject, NSDraggingSource {
    static let shared = FileDragSource()
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
}

/// 여러 파일을 한 번에 끌기. images: 각 파일의 미리보기(없으면 Finder 아이콘)
func beginFileDrag(from view: NSView, event: NSEvent, urls: [URL], images: [URL: NSImage]) {
    guard !urls.isEmpty else { return }
    let p = view.convert(event.locationInWindow, from: nil)
    var items: [NSDraggingItem] = []
    for (k, u) in urls.prefix(30).enumerated() {
        let item = NSDraggingItem(pasteboardWriter: u as NSURL)
        let img = images[u] ?? NSWorkspace.shared.icon(forFile: u.path)
        let w: CGFloat = 150, h = w * img.size.height / max(img.size.width, 1)
        let off = CGFloat(min(k, 6)) * 8   // 여러 장이면 살짝 겹쳐서 쌓인 모양
        item.setDraggingFrame(NSRect(x: p.x - w / 2 + off, y: p.y - h / 2 - off, width: w, height: h), contents: img)
        items.append(item)
    }
    // 30장 넘게 선택해도 파일은 모두 복사되도록 나머지도 추가 (이미지는 아이콘)
    for u in urls.dropFirst(30) {
        let item = NSDraggingItem(pasteboardWriter: u as NSURL)
        item.setDraggingFrame(NSRect(x: p.x, y: p.y, width: 1, height: 1), contents: nil)
        items.append(item)
    }
    let s = view.beginDraggingSession(with: items, event: event, source: FileDragSource.shared)
    s.animatesToStartingPositionsOnCancelOrFail = true
    s.draggingFormation = .pile
}

// MARK: - 큰 사진 (확대·축소·이동)

final class PhotoView: NSView {
    var image: NSImage? { didSet { resetZoom(); needsDisplay = true } }
    var url: URL?
    weak var app: App?
    var onKey: ((NSEvent) -> Void)?
    var onZoomChange: (() -> Void)?

    /// 1 = 화면 맞춤. 2 = 화면 맞춤의 2배 …
    private(set) var zoom: CGFloat = 1
    /// 확대 상태에서 이미지 중심의 이동량 (뷰 좌표)
    private var pan = CGPoint.zero
    private var downAt: NSPoint?
    private var dragMode: Int = 0   // 0: 아직 모름, 1: 이동, 2: 복사 시작함
    private var lastDrag = NSPoint.zero

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }
    override func keyDown(with e: NSEvent) { onKey?(e) }

    // ── 기하
    private var pixelSize: NSSize {
        guard let img = image else { return .zero }
        if let rep = img.representations.first, rep.pixelsWide > 0 { return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh) }
        return img.size
    }
    private var fitRect: NSRect {
        let ps = pixelSize
        guard ps.width > 0, ps.height > 0 else { return .zero }
        let ar = ps.width / ps.height
        let w = min(bounds.width, bounds.height * ar), h = w / ar
        return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }
    private var drawRect: NSRect {
        let f = fitRect
        let w = f.width * zoom, h = f.height * zoom
        return NSRect(x: bounds.midX - w / 2 + pan.x, y: bounds.midY - h / 2 + pan.y, width: w, height: h)
    }
    /// 원본 1픽셀 = 화면 1픽셀이 되는 zoom 값
    var actualPixelsZoom: CGFloat {
        let f = fitRect; let scale = window?.backingScaleFactor ?? 2
        guard f.width > 0 else { return 1 }
        return pixelSize.width / (f.width * scale)
    }
    /// 화면에 보이는 원본 대비 배율(%) — 100%면 원본 픽셀 그대로
    var percent: Int { Int((zoom / max(actualPixelsZoom, 0.0001) * 100).rounded()) }
    var isZoomed: Bool { zoom > 1.001 }

    func resetZoom() { zoom = 1; pan = .zero; onZoomChange?() }

    private func clampPan() {
        let f = fitRect
        let w = f.width * zoom, h = f.height * zoom
        let mx = max(0, (w - bounds.width) / 2), my = max(0, (h - bounds.height) / 2)
        pan.x = min(max(pan.x, -mx), mx)
        pan.y = min(max(pan.y, -my), my)
    }

    /// anchor(뷰 좌표) 아래의 사진 지점이 그대로 있도록 확대·축소
    func setZoom(_ z: CGFloat, anchor: NSPoint? = nil) {
        let maxZ = max(actualPixelsZoom * 4, 4)
        let nz = min(max(z, 1), maxZ)
        let a = anchor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let before = drawRect
        guard before.width > 0 else { return }
        let rx = (a.x - before.minX) / before.width, ry = (a.y - before.minY) / before.height
        zoom = nz
        let f = fitRect
        let w = f.width * zoom, h = f.height * zoom
        // a = midX - w/2 + pan.x + rx*w  →  pan.x = a - midX + w/2 - rx*w
        pan = CGPoint(x: a.x - bounds.midX + w / 2 - rx * w, y: a.y - bounds.midY + h / 2 - ry * h)
        if zoom <= 1.001 { pan = .zero }
        clampPan()
        needsDisplay = true
        onZoomChange?()
    }

    // ── 입력
    override func magnify(with e: NSEvent) {
        setZoom(zoom * (1 + e.magnification), anchor: convert(e.locationInWindow, from: nil))
    }
    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
            // 트랙패드 두 손가락: 확대 중이면 이동
            guard isZoomed else { return }
            pan.x += e.scrollingDeltaX; pan.y -= e.scrollingDeltaY
            clampPan(); needsDisplay = true
        } else {
            // 마우스 휠(또는 ⌘+스크롤): 확대·축소
            let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 100 : e.scrollingDeltaY / 10
            guard d != 0 else { return }
            setZoom(zoom * pow(1.25, d), anchor: p)
        }
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if e.clickCount == 2 {
            let p = convert(e.locationInWindow, from: nil)
            if isZoomed { setZoom(1) } else { setZoom(max(actualPixelsZoom, 2), anchor: p) }
            downAt = nil
            return
        }
        downAt = e.locationInWindow; lastDrag = e.locationInWindow; dragMode = 0
        if isZoomed { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt else { return }
        if dragMode == 0 {
            guard hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 4 else { return }
            dragMode = isZoomed ? 1 : 2
            lastDrag = d
            if dragMode == 2 {
                downAt = nil
                if let a = app { beginFileDrag(from: self, event: e, urls: a.dragTargets(for: url), images: a.thumbImages()) }
                return
            }
        }
        if dragMode == 1 {
            let p = e.locationInWindow
            pan.x += p.x - lastDrag.x; pan.y += p.y - lastDrag.y
            lastDrag = p
            clampPan(); needsDisplay = true
        }
    }
    override func mouseUp(with e: NSEvent) { downAt = nil; dragMode = 0; NSCursor.arrow.set() }
    override func resetCursorRects() { if isZoomed { addCursorRect(bounds, cursor: .openHand) } }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let u = url, let a = app else { return nil }
        return a.photoMenu(clicked: u)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); clampPan() }

    override func draw(_ r: NSRect) {
        NSColor(white: 0.08, alpha: 1).setFill(); bounds.fill()
        guard let img = image else { return }
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: drawRect)
        window?.invalidateCursorRects(for: self)
    }
}

// MARK: - 오른쪽 썸네일 목록 (최신 사진이 맨 위)

final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class ThumbItem: NSImageView {
    var url: URL!
    var index = 0
    weak var strip: ThumbStrip?
    let check = NSTextField(labelWithString: "✓")
    private var downAt: NSPoint?
    private var downEvent: NSEvent?

    override init(frame: NSRect) {
        super.init(frame: frame)
        check.font = .boldSystemFont(ofSize: 13)
        check.textColor = .white
        check.alignment = .center
        check.drawsBackground = true
        check.backgroundColor = .systemBlue
        check.wantsLayer = true
        check.layer?.cornerRadius = 9
        check.frame = NSRect(x: frame.width - 24, y: 4, width: 20, height: 18)
        check.isHidden = true
        addSubview(check)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func mouseDown(with e: NSEvent) { downAt = e.locationInWindow; downEvent = e }
    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt, hypot(e.locationInWindow.x - d.x, e.locationInWindow.y - d.y) > 4,
              let a = strip?.app else { return }
        downAt = nil
        beginFileDrag(from: self, event: e, urls: a.dragTargets(for: url), images: a.thumbImages())
    }
    override func mouseUp(with e: NSEvent) {
        if downAt != nil, let ev = downEvent { strip?.app?.thumbClicked(index, modifiers: ev.modifierFlags) }
        downAt = nil
    }
    override func menu(for e: NSEvent) -> NSMenu? { strip?.app?.photoMenu(clicked: url) }
}

final class ThumbStrip: NSScrollView {
    static let width: CGFloat = 200
    let itemW: CGFloat = 176, itemH: CGFloat = 117, gap: CGFloat = 8, pad: CGFloat = 12
    let doc = FlippedView()
    var items: [ThumbItem] = []
    var urls: [URL] = []
    var cache: [URL: NSImage] = [:]
    weak var app: App?
    let queue = DispatchQueue(label: "thumbs", qos: .utility)

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = true
        backgroundColor = NSColor(white: 0.04, alpha: 1)
        hasVerticalScroller = true
        scrollerStyle = .overlay
        documentView = doc
    }
    required init?(coder: NSCoder) { fatalError() }

    /// photos: 오래된 것부터. 화면에는 최신이 맨 위.
    func reload(_ photos: [URL]) {
        guard photos != urls else { return }
        urls = photos
        items.forEach { $0.removeFromSuperview() }
        items = []
        let n = photos.count
        doc.frame = NSRect(x: 0, y: 0, width: Self.width, height: pad * 2 + CGFloat(n) * (itemH + gap))
        for row in 0..<n {
            let i = n - 1 - row              // 화면 행 → 사진 번호
            let u = photos[i]
            let iv = ThumbItem(frame: NSRect(x: pad, y: pad + CGFloat(row) * (itemH + gap), width: itemW, height: itemH))
            iv.url = u; iv.index = i; iv.strip = self
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.isEditable = false
            iv.wantsLayer = true
            iv.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
            iv.layer?.cornerRadius = 4
            iv.toolTip = u.lastPathComponent
            doc.addSubview(iv)
            items.append(iv)
            if let img = cache[u] { iv.image = img } else { load(u, into: iv) }
        }
    }

    private func load(_ u: URL, into iv: ThumbItem) {
        queue.async { [weak self] in
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 360] as [CFString: Any] as CFDictionary) else { return }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            DispatchQueue.main.async {
                self?.cache[u] = img
                if iv.url == u { iv.image = img }
            }
        }
    }

    /// current: 크게 보고 있는 사진(노랑), selected: 선택된 사진들(파랑 + ✓)
    func update(current: Int, selected: Set<URL>, scroll: Bool) {
        let multi = selected.count > 1
        for iv in items {
            let isCur = iv.index == current
            let isSel = selected.contains(iv.url)
            if isCur {
                iv.layer?.borderWidth = 3; iv.layer?.borderColor = NSColor.systemYellow.cgColor
            } else if isSel {
                iv.layer?.borderWidth = 3; iv.layer?.borderColor = NSColor.systemBlue.cgColor
            } else {
                iv.layer?.borderWidth = 0
            }
            iv.check.isHidden = !(multi && isSel)
            iv.alphaValue = (isCur || isSel) ? 1 : 0.55
            if isCur && scroll { iv.scrollToVisible(iv.bounds.insetBy(dx: 0, dy: -gap)) }
        }
    }
}

// MARK: - 앱

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var win: NSWindow!
    let view = PhotoView()
    let strip = ThumbStrip(frame: .zero)
    let label = NSTextField(labelWithString: "")
    let zoomLabel = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "  새 사진  ")
    var photos: [URL] = []
    var idx = 0
    /// 선택된 사진들 (최소 1장 = 지금 보는 사진)
    var selected: Set<URL> = []
    var anchor = 0                 // ⇧클릭 범위 선택의 시작점
    var pendingOpen: URL?
    /// 되돌리기용: 한 번에 지운 묶음 [(원래 위치, 휴지통 위치)]
    var trashed: [[(URL, URL)]] = []
    var badgeHide: DispatchWorkItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
                       styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.title = "카메라 뷰어"
        win.backgroundColor = .black
        win.collectionBehavior = [.fullScreenPrimary]
        win.delegate = self
        win.center()
        win.setFrameAutosaveName("CanonViewerWindow")
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        win.contentView = root
        for v in [view, strip] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            view.topAnchor.constraint(equalTo: root.topAnchor),
            view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            view.trailingAnchor.constraint(equalTo: strip.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            strip.widthAnchor.constraint(equalToConstant: ThumbStrip.width),
        ])
        view.app = self
        strip.app = self
        view.onKey = { [weak self] in self?.key($0) }
        view.onZoomChange = { [weak self] in self?.updateZoomLabel() }

        label.textColor = .white
        label.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        label.drawsBackground = true
        label.backgroundColor = NSColor(white: 0, alpha: 0.55)
        zoomLabel.textColor = .white
        zoomLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        zoomLabel.drawsBackground = true
        zoomLabel.backgroundColor = NSColor(white: 0, alpha: 0.55)
        zoomLabel.isHidden = true
        badge.textColor = .black
        badge.font = .boldSystemFont(ofSize: 14)
        badge.drawsBackground = true
        badge.backgroundColor = NSColor.systemYellow
        badge.isHidden = true
        for v in [label, zoomLabel, badge] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            zoomLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            zoomLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            badge.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            badge.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
        ])

        photos = allPhotos()
        if let u = pendingOpen { show(u, isNew: true) } else { go(max(photos.count - 1, 0)) }
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
    }

    // 가져오기 프로그램이 `open -a "카메라 뷰어" 파일` 로 새 사진을 넘겨줌
    func application(_ a: NSApplication, open urls: [URL]) {
        guard let u = urls.last, u.pathExtension != "canonpending" else { return }
        if win == nil { pendingOpen = u; return }
        show(u, isNew: true)
    }

    func flash(_ text: String, color: NSColor = .systemYellow, seconds: Double = 3) {
        badge.stringValue = "  \(text)  "
        badge.backgroundColor = color
        badge.isHidden = false
        badgeHide?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.badge.isHidden = true }
        badgeHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func show(_ u: URL, isNew: Bool) {
        photos = allPhotos()
        let i = photos.firstIndex(of: u.standardizedFileURL) ?? photos.firstIndex { $0.lastPathComponent == u.lastPathComponent } ?? max(photos.count - 1, 0)
        go(i)
        if isNew {
            flash("새 사진")
            if win.isMiniaturized { win.deminiaturize(nil) }
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// i번째 사진으로 이동하고 선택을 그 한 장으로
    func go(_ i: Int) {
        guard !photos.isEmpty else { render(); return }
        idx = min(max(i, 0), photos.count - 1)
        selected = [photos[idx]]
        anchor = idx
        render()
    }

    func render(scroll: Bool = true) {
        strip.reload(photos)
        guard !photos.isEmpty else {
            view.image = nil; view.url = nil; selected = []
            label.stringValue = "  아직 사진이 없습니다 — \(photoRoot.path)  "; return
        }
        idx = min(max(idx, 0), photos.count - 1)
        selected = selected.filter { photos.contains($0) }
        if selected.isEmpty { selected = [photos[idx]] }
        strip.update(current: idx, selected: selected, scroll: scroll)
        let u = photos[idx]
        if view.url != u {
            view.url = u
            view.image = NSImage(contentsOf: u)
        }
        let date = u.deletingLastPathComponent().lastPathComponent
        let sel = selected.count > 1 ? "   ☑️ \(selected.count)장 선택됨" : ""
        label.stringValue = "  \(u.lastPathComponent)   \(date)   \(idx + 1) / \(photos.count)\(sel)  "
        win.title = "\(u.lastPathComponent) — 카메라 뷰어"
        updateZoomLabel()
    }

    func updateZoomLabel() {
        zoomLabel.isHidden = !view.isZoomed
        zoomLabel.stringValue = "  🔍 \(view.percent)%  "
    }

    // MARK: 목록 클릭 / 다중 선택

    func thumbClicked(_ i: Int, modifiers m: NSEvent.ModifierFlags) {
        guard photos.indices.contains(i) else { return }
        let u = photos[i]
        if m.contains(.shift) {
            let lo = min(anchor, i), hi = max(anchor, i)
            selected = Set(photos[lo...hi])
            idx = i
        } else if m.contains(.command) {
            if selected.contains(u) && selected.count > 1 {
                selected.remove(u)
                if idx == i, let next = photos.indices.reversed().first(where: { selected.contains(photos[$0]) }) { idx = next }
            } else {
                selected.insert(u); idx = i
            }
            anchor = i
        } else {
            go(i); win.makeFirstResponder(view); return
        }
        render(scroll: false)
        win.makeFirstResponder(view)
    }

    func selectAll() {
        guard !photos.isEmpty else { return }
        selected = Set(photos); render(scroll: false)
        flash("☑️ \(photos.count)장 모두 선택", color: NSColor(white: 0.85, alpha: 1), seconds: 1.5)
    }

    /// 끌기 대상: 끈 사진이 선택에 포함돼 있으면 선택 전체, 아니면 그 한 장
    func dragTargets(for u: URL?) -> [URL] {
        guard let u else { return [] }
        if selected.contains(u) && selected.count > 1 { return photos.filter { selected.contains($0) } }
        return [u]
    }
    func thumbImages() -> [URL: NSImage] { strip.cache }

    // MARK: 지우기 / 되돌리기

    func trash(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var batch: [(URL, URL)] = []
        var failed = 0
        for u in urls {
            var dest: NSURL?
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: &dest)
                if let d = dest as URL? { batch.append((u, d)) }
            } catch { failed += 1 }
        }
        if !batch.isEmpty {
            trashed.append(batch)
            var skip = readSkip(); skip.append(contentsOf: batch.map { relKey($0.0) }); writeSkip(skip)
        }
        let firstIdx = urls.compactMap { photos.firstIndex(of: $0) }.min() ?? idx
        photos = allPhotos()
        go(min(firstIdx, photos.count - 1))   // 지운 자리의 다음(더 최근) 사진, 없으면 이전 사진
        let what = batch.count == 1 ? batch[0].0.lastPathComponent : "\(batch.count)장"
        if failed > 0 {
            flash("🗑 \(what) 휴지통으로 이동, \(failed)장은 실패", color: .systemOrange)
        } else {
            flash("🗑 \(what) 휴지통으로 이동 — ⌘Z로 되돌리기", color: NSColor(white: 0.85, alpha: 1))
        }
    }

    func undoTrash() {
        guard let batch = trashed.popLast() else { flash("되돌릴 항목이 없어요", color: NSColor(white: 0.85, alpha: 1)); return }
        var restored: [URL] = []
        for (orig, inTrash) in batch {
            do {
                try FileManager.default.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: inTrash, to: orig)
                restored.append(orig)
            } catch {}
        }
        let keys = Set(restored.map(relKey))
        writeSkip(readSkip().filter { !keys.contains($0) })
        photos = allPhotos()
        if let first = restored.first, let i = photos.firstIndex(of: first) {
            idx = i; selected = Set(restored); anchor = i; render()
        } else { render() }
        let what = restored.count == 1 ? restored[0].lastPathComponent : "\(restored.count)장"
        flash("↩︎ \(what) 되돌림", color: NSColor(white: 0.85, alpha: 1))
    }

    /// 우클릭 메뉴: 누른 사진이 선택에 포함돼 있으면 선택 전체에 적용
    func photoMenu(clicked u: URL) -> NSMenu {
        if !selected.contains(u), let i = photos.firstIndex(of: u) { go(i) }
        let targets = dragTargets(for: u)
        let n = targets.count
        let m = NSMenu()
        let t = NSMenuItem(title: n > 1 ? "\(n)장 휴지통으로 이동" : "휴지통으로 이동", action: #selector(trashFromMenu(_:)), keyEquivalent: "")
        t.target = self; t.representedObject = targets; m.addItem(t)
        let f = NSMenuItem(title: "Finder에서 보기", action: #selector(revealFromMenu(_:)), keyEquivalent: "")
        f.target = self; f.representedObject = targets; m.addItem(f)
        m.addItem(.separator())
        let a = NSMenuItem(title: "모두 선택", action: #selector(selectAllFromMenu(_:)), keyEquivalent: "")
        a.target = self; m.addItem(a)
        return m
    }

    @objc func trashFromMenu(_ s: NSMenuItem) { if let u = s.representedObject as? [URL] { trash(u) } }
    @objc func revealFromMenu(_ s: NSMenuItem) {
        if let u = s.representedObject as? [URL] { NSWorkspace.shared.activateFileViewerSelecting(u) }
    }
    @objc func selectAllFromMenu(_ s: Any?) { selectAll() }
    @objc func undoFromMenu(_ s: Any?) { undoTrash() }
    @objc func trashSelectedFromMenu(_ s: Any?) { trash(photos.filter { selected.contains($0) }) }
    @objc func zoomInFromMenu(_ s: Any?) { view.setZoom(view.zoom * 1.5) }
    @objc func zoomOutFromMenu(_ s: Any?) { view.setZoom(view.zoom / 1.5) }
    @objc func zoomFitFromMenu(_ s: Any?) { view.setZoom(1) }
    @objc func zoomActualFromMenu(_ s: Any?) { view.setZoom(view.actualPixelsZoom) }

    func key(_ e: NSEvent) {
        let cmd = e.modifierFlags.contains(.command)
        switch e.keyCode {
        case 123, 125: go(idx - 1)                            // ← ↓ 이전
        case 124, 126: go(idx + 1)                            // → ↑ 다음(더 최근)
        case 49: photos = allPhotos(); go(photos.count - 1)   // Space: 최신
        case 36, 3: win.toggleFullScreen(nil)                 // Enter, F
        case 53:                                              // Esc
            if view.isZoomed { view.setZoom(1) }
            else if selected.count > 1 { go(idx) }
            else if win.styleMask.contains(.fullScreen) { win.toggleFullScreen(nil) }
        case 15: photos = allPhotos(); render()               // R: 새로고침
        case 51, 117: trash(photos.filter { selected.contains($0) })   // ⌫, ⌦
        case 24, 69: view.setZoom(view.zoom * 1.5)            // = / 키패드 +
        case 27, 78: view.setZoom(view.zoom / 1.5)            // - / 키패드 -
        case 29: view.setZoom(1)                              // 0
        case 0 where cmd: selectAll()                         // ⌘A
        default: break
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        win.makeKeyAndOrderFront(nil); return true
    }
    func windowShouldClose(_ s: NSWindow) -> Bool { win.orderOut(nil); return false } // 닫아도 백그라운드 유지
}

// MARK: - 메뉴

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)

func menuItem(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
    let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
    i.keyEquivalentModifierMask = mods; i.target = delegate
    return i
}
let mainMenu = NSMenu()
let appItem = NSMenuItem(); mainMenu.addItem(appItem)
let appMenu = NSMenu(); appMenu.addItem(withTitle: "카메라 뷰어 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appItem.submenu = appMenu

let editItem = NSMenuItem(); mainMenu.addItem(editItem)
let editMenu = NSMenu(title: "편집")
editMenu.addItem(menuItem("지우기 취소", #selector(App.undoFromMenu(_:)), "z"))
editMenu.addItem(.separator())
editMenu.addItem(menuItem("모두 선택", #selector(App.selectAllFromMenu(_:)), "a"))
editMenu.addItem(menuItem("선택한 사진 휴지통으로 (⌫)", #selector(App.trashSelectedFromMenu(_:)), ""))
editItem.submenu = editMenu

let viewItem = NSMenuItem(); mainMenu.addItem(viewItem)
let viewMenu = NSMenu(title: "보기")
viewMenu.addItem(menuItem("확대", #selector(App.zoomInFromMenu(_:)), "="))
viewMenu.addItem(menuItem("축소", #selector(App.zoomOutFromMenu(_:)), "-"))
viewMenu.addItem(menuItem("화면 맞춤", #selector(App.zoomFitFromMenu(_:)), "0"))
viewMenu.addItem(menuItem("원본 크기 (100%)", #selector(App.zoomActualFromMenu(_:)), "1"))
viewItem.submenu = viewMenu

app.mainMenu = mainMenu
app.run()
