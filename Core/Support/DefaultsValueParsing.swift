import Foundation

/// UserDefaults의 NSNumber 브리징에서 숫자와 CFBoolean을 구분하고 비유한 값은 거부.
enum DefaultsValueParsing {
    /// 부울·문자열·누락·NaN·무한대는 제외하고 유한한 숫자만 반환.
    nonisolated static func finiteNumericValue(_ value: Any?) -> Double? {
        guard let value,
            CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID(),
            let number = value as? NSNumber
        else {
            return nil
        }
        let result = number.doubleValue
        return result.isFinite ? result : nil
    }

    /// 실제 CFBoolean만 허용해 숫자 0과 1을 부울과 구분.
    nonisolated static func strictBooleanValue(_ value: Any?) -> Bool? {
        guard let value,
            CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(),
            let number = value as? NSNumber
        else {
            return nil
        }
        return number.boolValue
    }
}
