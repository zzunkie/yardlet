import Foundation

extension NSNumber {
    var isJSONBoolean: Bool {
        #if canImport(Darwin)
        CFGetTypeID(self) == CFBooleanGetTypeID()
        #else
        String(cString: objCType) == "c"
        #endif
    }

    var isJSONFloat: Bool {
        #if canImport(Darwin)
        CFNumberIsFloatType(self)
        #else
        ["d", "f"].contains(String(cString: objCType))
        #endif
    }
}
