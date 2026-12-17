import Foundation
@testable import elfhub

func httpError(_ statusCode: Int, body: String = "") -> LanguageModelProviderError {
    .httpError(statusCode: statusCode, body: body)
}
