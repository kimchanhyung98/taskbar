import Foundation

enum TaskbarCombineMode: String, CaseIterable, Codable {
    case always
    case whenFull
    case never
}

enum TaskbarAlignment: String, CaseIterable, Codable {
    case left
    case center
}

enum TaskbarTheme: String, CaseIterable, Identifiable, Codable {
    case recommended
    case windows10
    case windows11

    var id: String { rawValue }

    static let `default` = TaskbarTheme.recommended

}
