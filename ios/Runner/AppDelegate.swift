import Flutter
import UIKit

enum MekaarPrivacyShield {
  private static let overlayTag = 994_201

  static func show(in window: UIWindow?) {
    guard let window else { return }
    if window.viewWithTag(overlayTag) != nil { return }

    let blurEffect = UIBlurEffect(style: .systemMaterial)
    let overlayView = UIVisualEffectView(effect: blurEffect)
    overlayView.frame = window.bounds
    overlayView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    overlayView.tag = overlayTag
    overlayView.isAccessibilityElement = true
    overlayView.accessibilityLabel = "Pratinjau aplikasi disembunyikan demi privasi"
    window.addSubview(overlayView)
  }

  static func hide(in window: UIWindow?) {
    window?.viewWithTag(overlayTag)?.removeFromSuperview()
  }
}

private final class ScreenCaptureStreamHandler: NSObject, FlutterStreamHandler {
  private var eventSink: FlutterEventSink?
  private var observer: NSObjectProtocol?

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    eventSink = events
    events(UIScreen.main.isCaptured)
    observer = NotificationCenter.default.addObserver(
      forName: UIScreen.capturedDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.eventSink?(UIScreen.main.isCaptured)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if let observer {
      NotificationCenter.default.removeObserver(observer)
    }
    observer = nil
    eventSink = nil
    return nil
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let captureHandler = ScreenCaptureStreamHandler()
  private var isSecureFlagEnabled = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func applicationWillResignActive(_ application: UIApplication) {
    MekaarPrivacyShield.show(in: window)
    super.applicationWillResignActive(application)
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    MekaarPrivacyShield.hide(in: window)
    super.applicationDidBecomeActive(application)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let captureRegistrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "MekaarScreenCapture"
    )
    let captureChannel = FlutterEventChannel(
      name: "com.mekaar.mekaar_chat/screen_capture",
      binaryMessenger: captureRegistrar.messenger()
    )
    captureChannel.setStreamHandler(captureHandler)

    let securityRegistrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "MekaarScreenSecurity"
    )
    let securityChannel = FlutterMethodChannel(
      name: "com.mekaar.mekaar_chat/security",
      binaryMessenger: securityRegistrar.messenger()
    )
    securityChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "enableSecureFlag":
        self?.isSecureFlagEnabled = true
        result(true)
      case "disableSecureFlag":
        self?.isSecureFlagEnabled = false
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
