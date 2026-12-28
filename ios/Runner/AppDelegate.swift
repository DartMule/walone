import AVKit
import CoreLocation
import NetworkExtension
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let wifi = WifiReader()
  private var widgets: WidgetBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    engineBridge.applicationRegistrar.register(
      AudioRouteFactory(), withId: "dev.soyjanks.walone/airplay"
    )
    VkRouteBridge.register(engineBridge.applicationRegistrar.messenger())
    widgets = WidgetBridge(messenger: engineBridge.applicationRegistrar.messenger())
    let wifiChannel = FlutterMethodChannel(
      name: "dev.soyjanks.walone/wifi",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    wifiChannel.setMethodCallHandler { [wifi] call, result in
      guard call.method == "ssid" else {
        result(FlutterMethodNotImplemented)
        return
      }
      wifi.read(request: call.arguments as? Bool == true, result: result)
    }

    let share = FlutterMethodChannel(
      name: "dev.soyjanks.walone/share",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    share.setMethodCallHandler { call, result in
      guard call.method == "directory" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.dev.soyjanks.walone"
      )?.appendingPathComponent("Incoming").path)
    }

    let storage = FlutterMethodChannel(
      name: "dev.soyjanks.walone/storage",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    storage.setMethodCallHandler { call, result in
      guard call.method == "availableBytes", let path = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
      result(attributes?[.systemFreeSize] as? NSNumber)
    }
  }
}

private final class WifiReader: NSObject, CLLocationManagerDelegate {
  private lazy var location = CLLocationManager()
  private var pending: FlutterResult?

  func read(request: Bool, result: @escaping FlutterResult) {
    if request && location.authorizationStatus == .notDetermined && pending == nil {
      pending = result
      location.delegate = self
      location.requestWhenInUseAuthorization()
      return
    }
    guard location.authorizationStatus == .authorizedAlways ||
            location.authorizationStatus == .authorizedWhenInUse else {
      result(nil)
      return
    }
    NEHotspotNetwork.fetchCurrent { network in result(network?.ssid) }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard manager.authorizationStatus != .notDetermined, let result = pending else { return }
    pending = nil
    read(request: false, result: result)
  }
}

private final class AudioRouteFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    AudioRouteButton(frame: frame, dark: args as? Bool == true)
  }
}

private final class AudioRouteButton: NSObject, FlutterPlatformView {
  private let picker: AVRoutePickerView

  init(frame: CGRect, dark: Bool) {
    picker = AVRoutePickerView(frame: frame)
    picker.overrideUserInterfaceStyle = dark ? .dark : .light
    picker.prioritizesVideoDevices = false
    picker.tintColor = .label
    picker.activeTintColor = .systemBlue
    picker.accessibilityIdentifier = "walone.airplay"
    super.init()
    #if targetEnvironment(simulator)
    picker.delegate = self
    #endif
  }

  func view() -> UIView { picker }
}

#if targetEnvironment(simulator)
extension AudioRouteButton: AVRoutePickerViewDelegate {
  func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
    NSLog("Walone: AirPlay route picker requested")
  }
}
#endif
