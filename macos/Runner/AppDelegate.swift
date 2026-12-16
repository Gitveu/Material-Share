import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  private var notificationChannel: FlutterMethodChannel?

  func configureNotificationsChannel(messenger: FlutterBinaryMessenger) {
    let center = UNUserNotificationCenter.current()
    center.delegate = self

    let channel = FlutterMethodChannel(
      name: "dev.materialshare.app/notifications",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "requestPermissions" {
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
          if let error = error {
            NSLog("MaterialShare UNUserNotificationCenter requestAuthorization error: \(error)")
          }
          DispatchQueue.main.async {
            result(granted)
          }
        }
        return
      }

      guard call.method == "show",
            let args = call.arguments as? [String: Any],
            let id = args["id"] as? Int,
            let title = args["title"] as? String,
            let body = args["body"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }

      let actionLabel = args["actionLabel"] as? String
      self?.deliverUserNotification(
        id: id,
        title: title,
        body: body,
        actionLabel: actionLabel,
        result: result
      )
    }
    notificationChannel = channel
  }

  private func deliverUserNotification(
    id: Int,
    title: String,
    body: String,
    actionLabel: String?,
    result: @escaping FlutterResult
  ) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      let enqueue = {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["id": id]

        if let label = actionLabel, !label.isEmpty {
          let catId = "ms_action_\(label.hashValue)"
          let action = UNNotificationAction(
            identifier: "ACTION_BTN",
            title: label,
            options: [.foreground]
          )
          let category = UNNotificationCategory(
            identifier: catId,
            actions: [action],
            intentIdentifiers: [],
            options: []
          )
          center.setNotificationCategories([category])
          content.categoryIdentifier = catId
        }

        let req = UNNotificationRequest(
          identifier: "ms_\(id)",
          content: content,
          trigger: nil
        )
        center.add(req) { err in
          DispatchQueue.main.async {
            if let err = err {
              NSLog("MaterialShare UNUserNotificationCenter add error: \(err)")
              result(false)
            } else {
              result(true)
            }
          }
        }
      }

      switch settings.authorizationStatus {
      case .authorized, .provisional:
        enqueue()
      case .notDetermined:
        center.requestAuthorization(options: [.alert, .sound]) { granted, err in
          if let err = err {
            NSLog("MaterialShare requestAuthorization error: \(err)")
          }
          if granted {
            enqueue()
          } else {
            DispatchQueue.main.async { result(false) }
          }
        }
      default:
        NSLog("MaterialShare notification authorization denied/restricted: \(settings.authorizationStatus.rawValue)")
        DispatchQueue.main.async { result(false) }
      }
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(macOS 11.0, *) {
      completionHandler([.banner, .list, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let id = response.notification.request.content.userInfo["id"] as? Int {
      let kind = response.actionIdentifier == "ACTION_BTN" ? "button" : "click"
      DispatchQueue.main.async { [weak self] in
        self?.notificationChannel?.invokeMethod("onAction", arguments: ["id": id, "kind": kind])
      }
    }
    completionHandler()
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag, let window = mainFlutterWindow {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
