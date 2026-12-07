import Foundation

/// 파일·디렉터리의 내용·이름·삭제·속성 변경을 감시하고 기본 0.3초 대기 후 메인 큐에서 통지.
///
/// 재사용된 파일 서술자를 잘못 닫지 않도록 source 취소 핸들러에서만 close. stop은 반복 호출 가능.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private let debounceInterval: TimeInterval
    private let onChange: () -> Void

    /// 경로가 없거나 열 수 없으면 nil 반환. 변경 콜백은 메인 큐에서 실행.
    init?(path: String, debounce: TimeInterval = 0.3, onChange: @escaping () -> Void) {
        self.debounceInterval = debounce
        self.onChange = onChange

        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: .main
        )
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.scheduleChange() }
        source.resume()
        self.source = source
    }

    /// 같은 감시 대상의 연속 이벤트를 마지막 변경 이후 한 번의 콜백으로 병합.
    private func scheduleChange() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.source != nil else { return }
            self.onChange()
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }

    /// 대기 중인 통지부터 취소하고 파일 감시 종료. 파일 서술자는 취소 핸들러에서 해제.
    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        source?.cancel()
        source = nil
    }

    deinit {
        debounceWorkItem?.cancel()
        source?.cancel()
    }
}
