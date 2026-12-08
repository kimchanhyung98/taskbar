import Combine
import Darwin
import Foundation

struct AppIconStamp: Equatable, Sendable {
    let bundleInode: UInt64
    let bundleChangeSeconds: Int
    let bundleChangeNanoseconds: Int
    let infoPlistExists: Bool
    let infoPlistInode: UInt64
    let infoPlistModificationSeconds: Int
    let infoPlistModificationNanoseconds: Int

    /// 번들 교체와 Info.plist 변경을 구분할 파일 상태 수집.
    static func stamp(atPath path: String) -> AppIconStamp? {
        var bundle = stat()
        guard stat(path, &bundle) == 0 else { return nil }
        var infoPlist = stat()
        let infoPlistExists = stat(path + "/Contents/Info.plist", &infoPlist) == 0
        return AppIconStamp(
            bundleInode: bundle.st_ino,
            bundleChangeSeconds: bundle.st_ctimespec.tv_sec,
            bundleChangeNanoseconds: bundle.st_ctimespec.tv_nsec,
            infoPlistExists: infoPlistExists,
            infoPlistInode: infoPlistExists ? infoPlist.st_ino : 0,
            infoPlistModificationSeconds: infoPlistExists ? infoPlist.st_mtimespec.tv_sec : 0,
            infoPlistModificationNanoseconds: infoPlistExists ? infoPlist.st_mtimespec.tv_nsec : 0
        )
    }
}

@MainActor
final class AppIconRevision: ObservableObject {
    static let shared = AppIconRevision()
    @Published private(set) var revision: Int = 0

    private init() {}

    func advance() {
        revision += 1
    }
}

/// 앱 활성화 시에만 아이콘 확인. 타이머와 5초 창 목록 조회에서는 실행하지 않음.
@MainActor
final class AppIconFreshnessChecker {
    struct Entry: Sendable {
        /// 캐시된 아이콘에 대응하는 번들 식별자.
        let key: String
        let path: String
        let stamp: AppIconStamp?
    }

    /// 응답 없는 네트워크 볼륨의 stat이 UI를 막지 않도록 별도 큐 사용.
    private let queue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).app-icon-freshness", qos: .utility)
    private let snapshot: @MainActor () -> [Entry]
    private let didCheck: @MainActor ([Entry]) -> Void
    private var isChecking = false
    private var needsAnotherCheck = false

    init(
        snapshot: @escaping @MainActor () -> [Entry],
        didCheck: @escaping @MainActor ([Entry]) -> Void
    ) {
        self.snapshot = snapshot
        self.didCheck = didCheck
    }

    /// 진행 중 요청을 한 번의 후속 확인으로 병합.
    func requestCheck() {
        guard !isChecking else {
            needsAnotherCheck = true
            return
        }
        let entries = snapshot()
        guard !entries.isEmpty else { return }
        isChecking = true
        queue.async {
            let checked = entries.map {
                Entry(key: $0.key, path: $0.path, stamp: AppIconStamp.stamp(atPath: $0.path))
            }
            DispatchQueue.main.async {
                self.didCheck(checked)
                self.isChecking = false
                if self.needsAnotherCheck {
                    self.needsAnotherCheck = false
                    self.requestCheck()
                }
            }
        }
    }
}
