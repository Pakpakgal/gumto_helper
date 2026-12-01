import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 첨부 이미지 모델

struct FeedbackAttachment: Identifiable, Equatable {
    let id = UUID()
    var data: Data        // 최종 업로드 바이트(PNG 또는 JPEG)
    var name: String

    static func == (lhs: FeedbackAttachment, rhs: FeedbackAttachment) -> Bool { lhs.id == rhs.id }
}

enum FeedbackSubmitState: Equatable {
    case idle
    case submitting
    case mailComposerOpened           // 메일 앱 작성 창이 열림(첨부 포함)
    case mailtoFallback(Bool)         // mailto 링크로 열림, 첨부 파일은 Finder로 안내(true = 첨부 있음)
    case copied                       // 내용 클립보드 복사
    case failure(String)
}

// MARK: - 피드백 모델

@MainActor
final class FeedbackModel: ObservableObject {
    static let shared = FeedbackModel()

    @Published var explanation = ""
    @Published var attachments: [FeedbackAttachment] = []
    @Published var state: FeedbackSubmitState = .idle
    @Published var showSheet = false

    /// 개선 요청을 받는 메일 주소
    static let recipient = "phs@hcconline.or.kr"

    private static let maxAttachments = 10
    private static let maxEdge: CGFloat = 1920

    init() {
        // 이전 버전(GitHub 이슈 방식)에서 저장했던 토큰은 더 이상 쓰지 않으므로 지운다.
        UserDefaults.standard.removeObject(forKey: "com.hcc.MaeMook.feedback.token")
    }

    var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }
    var appBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    // MARK: 이미지 입력 경로 (드래그 & 드롭 / 붙여넣기)

    func addImage(data: Data, suggestedName: String? = nil) {
        guard attachments.count < Self.maxAttachments else {
            state = .failure("이미지는 최대 \(Self.maxAttachments)장까지 첨부할 수 있습니다.")
            return
        }
        guard let normalized = Self.normalizedImageData(from: data) else { return }
        let ext = normalized.1
        let name = suggestedName ?? "screenshot-\(Int(Date().timeIntervalSince1970)).\(ext)"
        attachments.append(FeedbackAttachment(data: normalized.0, name: name))
        if case .failure = state { state = .idle }
    }

    /// NSItemProvider(Finder·앱 간 드래그)에서 이미지를 뽑아 첨부한다. 하나라도 처리되면 true.
    @discardableResult
    func addImages(from providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var url: URL?
                    if let u = item as? URL { url = u }
                    else if let u = item as? NSURL { url = u as URL }
                    else if let s = item as? String { url = URL(string: s) }
                    guard let url, let data = try? Data(contentsOf: url) else { return }
                    let name = url.lastPathComponent
                    Task { @MainActor in self.addImage(data: data, suggestedName: name) }
                }
                continue
            }
            for type in [UTType.png.identifier, UTType.tiff.identifier, UTType.jpeg.identifier, UTType.image.identifier] {
                if provider.hasItemConformingToTypeIdentifier(type) {
                    handled = true
                    provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                        guard let data else { return }
                        Task { @MainActor in self.addImage(data: data) }
                    }
                    break
                }
            }
        }
        return handled
    }

    /// 클립보드에서 이미지(또는 이미지 파일)를 읽어 첨부한다.
    @discardableResult
    func pasteFromClipboard() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            var added = false
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard ["png", "jpg", "jpeg", "gif", "webp", "tiff", "tif", "bmp", "heic", "heif"].contains(ext),
                      let data = try? Data(contentsOf: url) else { continue }
                addImage(data: data, suggestedName: url.lastPathComponent)
                added = true
            }
            if added { return true }
        }
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage], !images.isEmpty {
            var added = false
            for image in images {
                guard let tiff = image.tiffRepresentation, let normalized = Self.normalizedImageData(from: tiff) else { continue }
                attachments.append(FeedbackAttachment(data: normalized.0, name: "paste-\(Int(Date().timeIntervalSince1970)).\(normalized.1)"))
                added = true
                if attachments.count >= Self.maxAttachments { break }
            }
            if case .failure = state { state = .idle }
            return added
        }
        return false
    }

    func remove(_ attachment: FeedbackAttachment) {
        attachments.removeAll { $0.id == attachment.id }
    }

    func resetForNewSession() {
        switch state {
        case .mailComposerOpened, .mailtoFallback:
            // 메일 작성 창으로 넘긴 뒤 다시 열면 새 요청으로 시작
            explanation = ""
            attachments = []
            state = .idle
        case .copied, .failure:
            state = .idle
        default:
            break
        }
    }

    // MARK: 제출 (메일)

    func submit() {
        let trimmed = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            state = .failure("상황을 설명해 주세요. (이미지 첨부만도 가능합니다)")
            return
        }
        state = .submitting

        let subject = mailSubject(from: trimmed)
        let body = mailBody(text: trimmed)
        let files: [URL]
        do {
            files = try writeAttachmentFiles()
        } catch {
            state = .failure("첨부 이미지를 준비하지 못했습니다: \(error.localizedDescription)")
            return
        }

        // 1순위: 메일 앱 작성 창(받는 사람·제목·본문·첨부 자동 채움)
        if let service = NSSharingService(named: .composeEmail) {
            service.recipients = [Self.recipient]
            service.subject = subject
            let items: [Any] = [body as NSString] + files.map { $0 as NSURL }
            if service.canPerform(withItems: items) {
                service.perform(withItems: items)
                state = .mailComposerOpened
                return
            }
        }

        // 2순위: 기본 메일 앱 mailto 링크(첨부 불가 → 첨부 파일을 Finder로 보여줌)
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.recipient
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        if let url = components.url, NSWorkspace.shared.open(url) {
            if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
            state = .mailtoFallback(!files.isEmpty)
        } else {
            copyToClipboard()
            state = .failure("메일 앱을 열 수 없습니다. 내용을 클립보드에 복사했으니 \(Self.recipient) 로 직접 보내 주세요.")
        }
    }

    /// 메일 앱을 쓸 수 없을 때를 위해 받는 사람·제목·본문을 클립보드에 복사한다.
    func copyToClipboard() {
        let trimmed = explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = "받는 사람: \(Self.recipient)\n제목: \(mailSubject(from: trimmed))\n\n\(mailBody(text: trimmed))"
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        state = .copied
    }

    private func mailSubject(from text: String) -> String {
        let firstLine = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? ""
        let base = firstLine.isEmpty ? "개선 요청" : String(firstLine.prefix(70))
        return "[매묵 영상 검수 도우미] \(base)"
    }

    private func mailBody(text: String) -> String {
        var body = "■ 상황 설명\n\n\(text.isEmpty ? "(이미지 첨부만 포함)" : text)\n"
        if !attachments.isEmpty {
            body += "\n■ 첨부 화면: \(attachments.count)장\n"
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        body += "\n---\n- 앱 버전: v\(appVersion) (빌드 \(appBuild))\n- macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)\n- 작성 시각: \(df.string(from: Date()))\n"
        return body
    }

    /// 첨부 이미지를 캐시 폴더에 파일로 저장해 메일 첨부로 넘긴다.
    private func writeAttachmentFiles() throws -> [URL] {
        guard !attachments.isEmpty else { return [] }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.hcc.MaeMook/feedback/\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return try attachments.enumerated().map { index, attachment in
            let ext = attachment.name.hasSuffix(".jpg") || attachment.name.hasSuffix(".jpeg") ? "jpg" : "png"
            let url = base.appendingPathComponent("screenshot-\(index + 1).\(ext)")
            try attachment.data.write(to: url)
            return url
        }
    }

    // MARK: 이미지 정규화

    /// 임의 이미지 바이트 → (최종 데이터, 확장자). 최대 변 1920px로 축소, PNG 3MB 초과 시 JPEG 전환.
    private static func normalizedImageData(from data: Data) -> (Data, String)? {
        guard let image = NSImage(data: data),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        guard width > 0, height > 0 else { return nil }

        let scale = min(1.0, maxEdge / max(width, height))
        let targetSize = CGSize(width: max(1, floor(width * scale)), height: max(1, floor(height * scale)))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(targetSize.width), pixelsHigh: Int(targetSize.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = targetSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: targetSize))
        NSGraphicsContext.restoreGraphicsState()

        if let png = rep.representation(using: .png, properties: [:]), png.count <= 3_000_000 {
            return (png, "png")
        }
        if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            return (jpeg, "jpg")
        }
        return rep.representation(using: .png, properties: [:]).map { ($0, "png") }
    }
}

// MARK: - ⌘V 붙여넣기를 받아내는 NSView

final class FeedbackPasteCatcherView: NSView {
    var onPaste: (() -> Bool)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            return onPaste?() ?? false
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct FeedbackPasteCatcher: NSViewRepresentable {
    var onPaste: () -> Bool

    func makeNSView(context: Context) -> FeedbackPasteCatcherView {
        let view = FeedbackPasteCatcherView()
        view.onPaste = onPaste
        return view
    }

    func updateNSView(_ nsView: FeedbackPasteCatcherView, context: Context) {
        nsView.onPaste = onPaste
    }
}

// MARK: - 개선 요청 시트

struct FeedbackSheet: View {
    @ObservedObject var model: FeedbackModel
    @Environment(\.dismiss) private var dismiss
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            descriptionEditor
            attachmentWell
            footer
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { model.resetForNewSession() }
    }

    private var header: some View {
        HStack {
            Image(systemName: "lightbulb.fill")
                .foregroundStyle(.yellow)
                .uiFont(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("개선 요청 · 버그 신고").uiFont(.headline)
                Text("입력한 내용과 첨부 화면이 메일(\(FeedbackModel.recipient))로 보내집니다. 보내기 전에 메일 앱에서 확인할 수 있습니다.")
                    .uiFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
        }
    }

    private var descriptionEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("상황을 설명해주세요").uiFont(.caption.weight(.semibold))
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.explanation)
                    .uiFont(.body)
                    .frame(minHeight: 140, maxHeight: 200)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                if model.explanation.isEmpty {
                    Text("어떤 상황에서 무엇이 어떻게 되었는지 자유롭게 적어주세요.\n(예: 기도문 자막 구간에서 자막이 깨져 보입니다…)")
                        .uiFont(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 12)
                        .padding(.leading, 12)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var attachmentWell: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("첨부 화면").uiFont(.caption.weight(.semibold))
                Text("드래그 & 드롭 · 이미지를 클릭한 뒤 ⌘V · 클립보드 붙여넣기")
                    .uiFont(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("클립보드 붙여넣기") {
                    if !model.pasteFromClipboard() {
                        if case .idle = model.state {
                            model.state = .failure("클립보드에 붙여넣을 이미지가 없습니다. 스크린샷(⇧⌘4/⇧⌘5) 후 다시 시도해 주세요.")
                        }
                    }
                }
                .controlSize(.small)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                    .foregroundStyle(isDropTargeted ? Color.blue : Color.secondary.opacity(0.4))
                    .background(RoundedRectangle(cornerRadius: 8).fill(isDropTargeted ? Color.blue.opacity(0.08) : Color.clear))

                if model.attachments.isEmpty {
                    FeedbackPasteCatcher { model.pasteFromClipboard() }
                        .frame(maxWidth: .infinity)
                    VStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("여기에 스크린샷을 끌어다 놓거나\n⌘V로 붙여넣으세요")
                            .uiFont(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .allowsHitTesting(false)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.attachments) { attachment in
                                thumbnail(for: attachment)
                            }
                            FeedbackPasteCatcher { model.pasteFromClipboard() }
                                .frame(width: 44, height: 84)
                        }
                        .padding(8)
                    }
                }
            }
            .frame(height: model.attachments.isEmpty ? 110 : 100)
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
                model.addImages(from: providers)
            }
        }
    }

    private func thumbnail(for attachment: FeedbackAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = NSImage(data: attachment.data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.gray.opacity(0.3)
                }
            }
            .frame(width: 110, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))

            Button {
                model.remove(attachment)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .padding(4)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            switch model.state {
            case .submitting:
                ProgressView().controlSize(.small)
                Text("메일을 준비하는 중…").uiFont(.caption).foregroundStyle(.secondary)
            case .mailComposerOpened:
                Label("메일 작성 창이 열렸습니다. 내용을 확인하고 ‘보내기’를 눌러 주세요.", systemImage: "envelope.badge")
                    .uiFont(.caption).foregroundStyle(.green)
                    .lineLimit(2)
            case .mailtoFallback(let hasAttachments):
                Label(hasAttachments
                      ? "메일 앱이 열렸습니다. Finder에 표시된 첨부 이미지를 메일에 끌어다 넣고 보내 주세요."
                      : "메일 앱이 열렸습니다. 내용을 확인하고 보내 주세요.",
                      systemImage: "envelope")
                    .uiFont(.caption).foregroundStyle(.secondary)
                    .lineLimit(3)
            case .copied:
                Label("받는 사람·제목·본문을 복사했습니다. \(FeedbackModel.recipient) 로 보내 주세요.", systemImage: "doc.on.doc")
                    .uiFont(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
            case .failure(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .uiFont(.caption).foregroundStyle(.red)
                    .lineLimit(3)
            case .idle:
                EmptyView()
            }
            Spacer()
            Button("내용 복사") { model.copyToClipboard() }
                .help("메일 앱을 쓰지 않는 경우, 내용을 복사해 다른 메일로 보낼 수 있습니다.")
                .disabled(model.state == .submitting)
            Button("취소", role: .cancel) { dismiss() }
                .disabled(model.state == .submitting)
            Button {
                model.submit()
            } label: {
                Label("메일로 보내기", systemImage: "paperplane.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.state == .submitting)
            .keyboardShortcut(.return, modifiers: .command)
        }
    }
}
