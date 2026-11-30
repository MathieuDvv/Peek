// Reads or sets the size of an app's front window through Accessibility.
// Usage: window <pid> [width height]. Setting a size also moves the window to the top-left. Prints the window's size after any change as "width height".
import ApplicationServices
import Foundation

let args = CommandLine.arguments
guard args.count == 2 || args.count == 4, let pid = pid_t(args[1]) else {
    FileHandle.standardError.write("usage: window <pid> [width height]\n".data(using: .utf8)!)
    exit(2)
}
guard AXIsProcessTrusted() else {
    FileHandle.standardError.write("Accessibility access is off for this terminal\n".data(using: .utf8)!)
    exit(3)
}
let app = AXUIElementCreateApplication(pid)
func attribute(_ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(app, name as CFString, &value) == .success ? value : nil
}
// Chrome and Safari don't always report a main window; fall back to the first standard window.
let candidates = [attribute(kAXMainWindowAttribute), attribute(kAXFocusedWindowAttribute),
                  (attribute(kAXWindowsAttribute) as? [AXUIElement])?.first as CFTypeRef?]
guard let raw = candidates.compactMap({ $0 }).first(where: { CFGetTypeID($0) == AXUIElementGetTypeID() }) else {
    FileHandle.standardError.write("no window\n".data(using: .utf8)!)
    exit(4)
}
let window = raw as! AXUIElement
if args.count == 4, let w = Double(args[2]), let h = Double(args[3]) {
    // Move to the top-left first: macOS keeps a window on screen, so a window opened off to one side
    // can't grow past the screen edge. The menu bar pushes it down as needed.
    var origin = CGPoint(x: 0, y: 0)
    if let value = AXValueCreate(.cgPoint, &origin) {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }
    var size = CGSize(width: w, height: h)
    if let value = AXValueCreate(.cgSize, &size) {
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
}
var sizeRef: CFTypeRef?
var size = CGSize.zero
if AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success, let sizeRef {
    AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
}
print(Int(size.width), Int(size.height))
