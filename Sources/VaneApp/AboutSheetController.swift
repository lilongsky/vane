import AppKit

final class AboutSheetController: NSViewController {
    private let languageCode: String

    init(languageCode: String) {
        self.languageCode = languageCode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 390))
        root.translatesAutoresizingMaskIntoConstraints = false
        self.view = root

        let icon = AppBrandIconView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64)
        ])

        let title = NSTextField(labelWithString: "Vane")
        title.font = NSFont.systemFont(ofSize: 20, weight: .bold)

        let subtitle = NSTextField(labelWithString: L10n.text(
            languageCode,
            zh: "面向全系 Mac 的源码可见轻量温控引擎 · 版本 0.9.0-beta.1 (r4)",
            en: "Clean-Room Source-Available Thermal Engine for All Macs · v0.9.0-beta.1 (r4)"
        ))
        subtitle.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        subtitle.textColor = .secondaryLabelColor

        let headerStack = NSStackView(views: [icon, title, subtitle])
        headerStack.orientation = .vertical
        headerStack.alignment = .centerX
        headerStack.spacing = 6

        let ackCard = HIGCardView(cornerRadius: 10, fillsBackground: true)
        let ackBody = NSTextField(wrappingLabelWithString: L10n.text(
            languageCode,
            zh: """
            许可证：PolyForm Noncommercial License 1.0.0
            源码可见：个人、学术与非商业用途 100% 免费；商业分发/OEM 授权需另行取得作者 Changtian Li (@lilongsky) 许可。

            社区与技术致谢（100% 净室独立实现）：
            • Macs Fan Control (CrystalIDEA)：感谢其作为 Mac18,5 初始热控实验对比基线，启发了热点前馈与分时段智能策略。
            • Stats (exelban/stats, MIT)：AppleSMC 传感器命名规范与轻量菜单栏监控社区参考。
            • smcFanControl (hholtmann, GPL)：经典 macOS SMC 风扇键位 (F*Mn / F*Mx / F*Tg / FS!) 文档参考。
            • Asahi Linux：Apple Silicon 平台温控传感器分类学研究资料。
            """,
            en: """
            License: PolyForm Noncommercial License 1.0.0
            100% free for personal, academic, and noncommercial use. Commercial redistribution requires a separate license from Changtian Li (@lilongsky).

            Acknowledgments (100% Clean-Room Implementation):
            • Macs Fan Control (CrystalIDEA): Inspiration from initial Mac18,5 thermal testing that motivated hotspot feedforward and smart scheduling.
            • Stats (exelban/stats, MIT): Community reference for AppleSMC sensor conventions.
            • smcFanControl (hholtmann, GPL): Classic macOS SMC fan key documentation (F*Mn / F*Mx / F*Tg / FS!).
            • Asahi Linux: Apple Silicon thermal sensor taxonomy documentation.
            """
        ))
        ackBody.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        ackBody.textColor = .labelColor
        ackBody.translatesAutoresizingMaskIntoConstraints = false
        ackCard.addSubview(ackBody)
        NSLayoutConstraint.activate([
            ackBody.leadingAnchor.constraint(equalTo: ackCard.leadingAnchor, constant: 14),
            ackBody.trailingAnchor.constraint(equalTo: ackCard.trailingAnchor, constant: -14),
            ackBody.topAnchor.constraint(equalTo: ackCard.topAnchor, constant: 12),
            ackBody.bottomAnchor.constraint(equalTo: ackCard.bottomAnchor, constant: -12)
        ])

        let closeBtn = NSButton(
            title: L10n.text(languageCode, zh: "完成", en: "Done"),
            target: self,
            action: #selector(onClose)
        )
        closeBtn.bezelStyle = .rounded
        closeBtn.keyEquivalent = "\r"

        let stack = NSStackView(views: [headerStack, ackCard, closeBtn])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 480),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            ackCard.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    @objc private func onClose() {
        dismiss(self)
    }
}
