import PencilKit
import UIKit

/// Sits above the PencilKit canvas in drawing coordinates and shows the ghost: faint handwriting the user can
/// accept (Pencil double-tap or squeeze, tapping a word, or the Assist-mode button) or ignore by writing over it.
/// Also hosts the write-on animation for text arriving from the computer link.
final class GhostOverlayView: UIView {
    struct GhostWord {
        var drawing: PKDrawing
        var rect: CGRect
    }

    var onAccept: (() -> Void)?

    private var wordViews: [UIImageView] = []
    private var words: [GhostWord] = []
    private let sourceLabel = PaddedLabel()
    private let acceptButton = UIButton(configuration: .filled())
    private let animationLayer = CALayer()
    private(set) var isShowingGhost = false

    var zoomScale: CGFloat = 1 {
        didSet {
            if abs(zoomScale - oldValue) > 0.15 { rerenderWords() }
            animationLayer.sublayers?.forEach { $0.contentsScale = renderScale }
        }
    }

    private var renderScale: CGFloat { max(traitCollection.displayScale, 2) * min(max(zoomScale, 1), 3) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.anchorPoint = .zero
        layer.addSublayer(animationLayer)

        sourceLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        sourceLabel.textColor = UIColor(named: "GhostTint")
        sourceLabel.backgroundColor = UIColor(named: "GhostTint")?.withAlphaComponent(0.12)
        sourceLabel.layer.cornerRadius = 7
        sourceLabel.layer.masksToBounds = true
        sourceLabel.alpha = 0
        addSubview(sourceLabel)

        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "checkmark")
        config.title = "Accept"
        config.baseBackgroundColor = UIColor(named: "AccentColor")
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 18)
        config.imagePadding = 6
        acceptButton.configuration = config
        acceptButton.alpha = 0
        acceptButton.isHidden = true
        acceptButton.accessibilityLabel = "Accept suggestion"
        acceptButton.addAction(UIAction { [weak self] _ in self?.onAccept?() }, for: .touchUpInside)
        addSubview(acceptButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Only the Assist-mode button takes touches. Everything else, including the ghost words, falls through to the
    // canvas so the Pencil can always write over a suggestion. (Finger taps on words are handled by the canvas.)
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !acceptButton.isHidden, acceptButton.alpha > 0.5, acceptButton.frame.insetBy(dx: -8, dy: -8).contains(point) {
            return acceptButton
        }
        return nil
    }

    // MARK: Ghost

    func showGhost(words newWords: [GhostWord], label: String?, largeAccept: Bool) {
        clearWordViews()
        words = newWords
        for index in newWords.indices {
            let view = UIImageView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = true
            view.accessibilityLabel = "Suggestion, word \(index + 1)"
            view.alpha = 0
            addSubview(view)
            wordViews.append(view)
        }
        rerenderWords()
        let union = newWords.reduce(CGRect.null) { $0.union($1.rect) }

        if let label, !union.isNull {
            sourceLabel.text = label
            sourceLabel.sizeToFit()
            sourceLabel.frame.origin = CGPoint(x: union.minX, y: union.maxY + 4)
            sourceLabel.isHidden = false
        } else {
            sourceLabel.isHidden = true
        }

        acceptButton.isHidden = !largeAccept || union.isNull
        if largeAccept, !union.isNull {
            acceptButton.sizeToFit()
            let size = acceptButton.bounds.size
            acceptButton.frame = CGRect(x: union.maxX + 14, y: union.midY - size.height / 2,
                                        width: size.width, height: size.height)
            if acceptButton.frame.maxX > bounds.width - 8 {
                acceptButton.frame.origin = CGPoint(x: union.maxX - size.width, y: union.maxY + 26)
            }
        }
        isShowingGhost = true
        UIView.animate(withDuration: 0.16) {
            self.wordViews.forEach { $0.alpha = 1 }
            self.sourceLabel.alpha = 0.95
            self.acceptButton.alpha = 1
        }
    }

    func hideGhost(animated: Bool = true) {
        guard isShowingGhost else { return }
        isShowingGhost = false
        let views = wordViews
        wordViews = []
        words = []
        let finish = {
            views.forEach { $0.removeFromSuperview() }
            self.acceptButton.isHidden = true
        }
        if animated {
            UIView.animate(withDuration: 0.14, animations: {
                views.forEach { $0.alpha = 0 }
                self.sourceLabel.alpha = 0
                self.acceptButton.alpha = 0
            }, completion: { _ in finish() })
        } else {
            views.forEach { $0.alpha = 0 }
            sourceLabel.alpha = 0
            acceptButton.alpha = 0
            finish()
        }
    }

    /// Index of the ghost word under a point in drawing coordinates.
    func wordIndex(at point: CGPoint, tolerance: CGFloat = 10) -> Int? {
        guard isShowingGhost else { return nil }
        return words.firstIndex { $0.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
    }

    private func clearWordViews() {
        wordViews.forEach { $0.removeFromSuperview() }
        wordViews = []
    }

    private func rerenderWords() {
        let scale = renderScale
        for (index, view) in wordViews.enumerated() where index < words.count {
            let word = words[index]
            let rect = word.rect.insetBy(dx: -6, dy: -6)
            view.image = word.drawing.image(from: rect, scale: scale)
            view.frame = rect
        }
    }

    // MARK: Write-on animation

    /// Animates strokes being written, then calls `completion` so the caller can commit the real ink.
    func animateWriting(_ strokes: [InkStroke], color: UIColor, widthScale: CGFloat, speed: Double,
                        completion: @escaping () -> Void) {
        let start = CACurrentMediaTime() + 0.02
        var total = 0.0
        var layers: [CAShapeLayer] = []
        for stroke in strokes where stroke.points.count > 1 {
            let path = UIBezierPath()
            path.move(to: stroke.points[0].location)
            for p in stroke.points.dropFirst() { path.addLine(to: p.location) }
            let shape = CAShapeLayer()
            shape.path = path.cgPath
            shape.strokeColor = color.cgColor
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.lineWidth = CGFloat(stroke.medianWidth) * widthScale
            shape.contentsScale = renderScale
            shape.strokeEnd = 0
            let animation = CABasicAnimation(keyPath: "strokeEnd")
            animation.fromValue = 0
            animation.toValue = 1
            animation.beginTime = start + stroke.startTime / speed
            animation.duration = max(stroke.duration / speed, 0.03)
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            shape.add(animation, forKey: "write")
            animationLayer.addSublayer(shape)
            layers.append(shape)
            total = max(total, (stroke.endTime) / speed)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.05) {
            completion()
            layers.forEach { $0.removeFromSuperlayer() }
        }
    }

    func cancelAnimations() {
        animationLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
    }
}

/// A label with a little horizontal padding, used for the "from your slides" pill.
final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fit = super.sizeThatFits(size)
        return CGSize(width: fit.width + insets.left + insets.right, height: fit.height + insets.top + insets.bottom)
    }
}
