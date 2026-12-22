import AVFoundation
import SwiftUI
import UIKit

/// Shows the video and reports touches as positions within the picture (0…1).
final class DisplayUIView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var videoLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    var onTouch: (([CGPoint], Wire.TouchAction) -> Void)?
    var config: StreamClient.DisplayConfig? {
        didSet {
            guard let config else { return }
            // Mirroring the view mirrors its touch coordinates too, so touches need no correction.
            transform = CGAffineTransform(scaleX: config.flipHorizontal ? -1 : 1, y: config.flipVertical ? -1 : 1)
        }
    }

    /// In the order they came down; the host handles two at most.
    private var fingers: [UITouch] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        videoLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where fingers.count < 2 {
            fingers.append(touch)
            report(.down)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if fingers.contains(where: touches.contains) { report(.move) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where fingers.contains(touch) {
            report(.up)
            fingers.removeAll { $0 == touch }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }

    private func report(_ action: Wire.TouchAction) {
        guard let config, config.width > 0, config.height > 0 else { return }
        let picture = AVMakeRect(aspectRatio: CGSize(width: config.width, height: config.height), insideRect: bounds)
        onTouch?(fingers.map { Self.position($0.location(in: self), in: picture) }, action)
    }

    static func position(_ point: CGPoint, in picture: CGRect) -> CGPoint {
        CGPoint(
            x: min(max((point.x - picture.minX) / picture.width, 0), 1),
            y: min(max((point.y - picture.minY) / picture.height, 0), 1)
        )
    }
}

/// The display with a small button to leave it. The button is a UIKit view because the display
/// takes the touches of SwiftUI controls placed over it.
struct DisplayView: UIViewRepresentable {
    let display: DisplayUIView
    let onClose: () -> Void

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        display.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        display.bounds = container.bounds
        display.center = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
        container.addSubview(display)

        var style = UIButton.Configuration.gray()
        style.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        style.cornerStyle = .capsule
        let button = UIButton(configuration: style, primaryAction: UIAction { _ in onClose() })
        button.alpha = 0.5
        button.accessibilityLabel = "Disconnect"
        button.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
            button.widthAnchor.constraint(equalToConstant: 36),
            button.heightAnchor.constraint(equalToConstant: 36),
        ])
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
