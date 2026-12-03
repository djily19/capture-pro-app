import AppKit

let args = CommandLine.arguments
if args.count >= 4 && args[1] == "--selftest-export" {
    SelfTest.exportProject(folder: URL(fileURLWithPath: args[2]), out: URL(fileURLWithPath: args[3]))
} else if args.count >= 3 && args[1] == "--selftest-stitch" {
    SelfTest.stitch(); exit(0)
} else if args.count >= 3 && args[1] == "--selftest-live" {
    SelfTest.live(out: args[2])
} else if args.count >= 3 && args[1] == "--selftest-toolbar" {
    SelfTest.toolbar(outPrefix: args[2])
} else if args.count >= 2 && args[1] == "--selftest-resize" {
    SelfTest.resize()
} else if args.count >= 2 && args[1] == "--selftest-record" {
    SelfTest.record(deviceName: args.count > 2 ? args[2] : "")
} else if args.count >= 2 && args[1] == "--selftest-ocr" {
    SelfTest.ocr(); exit(0)
} else if args.count >= 3 && args[1] == "--selftest-annotate" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    SelfTest.annotate(out: args[2]); exit(0)
} else if args.count >= 4 && args[1] == "--selftest-writer" {
    SelfTest.writer(video: args[2], outDir: args[3]); exit(0)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
