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
