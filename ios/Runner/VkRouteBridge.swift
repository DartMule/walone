import Flutter
import Network
import WebKit

final class VkRouteBridge: NSObject {
  private var monitor: NWPathMonitor?
  private var channel: FlutterMethodChannel?
  #if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
  private var testAnchor: SecCertificate?
  #endif

  private func watch() {
    let observer = NWPathMonitor()
    monitor = observer
    var previous: NWPath?
    observer.pathUpdateHandler = { [weak self, weak observer] path in
      guard let self, let observer, self.monitor === observer else { return }
      if let previous, previous != path { self.changed() }
      previous = path
    }
    observer.start(queue: .main)
  }

  private func changed() {
    if let owner { channel?.invokeMethod("vkNetworkChanged", arguments: Int(owner)) }
  }

  deinit { monitor?.cancel() }

  private var view: WKWebView?
  private var owner: UInt16?

  static func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "dev.soyjanks.walone/vk_route", binaryMessenger: messenger)
    let bridge = VkRouteBridge()
    bridge.channel = channel
    channel.setMethodCallHandler { call, result in
      bridge.handle(call, result)
    }
  }

  private func interfaces() -> [Int32] {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0, let first else { return [] }
    defer { freeifaddrs(first) }
    var indices = [Int32]()
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let item = entry.pointee
      guard item.ifa_addr?.pointee.sa_family == UInt8(AF_INET),
            item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING)
      else { continue }
      let name = String(cString: item.ifa_name)
      guard name.range(of: #"^(en|pdp_ip)[0-9]+$"#, options: .regularExpression) != nil
      else { continue }
      let index = Int32(if_nametoindex(item.ifa_name))
      if index > 0 && !indices.contains(index) { indices.append(index) }
    }
    return indices
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "vkInterfaces":
      result(interfaces())
    case "vkRelay":
      guard let args = call.arguments as? [String: Any],
            let port = args["port"] as? Int32, let index = args["index"] as? Int32,
            interfaces().contains(index), let address = args["address"] as? String,
            let confirm = args["confirm"] as? Bool else { result(0); return }
      if let testPort = args["testPort"] as? Int32 {
        #if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
        result(walone_vk_test_relay(port, index, testPort))
        #else
        result(0)
        #endif
        return
      }
      result(walone_vk_relay(port, index, address, confirm ? 1 : 0))
    case "vkProxy":
      guard owner == nil, let port = call.arguments as? UInt16, port > 0,
            let endpoint = NWEndpoint.Port(rawValue: port) else { result(false); return }
      var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: endpoint))
      proxy.allowFailover = false
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      config.websiteDataStore.proxyConfigurations = [proxy]
      view = WKWebView(frame: .zero, configuration: config)
      owner = port
      watch()
      result(true)
    case "vkProbe":
      var suffix = ""
      #if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
      suffix = "(?:route-test[.])?"
      #endif
      guard let view, let args = call.arguments as? [String: Any],
            let port = args["port"] as? UInt16, owner == port,
            let text = args["url"] as? String,
            text.range(of: "^https://[a-f0-9-]{36}[.]\(suffix)invalid/$", options: .regularExpression) != nil,
            let url = URL(string: text) else {
        result(FlutterError(code: "vk_route", message: "Invalid probe", details: nil))
        return
      }
      #if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
      if let anchor = args["anchor"] as? FlutterStandardTypedData {
        testAnchor = SecCertificateCreateWithData(nil, anchor.data as CFData)
        view.navigationDelegate = self
      }
      #endif
      view.load(URLRequest(url: url))
      result(nil)
    case "vkClose":
      if let port = call.arguments as? UInt16, owner == port {
        monitor?.cancel()
        monitor = nil
        #if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
        testAnchor = nil
        #endif
        view?.stopLoading()
        view = nil
        owner = nil
      }
      result(nil)
    #if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
    case "vkTestTitle":
      result(view?.title)
    case "vkTestChange":
      changed()
      result(nil)
    #endif
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

#if WALONE_ROUTE_TESTS && targetEnvironment(simulator)
extension VkRouteBridge: WKNavigationDelegate {
  func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
               completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    let space = challenge.protectionSpace
    guard space.host.hasSuffix(".route-test.invalid"), let testAnchor,
          let trust = space.serverTrust,
          let chain = SecTrustCopyCertificateChain(trust) else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    // Проверяем цепочку отдельно, сохраняя исходный объект доверия WebKit.
    var validation: SecTrust?
    let policy = SecPolicyCreateSSL(true, space.host as CFString)
    guard SecTrustCreateWithCertificates(chain, policy, &validation) == errSecSuccess,
          let validation,
          SecTrustSetAnchorCertificates(validation, [testAnchor] as CFArray) == errSecSuccess,
          SecTrustSetAnchorCertificatesOnly(validation, true) == errSecSuccess,
          SecTrustEvaluateWithError(validation, nil) else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
}
#endif
