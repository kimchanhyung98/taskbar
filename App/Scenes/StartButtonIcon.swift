import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 시작 버튼과 선택 화면이 같은 렌더러를 사용해 아이콘 선택 결과 일치.
struct StartButtonIcon: View {
    let key: String
    var png: Data? = nil

    /// 선택 목록과 구성 적용 안내에서 같은 아이콘 이름 사용.
    static func title(for key: String) -> String {
        switch key {
        case AppSettingsStore.defaultStartIcon: return String(localized: "Default Icon")
        case "win10": return "Windows 10"
        case "win11": return "Windows 11"
        case "launchpad": return "Launchpad"
        case "grid": return String(localized: "App Grid")
        case "apps": return String(localized: "Applications")
        case "apple": return String(localized: "Apple Menu")
        case "menu": return String(localized: "Menu")
        case "png": return String(localized: "Custom PNG")
        default: return String(localized: "Taskbar Logo")
        }
    }

    var body: some View {
        Group {
            if key == "png", let png, let image = NSImage(data: png) {
                Image(nsImage: image).resizable().scaledToFit()
            } else if key == AppSettingsStore.defaultStartIcon {
                Image("StartMenuIcon").renderingMode(.original).resizable().scaledToFit()
            } else if key == "win10" || key == "win11" {
                Canvas { context, size in
                    let gap = size.width * 0.065
                    let side = (size.width - gap) / 2
                    for row in 0..<2 {
                        for column in 0..<2 {
                            var path = Path()
                            let x = CGFloat(column) * (side + gap)
                            let y = CGFloat(row) * (side + gap)
                            if key == "win10" {
                                let inset = size.width * 0.13
                                let leftInset = inset * (1 - x / size.width)
                                let rightInset = inset * (1 - (x + side) / size.width)
                                path.move(to: CGPoint(x: x, y: row == 0 ? leftInset : y))
                                path.addLine(to: CGPoint(x: x + side, y: row == 0 ? rightInset : y))
                                path.addLine(
                                    to: CGPoint(x: x + side, y: row == 0 ? y + side : size.height - rightInset)
                                )
                                path.addLine(to: CGPoint(x: x, y: row == 0 ? y + side : size.height - leftInset))
                                path.closeSubpath()
                            } else {
                                path.addRect(CGRect(x: x, y: y, width: side, height: side))
                            }
                            context.fill(path, with: .foreground)
                        }
                    }
                }
            } else if key == "launchpad",
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.launchpad.launcher")
            {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
            } else if key == "apps",
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.apps.launcher")
            {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
            } else if key == "apple" {
                Text(verbatim: "\u{F8FF}").font(.system(size: 25)).minimumScaleFactor(0.5)
            } else if ["launchpad", "apps", "grid", "menu"].contains(key) {
                Image(systemName: key == "menu" ? "line.3.horizontal" : "square.grid.3x3.fill").resizable()
                    .scaledToFit()
            } else {
                Image("MenuBarIcon").renderingMode(.template).resizable().scaledToFit()
            }
        }.foregroundStyle(.primary)
    }
}

struct StartIconPicker: View {
    @ObservedObject var store: AppSettingsStore
    @State private var error = false
    @State private var hoveredIcon: String?
    // 설치되지 않은 시스템 앱은 선택 목록에서 제외. 가용성 조회는 프로세스당 한 번 수행.
    private static let options = AppSettingsStore.builtInStartIcons.filter { key in
        switch key {
        case "launchpad":
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.launchpad.launcher") != nil
        case "apps":
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.apps.launcher") != nil
        default:
            return true
        }
    }

    // 다른 macOS에서 가져온 선택값은 보존하고 현재 표시되는 대체 아이콘에 선택 표시.
    private var selectedIcon: String {
        if ["launchpad", "apps"].contains(store.startIcon), !Self.options.contains(store.startIcon) { return "grid" }
        return store.startIcon
    }

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: max(9, Self.options.count + 1)),
                spacing: 6
            ) {
                ForEach(Self.options, id: \.self) { key in choice(key, title: StartButtonIcon.title(for: key)) }
                if store.startIconPNG != nil { choice("png", title: StartButtonIcon.title(for: "png")) }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            SettingsDivider()
            SettingsBanner {
                Text(String(format: String(localized: "Selected: %@"), StartButtonIcon.title(for: selectedIcon)))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Choose PNG…", action: choosePNG).buttonStyle(SettingsButtonStyle(small: true))
            }
        }
        .alert(String(localized: "Couldn’t Open PNG"), isPresented: $error) {
            Button("OK") {}
        } message: {
            Text("Choose a PNG image smaller than 5 MB and 8192 pixels per side.")
        }
    }

    private func choice(_ key: String, title: String) -> some View {
        let selected = selectedIcon == key
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            store.setStartIcon(key)
        } label: {
            StartButtonIcon(key: key, png: store.startIconPNG).frame(width: 18, height: 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity).aspectRatio(1, contentMode: .fit)
                .background(shape.fill(selected ? SettingsPalette.card : SettingsPalette.content))
                .overlay(
                    shape.strokeBorder(
                        selected
                            ? SettingsPalette.ink
                            : hoveredIcon == key ? SettingsPalette.borderStrong : SettingsPalette.hairline,
                        lineWidth: 1.5
                    )
                )
                .contentShape(shape)
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            if inside {
                hoveredIcon = key
            } else if hoveredIcon == key {
                hoveredIcon = nil
            }
        }
    }

    /// 파일 경로 대신 제한 크기로 디코딩한 PNG 복사본 저장. 원본 이동·삭제 후에도 사용 가능.
    private func choosePNG() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= StartIconPNG.maximumBytes else {
                error = true
                return
            }
            let data = try Data(contentsOf: url)
            let png = try StartIconPNG.normalized(data)
            store.setStartIcon("png", png: png)
        } catch { self.error = true }
    }
}
