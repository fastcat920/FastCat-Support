import Foundation

/// Never forward visitor credentials to a redirect on a different origin.
final class FastCatRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let origin: URL
  init(origin: URL) { self.origin = origin }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    func port(_ url: URL) -> Int { url.port ?? (url.scheme == "https" ? 443 : 80) }
    guard let url = request.url, url.scheme == origin.scheme, url.host == origin.host,
      port(url) == port(origin)
    else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}
