import UIKit

/// Colors of the app's own screens, matched to the page's day / night theme (theme.js → bridge setTheme).
/// Keep the accent in step with --brand in public/branding.css (and ACCENT in the Android app).
struct Palette {
    static let accent = UIColor(rgb: 0xBF00FF)
    static let errorText = UIColor(rgb: 0xFF6B6F)
    let day: Bool
    var bg: UIColor
    let panel2, line, text, muted: UIColor

    init(day: Bool) {
        self.day = day
        bg = UIColor(rgb: day ? 0xF4F5F8 : 0x0F1115)
        panel2 = UIColor(rgb: day ? 0xECEEF3 : 0x1F232C)
        line = UIColor(rgb: day ? 0xD6DAE2 : 0x2A2F3A)
        text = UIColor(rgb: day ? 0x1A1D24 : 0xE8EAF0)
        muted = UIColor(rgb: day ? 0x5A6272 : 0x8B93A5)
    }
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    /// "#rrggbb"
    convenience init?(hex: String) {
        guard hex.matches("^#[0-9a-fA-F]{6}$"), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(rgb: v)
    }
}

enum UI {
    static func label(_ text: String, size: CGFloat, color: UIColor, bold: Bool = false) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        l.textColor = color
        l.numberOfLines = 0
        l.textAlignment = .center
        return l
    }

    static func button(_ title: String, primary: Bool, palette p: Palette, action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.filled()
        c.title = title
        c.baseBackgroundColor = primary ? Palette.accent : p.panel2
        c.baseForegroundColor = primary ? .white : p.text
        c.cornerStyle = .fixed
        c.background.cornerRadius = 10
        c.background.strokeColor = primary ? Palette.accent : p.line
        c.background.strokeWidth = 1
        c.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 16, weight: primary ? .semibold : .regular)
            return a
        }
        return UIButton(configuration: c, primaryAction: UIAction { _ in action() })
    }

    /// A centered column in a scroll view that fills host's safe area and makes room for the keyboard.
    static func scrollingColumn(_ col: UIStackView, in host: UIView, centered: Bool) {
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        col.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(scroll)
        scroll.addSubview(col)
        let content = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        let fillHeight = content.heightAnchor.constraint(equalTo: frame.heightAnchor)
        fillHeight.priority = .defaultLow
        let width = col.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -56)
        width.priority = .defaultHigh
        let place = centered ? col.centerYAnchor.constraint(equalTo: content.centerYAnchor) : col.topAnchor.constraint(equalTo: content.topAnchor, constant: 40)
        place.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: host.keyboardLayoutGuide.topAnchor),
            content.widthAnchor.constraint(equalTo: frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: frame.heightAnchor),
            fillHeight,
            col.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 24),
            col.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
            col.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            col.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            width,
            place,
        ])
    }
}

/// A text field with room inside its border.
private final class PaddedField: UITextField {
    override func textRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 14, dy: 0) }
    override func editingRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 14, dy: 0) }
    override func placeholderRect(forBounds bounds: CGRect) -> CGRect { bounds.insetBy(dx: 14, dy: 0) }
}

/// First-run screen (and Settings → Change PC): the PC's address.
final class SetupView: UIView, UITextFieldDelegate {
    var onConnect: ((String) -> Void)?
    var onTailscale: (() -> Void)?
    var onCancel: (() -> Void)?

    private let field = PaddedField()
    private let status: UILabel
    private var connect: UIButton!
    private let palette: Palette

    init(palette p: Palette, prefill: String?, message: String?, canCancel: Bool) {
        palette = p
        status = UI.label(message ?? "", size: 14, color: Palette.errorText)
        super.init(frame: .zero)
        backgroundColor = p.bg

        let col = UIStackView()
        col.axis = .vertical
        col.spacing = 8

        let logo = UIImageView(image: UIImage(named: "Logo"))
        logo.contentMode = .scaleAspectFit
        logo.heightAnchor.constraint(equalToConstant: 88).isActive = true
        col.addArrangedSubview(logo)
        col.setCustomSpacing(16, after: logo)
        let title = UI.label("Smile Media Streamer", size: 24, color: p.text, bold: true)
        col.addArrangedSubview(title)
        let intro = UI.label("Connect to the PC that has your videos. On the PC, Settings → Other devices shows its address. Its QR code opens the same address in Safari, where you can copy it.",
                             size: 14, color: p.muted)
        col.addArrangedSubview(intro)
        col.setCustomSpacing(24, after: intro)

        field.text = prefill
        field.textColor = p.text
        field.tintColor = Palette.accent
        field.backgroundColor = p.panel2
        field.layer.borderColor = p.line.cgColor
        field.layer.borderWidth = 1
        field.layer.cornerRadius = 10
        field.attributedPlaceholder = NSAttributedString(string: "my-pc.tailnet.ts.net  or  100.x.y.z:8420", attributes: [.foregroundColor: p.muted])
        field.keyboardType = .URL
        field.textContentType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.heightAnchor.constraint(equalToConstant: 50).isActive = true
        col.addArrangedSubview(field)
        col.addArrangedSubview(status)

        connect = UI.button("Connect", primary: true, palette: p) { [weak self] in self?.submit() }
        col.addArrangedSubview(connect)
        col.addArrangedSubview(UI.button("Get or open Tailscale", primary: false, palette: p) { [weak self] in self?.onTailscale?() })
        if canCancel {
            col.addArrangedSubview(UI.button("Cancel", primary: false, palette: p) { [weak self] in self?.onCancel?() })
        }
        let note = UI.label("Away from home, Tailscale must be connected on this phone, signed in to the same account as the PC. The https://….ts.net address is best.",
                            size: 12, color: p.muted)
        col.setCustomSpacing(20, after: col.arrangedSubviews.last!)
        col.addArrangedSubview(note)

        UI.scrollingColumn(col, in: self, centered: false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setStatus(_ text: String, error: Bool) {
        status.text = text
        status.textColor = error ? Palette.errorText : palette.muted
    }

    func busy(_ on: Bool) {
        connect.isEnabled = !on
        connect.configuration?.showsActivityIndicator = on
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        return true
    }

    private func submit() {
        field.resignFirstResponder()
        onConnect?(field.text ?? "")
    }
}

/// "Can't reach your PC": Try again, Wake the PC, Tailscale, Change PC.
final class ErrorView: UIView {
    var onRetry: (() -> Void)?
    var onWake: (() -> Void)?
    var onTailscale: (() -> Void)?
    var onChange: (() -> Void)?
    private let wakeStatus: UILabel

    init(palette p: Palette, server: String, detail: String?, canWake: Bool) {
        wakeStatus = UI.label("", size: 13, color: p.muted)
        super.init(frame: .zero)
        backgroundColor = p.bg

        let col = UIStackView()
        col.axis = .vertical
        col.spacing = 8
        col.addArrangedSubview(UI.label("Can't reach your PC", size: 22, color: p.text, bold: true))
        let text = UI.label(server + "\n\nCheck that the PC is on and Smile Media Streamer is running, and that Tailscale is connected on this phone."
                            + (detail.map { "\n\n(\($0))" } ?? ""), size: 14, color: p.muted)
        col.addArrangedSubview(text)
        col.setCustomSpacing(24, after: text)
        col.addArrangedSubview(UI.button("Try again", primary: true, palette: p) { [weak self] in self?.onRetry?() })
        if canWake {
            col.addArrangedSubview(UI.button("Wake the PC", primary: false, palette: p) { [weak self] in self?.onWake?() })
            col.addArrangedSubview(wakeStatus)
        }
        col.addArrangedSubview(UI.button("Open Tailscale", primary: false, palette: p) { [weak self] in self?.onTailscale?() })
        col.addArrangedSubview(UI.button("Change PC / address", primary: false, palette: p) { [weak self] in self?.onChange?() })

        UI.scrollingColumn(col, in: self, centered: true)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setWakeStatus(_ text: String) { wakeStatus.text = text }
}
