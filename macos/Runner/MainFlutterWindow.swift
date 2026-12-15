import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private static let frameName = "MDViewerMainWindow"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let messenger = flutterViewController.engine.binaryMessenger
    IncomingFilesChannel.shared.attach(messenger: messenger)
    EditChannel.shared.attach(messenger: messenger)
    DefaultAppChannel.shared.attach(messenger: messenger)
    WindowChannel.shared.attach(window: self, messenger: messenger)

    configureTitleBar()
    configureFrame()

    super.awakeFromNib()
  }

  /// One unified row: traffic lights, then Flutter's title bar (52 pt tall,
  /// drawn by Flutter under the transparent native title bar).
  private func configureTitleBar() {
    title = "MDViewer"  // Still used by the Window menu and Mission Control.
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    styleMask.insert(.fullSizeContentView)
    // An empty unified toolbar makes the title bar 52 pt tall and centres
    // the traffic lights in it, like Finder and Safari.
    let toolbar = NSToolbar(identifier: "MDViewerToolbar")
    toolbar.showsBaselineSeparator = false
    toolbar.allowsUserCustomization = false
    self.toolbar = toolbar
    toolbarStyle = .unified
    titlebarSeparatorStyle = .none
  }

  // MARK: - Title-bar clicks

  /// The view that received a mouse-down rerouted by `sendEvent`; its drags
  /// and mouse-up go to the same view, as AppKit's own tracking would do.
  private var reroutedMouseTarget: NSView?

  /// On macOS 15 and earlier the (empty) unified toolbar and the title bar
  /// claim clicks in the top strip, so Flutter's title-bar buttons, which are
  /// drawn underneath, never see them. Newer macOS already sends these clicks
  /// to the content view. Mouse buttons that AppKit would deliver to the title
  /// bar or toolbar (but not to the traffic lights) go to the Flutter view
  /// instead; Flutter's title bar then handles buttons, dragging and zooming.
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      if let target = rerouteTarget(at: event.locationInWindow) {
        // Like native toolbar items, title-bar buttons act on the first
        // click in an inactive window; activate it as AppKit would.
        if !isKeyWindow {
          NSApp.activate(ignoringOtherApps: true)
          makeKeyAndOrderFront(nil)
        }
        reroutedMouseTarget = target
        deliver(event, to: target)
        return
      }
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      if let target = reroutedMouseTarget {
        deliver(event, to: target)
        return
      }
    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      if let target = reroutedMouseTarget {
        reroutedMouseTarget = nil
        deliver(event, to: target)
        return
      }
    default:
      break
    }
    super.sendEvent(event)
  }

  /// The content-view target for a click AppKit would route to the title bar
  /// or toolbar, or nil to leave the click to AppKit: when the content view
  /// already gets it, or when it hits a control such as the traffic lights.
  func rerouteTarget(at locationInWindow: NSPoint) -> NSView? {
    guard let content = contentView, let frameView = content.superview else { return nil }
    guard let hit = frameView.hitTest(frameView.convert(locationInWindow, from: nil)) else { return nil }
    if hit === content || hit.isDescendant(of: content) { return nil }
    var view: NSView? = hit
    while let current = view {
      if current is NSControl { return nil }
      view = current.superview
    }
    let point = content.convert(locationInWindow, from: nil)
    guard content.bounds.contains(point) else { return nil }
    return content.hitTest(point)
  }

  private func deliver(_ event: NSEvent, to target: NSView) {
    switch event.type {
    case .leftMouseDown: target.mouseDown(with: event)
    case .leftMouseDragged: target.mouseDragged(with: event)
    case .leftMouseUp: target.mouseUp(with: event)
    case .rightMouseDown: target.rightMouseDown(with: event)
    case .rightMouseDragged: target.rightMouseDragged(with: event)
    case .rightMouseUp: target.rightMouseUp(with: event)
    case .otherMouseDown: target.otherMouseDown(with: event)
    case .otherMouseDragged: target.otherMouseDragged(with: event)
    case .otherMouseUp: target.otherMouseUp(with: event)
    default: break
    }
  }

  /// Restores the saved size and position, or opens 1280x820 centred.
  private func configureFrame() {
    contentMinSize = NSSize(width: 480, height: 360)
    let restored = setFrameUsingName(MainFlutterWindow.frameName)
    setFrameAutosaveName(MainFlutterWindow.frameName)
    if !restored {
      setContentSize(NSSize(width: 1280, height: 820))
      center()
    }
  }
}

/// Window dragging and zooming from the empty parts of Flutter's title bar
/// (`mdviewer/window`).
final class WindowChannel {
  static let shared = WindowChannel()

  private weak var window: NSWindow?
  private var channel: FlutterMethodChannel?
  private var monitor: Any?
  /// The most recent left mouse-down in the window. Dart's `startDrag`
  /// arrives after the event, so the event is kept for `performDrag(with:)`.
  private var lastMouseDown: NSEvent?

  func attach(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      if event.window === self?.window { self?.lastMouseDown = event }
      return event
    }
    let channel = FlutterMethodChannel(name: "mdviewer/window", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, let window = self.window else {
        result(nil)
        return
      }
      switch call.method {
      case "startDrag":
        self.startDrag(window: window)
        result(nil)
      case "toggleZoom":
        WindowChannel.titleBarDoubleClick(window: window)
        result(nil)
      case "isFullScreen":
        result(window.styleMask.contains(.fullScreen))
      default:
        #if DEBUG
          if let handled = self.handleDebug(call, window: window) {
            result(handled)
            return
          }
        #endif
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel

    // The traffic lights are hidden in full screen; Flutter drops their inset.
    let center = NotificationCenter.default
    fullScreenObservers = [
      center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) {
        [weak self] _ in self?.channel?.invokeMethod("fullScreenChanged", arguments: true)
      },
      center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) {
        [weak self] _ in self?.channel?.invokeMethod("fullScreenChanged", arguments: false)
      },
    ]
  }

  private var fullScreenObservers: [NSObjectProtocol] = []

  private func startDrag(window: NSWindow) {
    guard let event = lastMouseDown, NSEvent.pressedMouseButtons & 1 == 1 else { return }
    // performDrag runs its own tracking loop and swallows the mouse-up, so
    // Flutter would still think the button is down; send it a mouse-up.
    window.performDrag(with: event)
    let location = window.mouseLocationOutsideOfEventStream
    if let up = NSEvent.mouseEvent(
      with: .leftMouseUp, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
    {
      window.sendEvent(up)
    }
  }

  /// Honours System Settings > Desktop & Dock > "Double-click a window's
  /// title bar to".
  static func titleBarDoubleClick(window: NSWindow) {
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "Minimize":
      window.performMiniaturize(nil)
    case "None":
      break
    default:
      window.performZoom(nil)
    }
  }

  #if DEBUG
    /// Integration-test hooks (debug builds only). Points are in Flutter
    /// logical coordinates: origin at the top left of the content view.
    private func handleDebug(_ call: FlutterMethodCall, window: NSWindow) -> Any? {
      if call.method == "debugCloseButtonFrame" {
        guard let button = window.standardWindowButton(.closeButton), let content = window.contentView else {
          return nil
        }
        let frame = button.convert(button.bounds, to: nil)
        return [
          "x": frame.minX, "y": content.frame.height - frame.maxY, "width": frame.width, "height": frame.height,
        ]
      }
      guard let args = call.arguments as? [String: Any],
        let x = (args["x"] as? NSNumber)?.doubleValue,
        let y = (args["y"] as? NSNumber)?.doubleValue,
        let content = window.contentView
      else { return nil }
      let inWindow = NSPoint(x: x, y: content.frame.height - y)
      switch call.method {
      case "debugHitTest":
        // Where a real click at this point is delivered: AppKit's own
        // hit-test from the window's frame view (which also holds the title
        // bar and toolbar), after MainFlutterWindow's title-bar rerouting.
        // `raw` is AppKit's answer alone, for diagnostics.
        guard let frameView = content.superview else { return ["raw": "none", "delivered": "none"] }
        let raw = frameView.hitTest(frameView.convert(inWindow, from: nil))
        let delivered = (window as? MainFlutterWindow)?.rerouteTarget(at: inWindow) ?? raw
        func name(_ view: NSView?) -> String { view.map { String(describing: type(of: $0)) } ?? "none" }
        return ["raw": name(raw), "delivered": name(delivered)]
      case "debugClick":
        // A real NSEvent delivered through NSWindow.sendEvent, i.e. through
        // AppKit's hit-testing and the title bar, as a user click would be.
        // The window is activated first: in an inactive window the first
        // click only activates it (the content view does not accept first
        // mouse), and the test runner often starts the app in the background.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let now = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          guard
            let event = NSEvent.mouseEvent(
              with: type, location: inWindow, modifierFlags: [], timestamp: now, windowNumber: window.windowNumber,
              context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
          else { return false }
          window.sendEvent(event)
        }
        return true
      default:
        return nil
      }
    }
  #endif
}
