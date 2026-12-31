import Foundation

package struct mhyError: LocalizedError {
    package let errorDescription: String?
    package init(_ message: String) { errorDescription = message }
}

