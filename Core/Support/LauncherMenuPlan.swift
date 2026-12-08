import Foundation

enum LauncherMenuItemKind: Equatable {
    /// 열기는 미실행 상태에서만 표시하며 소속 항목 앞에 배치.
    case open
    /// 실행 중이고 실제 창이 있는 앱 아이콘의 메뉴 첫 항목. 개별 창 카드는 이 계획을 사용하지 않음.
    case windowList
    case show
    case hide
    /// 종료와 Option 강제 종료는 항상 마지막에 배치.
    case quit
    /// 호출자가 제공하는 고정·소속 관리 항목.
    case membership
}

enum LauncherMenuPlan {
    /// 앱 실행·숨김·창 유무에 맞는 명령을 구성하고 고정 여부 메뉴는 종료 명령 앞에 배치.
    static func itemKinds(
        isRunning: Bool,
        isHidden: Bool,
        hasWindows: Bool,
        hasMembership: Bool
    ) -> [LauncherMenuItemKind] {
        // 창 목록 → 동작 → 소속 → 종료 순서.
        var kinds: [LauncherMenuItemKind] = []
        if !isRunning { kinds.append(.open) }
        if isRunning && hasWindows { kinds.append(.windowList) }
        if isRunning { kinds.append(isHidden ? .show : .hide) }
        if hasMembership { kinds.append(.membership) }
        if isRunning { kinds.append(.quit) }
        return kinds
    }
}
