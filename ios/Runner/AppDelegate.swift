import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, AVAudioPlayerDelegate {
  private var notificationPlayer: AVAudioPlayer?
  private var playbackResult: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MotorPoolNotificationSound") else {
      return
    }
    let assetKey = registrar.lookupKey(forAsset: "assets/audio/mixkit-elevator-tone-2863.wav")
    let channel = FlutterMethodChannel(
      name: "cpsumotorpooldriverapp/notification_sounds",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "play" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self, let path = Bundle.main.path(forResource: assetKey, ofType: nil) else {
        result(FlutterError(code: "SOUND_UNAVAILABLE", message: "Notification sound is unavailable.", details: nil))
        return
      }

      guard self.notificationPlayer == nil else {
        result(FlutterError(code: "SOUND_BUSY", message: "A notification is already playing.", details: nil))
        return
      }
      let arguments = call.arguments as? [String: Any]
      let volume = (arguments?["volume"] as? NSNumber)?.floatValue ?? 0.6
      do {
        try AVAudioSession.sharedInstance().setCategory(.ambient)
        let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
        player.delegate = self
        player.volume = min(max(volume, 0), 1)
        guard player.play() else {
          result(FlutterError(code: "SOUND_UNAVAILABLE", message: "Unable to play the notification sound.", details: nil))
          return
        }
        self.notificationPlayer = player
        self.playbackResult = result
      } catch {
        result(FlutterError(code: "SOUND_UNAVAILABLE", message: "Unable to play the notification sound.", details: nil))
      }
    }
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    finishNotificationPlayback(player, success: flag)
  }

  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    finishNotificationPlayback(player, success: false)
  }

  private func finishNotificationPlayback(_ player: AVAudioPlayer, success: Bool) {
    guard notificationPlayer === player else { return }
    let result = playbackResult
    notificationPlayer = nil
    playbackResult = nil
    if success {
      result?(nil)
    } else {
      result?(FlutterError(code: "SOUND_UNAVAILABLE", message: "Unable to play the notification sound.", details: nil))
    }
  }
}
