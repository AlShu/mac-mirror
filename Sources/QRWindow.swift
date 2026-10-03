import Cocoa
import CoreImage

/// Shows the phone link as a QR code (one per network address).
final class QRWindowController: NSWindowController {
    private let popup = NSPopUpButton()
    private let imageView = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var urls: [String] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 460),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "ScreenPeek — scan with your phone"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        popup.target = self
        popup.action = #selector(choose)

        imageView.imageScaling = .scaleNone
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = NSColor.white.cgColor   // quiet zone in dark mode
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 320),
            imageView.heightAnchor.constraint(equalToConstant: 320),
        ])

        label.isSelectable = true
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.alignment = .center
        label.preferredMaxLayoutWidth = 320

        let hint = NSTextField(wrappingLabelWithString:
            "Phone and Mac must be on the same network. In Chrome: ⋮ → Add to Home screen.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        hint.preferredMaxLayoutWidth = 320

        let stack = NSStackView(views: [popup, imageView, label, hint])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        window.contentView = stack
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(urls: [String]) {
        self.urls = urls
        popup.removeAllItems()
        popup.addItems(withTitles: urls.map { URL(string: $0)?.host ?? $0 })
        popup.isHidden = urls.count < 2
        render(0)
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
    }

    @objc private func choose() {
        render(popup.indexOfSelectedItem)
    }

    private func render(_ index: Int) {
        guard urls.indices.contains(index) else {
            imageView.image = nil
            label.stringValue = "No network connection."
            return
        }
        imageView.image = QRWindowController.qrImage(urls[index], size: 300)
        label.stringValue = urls[index]
    }

    private static func qrImage(_ string: String, size: CGFloat) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        // Whole-number scaling keeps the modules crisp.
        let scale = max(1, floor(size / output.extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
