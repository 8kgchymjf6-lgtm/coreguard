import CoreGraphics

enum CoreGuardDashboardPlacement {
    private static let menuGap: CGFloat = 2

    static func contentSize(preferred: CGSize, anchor: CGRect, visible: CGRect) -> CGSize {
        // Reserve room for the system popover's arrow and outer frame.
        let availableWidth = max(0, visible.width - 24)
        let availableHeight = max(0, min(anchor.minY, visible.maxY) - visible.minY - 32)
        return CGSize(
            width: min(preferred.width, availableWidth),
            height: min(preferred.height, availableHeight)
        )
    }

    static func constrained(_ frame: CGRect, anchor: CGRect, visible: CGRect) -> CGRect {
        let top = min(anchor.minY, visible.maxY)
        let usable = CGRect(
            x: visible.minX, y: visible.minY,
            width: visible.width, height: max(0, top - visible.minY)
        )
        if usable.contains(frame) {
            let lift = top - menuGap - frame.maxY
            return lift > 0 ? frame.offsetBy(dx: 0, dy: lift) : frame
        }
        return self.frame(size: frame.size, anchor: anchor, visible: visible)
    }

    private static func frame(size: CGSize, anchor: CGRect, visible: CGRect) -> CGRect {
        let margin: CGFloat = 6
        let top = min(anchor.minY, visible.maxY) - menuGap
        let left = visible.minX + margin
        let right = visible.maxX - margin
        let bottom = visible.minY + margin
        let width = min(size.width, right - left)
        let height = min(size.height, top - bottom)
        guard width > 0, height > 0 else { return .zero }

        let x = min(max(anchor.midX - width / 2, left), right - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}
