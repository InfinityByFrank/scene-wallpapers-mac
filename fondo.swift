// Prueba: reproduce un video en bucle detrás de los iconos del escritorio.
// Uso: ./fondo /ruta/al/video.mp4   (Ctrl+C para quitarlo)
import AppKit
import AVFoundation

setvbuf(stdout, nil, _IOLBF, 0)
guard CommandLine.arguments.count == 2,
      FileManager.default.fileExists(atPath: CommandLine.arguments[1]) else {
    print("Uso: fondo /ruta/al/video.mp4"); exit(1)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let player = AVQueuePlayer()
player.isMuted = true
player.preventsDisplaySleepDuringVideoPlayback = false
let looper = AVPlayerLooper(player: player,
    templateItem: AVPlayerItem(url: URL(fileURLWithPath: CommandLine.arguments[1])))

var windows: [NSWindow] = []
@MainActor func build() {
    windows.forEach { $0.orderOut(nil) }
    windows = NSScreen.screens.map { screen in
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.ignoresMouseEvents = true
        w.backgroundColor = .black
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        v.layer = layer
        v.wantsLayer = true
        w.contentView = v
        w.setFrame(screen.frame, display: true)
        w.orderFront(nil)
        print("ventana \(w.windowNumber) \(screen.frame)")
        return w
    }
}
MainActor.assumeIsolated { build() }
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                       object: nil, queue: .main) { _ in MainActor.assumeIsolated { build() } }
// Pausa cuando el escritorio queda totalmente tapado.
NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                       object: nil, queue: .main) { _ in
    let visible = MainActor.assumeIsolated { windows.contains { $0.occlusionState.contains(.visible) } }
    if visible { player.play() } else { player.pause() }
    print(visible ? "visible: reproduce" : "tapado: pausa")
}
var last = 0
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
    if looper.status == .failed { print("error:", looper.error ?? "desconocido"); exit(2) }
    if last < 10 { last += 1; print("tiempo \(player.currentTime().seconds) velocidad \(player.rate) vueltas \(looper.loopCount)") }
}
player.play()
app.run()
