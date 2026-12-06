import AppKit
import Foundation

// gumto — 지정한 영상·폴더를 매묵 영상 검수 도우미 앱으로 열어 분석을 시작한다.
// 앱 창에 드래그앤드롭한 것과 같다(앱의 onOpenURL → addVideos).
//
// 빌드: MacApp/build.sh 가 앱 번들 안 Contents/MacOS/gumto 로 함께 빌드한다.
// 설치: sudo ln -sf "/Applications/매묵 영상 검수 도우미.app/Contents/MacOS/gumto" /usr/local/bin/gumto

let bundleID = "com.hcc.MaeMook"
let videoExts: Set<String> = ["mp4", "mov", "m4v"]

let usage = """
사용법: gumto <영상|폴더>...

지정한 영상(mp4/mov/m4v)을 매묵 영상 검수 도우미 앱으로 열어 분석합니다.
앱 창에 드래그앤드롭한 것과 같습니다. 폴더를 주면 그 안의 영상을 모두 엽니다.

예:  gumto ~/Downloads/261206매묵업로드
     gumto 12월9일_윤현준목사.mp4 12월10일_백명렬목사.mp4
"""

func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("-h") || args.contains("--help") {
    print(usage)
    exit(args.isEmpty ? 2 : 0)
}

// MARK: - 영상 목록

let fm = FileManager.default
var videos: [URL] = []
for path in args {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
        err("파일이 없습니다: \(path)"); exit(1)
    }
    if isDir.boolValue {
        let found = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { videoExts.contains($0.pathExtension.lowercased()) }
        if found.isEmpty { err("영상이 없는 폴더입니다: \(path)") }
        videos += found
    } else if videoExts.contains(url.pathExtension.lowercased()) {
        videos.append(url)
    } else {
        err("지원하지 않는 형식이라 건너뜁니다(mp4/mov/m4v만): \(path)")
    }
}
var seen = Set<String>()
videos = videos.filter { seen.insert($0.path).inserted }
guard !videos.isEmpty else { err("열 영상이 없습니다."); exit(1) }

// MARK: - 앱 찾기: 이미 실행 중인 앱 → 이 실행 파일이 들어 있는 앱 번들 → 설치된 앱
// 실행 중인 앱이 있으면 그쪽으로 보내야 한다. 다른 경로의 앱을 지정하면 두 번째 인스턴스가 떠서
// 작업 목록(session.json)을 서로 덮어쓴다.

func enclosingApp() -> URL? {
    let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}
let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
guard let appURL = running?.bundleURL ?? enclosingApp() ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
    err("매묵 영상 검수 도우미 앱을 찾을 수 없습니다."); exit(1)
}

// MARK: - 열기

// 앱의 AppDelegate.application(_:open:) 이 받아 기존 창에 탭으로 추가한다(새 창을 띄우지 않음).
let config = NSWorkspace.OpenConfiguration()
config.activates = true
let openError: Error? = await withCheckedContinuation { cont in
    NSWorkspace.shared.open(videos, withApplicationAt: appURL, configuration: config) { _, error in
        cont.resume(returning: error)
    }
}
if let openError {
    err("앱을 열지 못했습니다: \(openError.localizedDescription)"); exit(1)
}
// 다른 앱이 앞에 있으면 activates 만으로는 안 올라오는 경우가 있어 한 번 더 앞으로 가져온다.
NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate(options: [.activateAllWindows])
print("영상 \(videos.count)개를 매묵 영상 검수 도우미로 열었습니다. 앱에서 분석이 진행됩니다.")
for v in videos.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
    print("  - \(v.lastPathComponent)")
}
