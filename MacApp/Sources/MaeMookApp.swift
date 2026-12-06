import AppKit
import SwiftUI

/// Finder '다음으로 열기'·gumto 명령 등 바깥에서 영상을 열 때 새 창을 띄우지 않고
/// 기존 창의 탭으로 추가한다. (SwiftUI onOpenURL 은 열 때마다 새 창을 만들고, 여러 파일 중 하나만 받는다.)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// ContentView 가 나타나면 model.addVideos 로 연결된다. 그 전에 들어온 파일은 모아 뒀다가 넘긴다.
    static var openHandler: (([URL]) -> Void)? {
        didSet { flushPending() }
    }
    private static var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.pendingURLs += urls
        Self.flushPending()
        Self.bringMainWindowToFront()
    }

    private static func flushPending() {
        guard let openHandler, !pendingURLs.isEmpty else { return }
        let urls = pendingURLs
        pendingURLs = []
        openHandler(urls)
    }

    /// 기존 메인 창을 앞으로. 외부 모니터를 뺀 뒤처럼 창이 화면 밖에 있으면 화면 가운데로 옮긴다.
    private static func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = NSApp.windows.first(where: { $0.title == "매묵 영상 검수 도우미" && $0.isVisible }) else { return }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }
}

@main
struct MaeMookApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var logger = AppLogger.shared
    @StateObject private var updater = UpdateChecker.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("매묵 영상 검수 도우미") {
            ContentView()
                .uiFont(.body)
                .environmentObject(model)
                .environmentObject(logger)
                .environmentObject(updater)
                .frame(minWidth: 1050, minHeight: 680)
                // 바깥에서 파일을 열면 새 창을 만들지 않고 이미 열린 이 창을 쓴다(창이 없을 때만 새로 만듦).
                // 파일 목록은 AppDelegate.application(_:open:) 이 받아 탭으로 추가한다.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .windowStyle(.titleBar)

        Window("분석 상태", id: "analysis-status") {
            AnalysisStatusView()
                .uiFont(.body)
                .environmentObject(model)
                .environmentObject(logger)
                .frame(minWidth: 560, minHeight: 360)
        }

        Window("에러 로그", id: "error-log") {
            ErrorLogView()
                .uiFont(.body)
                .environmentObject(logger)
                .frame(minWidth: 680, minHeight: 440)
        }

        Window("분석 결과 로그 (오탐 리포트)", id: "analysis-log") {
            AnalysisLogView()
                .uiFont(.body)
                .environmentObject(model)
                .frame(minWidth: 780, minHeight: 500)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("업데이트 확인…") {
                    updater.checkForUpdates(userInitiated: true)
                }
                Button("업데이트 배포 경로 설정…") {
                    updater.showSourceConfigSheet = true
                }
                Divider()
                Button("분석 결과 로그 (오탐 리포트)…") {
                    openWindow(id: "analysis-log")
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("에러 로그 보기…") {
                    openWindow(id: "error-log")
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                Divider()
                Button("개선 요청…") {
                    FeedbackModel.shared.showSheet = true
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .newItem) {
                Button("영상 추가…") { model.chooseVideo() }
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button("글자 크게") { UIScale.bigger() }
                    .keyboardShortcut("+", modifiers: .command)
                Button("글자 크게 (⌘=)") { UIScale.bigger() }
                    .keyboardShortcut("=", modifiers: .command)
                Button("글자 작게") { UIScale.smaller() }
                    .keyboardShortcut("-", modifiers: .command)
                Button("글자 기본 크기") { UIScale.reset() }
                    .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

