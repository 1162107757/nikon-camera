import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var phonePhotoPrint: PhonePhotoPrint?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ExternalOpenFiles") {
      ExternalOpenFiles.shared.bind(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PhonePhotoPrint") {
      phonePhotoPrint = PhonePhotoPrint(registrar: registrar)
    }
  }

  override func application(_ app: UIApplication, open url: URL,
                           options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
    if url.isFileURL { ExternalOpenFiles.shared.receive([url]); return true }
    return super.application(app, open: url, options: options)
  }
}
