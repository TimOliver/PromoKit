//
//  PromoTableListContentView.swift
//
//  Copyright 2024-2025 Timothy Oliver. All rights reserved.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to
//  deal in the Software without restriction, including without limitation the
//  rights to use, copy, modify, merge, publish, distribute, sublicense, and/or
//  sell copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
//  OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
//  WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
//  IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

import UIKit

/// A table-style content view with a title, optional detail text and footnote,
/// and an optional image on the leading side.
@objc(PMKPromoTableListContentView)
final public class PromoTableListContentView: PromoContentView {
    /// An optional status overlay on the leading thumbnail.
    public enum Badge: String {
        case live
    }

    // MARK: - Public Properties

    /// A label that displays the title and subtitle text
    public let label = UILabel()

    /// A label that displays an optional footnote below the title and detail text.
    public let footnoteLabel = UILabel()

    /// An optional image displayed on the leading side of the view.
    public let imageView = UIImageView()

    private var liveBadge: UIView?
    private let labelSpacing = 2.0

    /// Built-in providers supply their normal card size so larger text can request more height.
    var preferredSize: CGSize?
    private var configuredTitle: String?
    private var configuredDetailText: String?
    private var sizingUpdateToken: UUID?

    public override var wantsSizingControl: Bool { preferredSize != nil }

    /// Creates a new instance of a list content view.
    /// - Parameter promoView: The promo view that owns this content view.
    public required init(promoView: PromoView) {
        super.init(promoView: promoView)

        label.minimumScaleFactor = 0.5
        label.numberOfLines = 0
        addSubview(label)

        updateTextFonts()
        if #available(iOS 13.0, *) {
            footnoteLabel.textColor = .secondaryLabel
        } else {
            footnoteLabel.textColor = UIColor(white: 0.35, alpha: 1.0)
        }
        addSubview(footnoteLabel)

        imageView.clipsToBounds = true
        if #available(iOS 13.0, *) {
            imageView.layer.cornerCurve = .continuous
        }
        imageView.isHidden = true
        addSubview(imageView)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Clears displayed text and images before reuse.
    public override func prepareForReuse() {
        configuredTitle = nil
        configuredDetailText = nil
        preferredSize = nil
        sizingUpdateToken = nil
        label.text = nil
        footnoteLabel.text = nil
        footnoteLabel.frame = .zero
        footnoteLabel.isHidden = true
        imageView.image = nil
        imageView.isHidden = true
        setBadge(nil)
    }

    /// Configures the list content view with the provided text and image data
    /// - Parameters:
    ///   - title: The text that will be displayed as the main title.
    ///   - detailText: The text optionally shown below the main title.
    ///   - footnote: The text optionally shown below the title and detail text.
    ///   - image: The image optionally shown before the text.
    public func configure(title: String, detailText: String? = nil, footnote: String? = nil, image: UIImage? = nil) {
        configure(title: title, detailText: detailText, footnote: footnote, image: image, badge: nil)
    }

    /// Configures a card with an optional thumbnail badge. The badge never changes the card's size.
    public func configure(title: String, detailText: String? = nil, footnote: String? = nil,
                          image: UIImage? = nil, badge: Badge?) {
        configuredTitle = title
        configuredDetailText = detailText?.isEmpty == true ? nil : detailText
        footnoteLabel.text = footnote
        updateTextFonts()

        imageView.image = image
        imageView.isHidden = (image == nil)
        setBadge(image == nil ? nil : badge)

        setNeedsLayout()
    }

    private func setBadge(_ badge: Badge?) {
        guard badge == .live else {
            liveBadge?.removeFromSuperview()
            liveBadge = nil
            label.accessibilityValue = nil
            return
        }
        guard liveBadge == nil else { return }

        let tag = UIView(frame: CGRect(x: 0, y: 0, width: 33, height: 16))
        tag.backgroundColor = UIColor(red: 0.875, green: 0.045, blue: 0.12, alpha: 1)
        tag.isUserInteractionEnabled = false
        tag.layer.cornerCurve = imageView.layer.cornerCurve
        tag.layer.shadowColor = UIColor.black.cgColor
        tag.layer.shadowOffset = CGSize(width: 0, height: 0.5)
        tag.layer.shadowOpacity = 0.24
        tag.layer.shadowRadius = 1.25

        let text = UILabel(frame: tag.bounds)
        text.font = .systemFont(ofSize: 10, weight: .bold)
        text.textColor = .white
        text.textAlignment = .center
        text.attributedText = NSAttributedString(string: "LIVE", attributes: [.kern: 0.22])
        // Speak the status with the title instead of adding a separate VoiceOver stop.
        text.isAccessibilityElement = false
        label.accessibilityValue = NSLocalizedString("Live", comment: "Live broadcast on a promotional card")
        tag.addSubview(text)
        imageView.addSubview(tag)
        liveBadge = tag
    }

    private func updateTextFonts() {
        label.adjustsFontSizeToFitWidth = preferredSize == nil
            && UIFontMetrics(forTextStyle: .body).scaledValue(for: 1, compatibleWith: traitCollection) <= 1
        footnoteLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13.0, weight: .medium), compatibleWith: traitCollection)
        guard let title = configuredTitle else { return }

        let string = NSMutableAttributedString()

        let titleFont = UIFontMetrics(forTextStyle: .headline).scaledFont(
            for: .systemFont(ofSize: 17.0, weight: .bold), compatibleWith: traitCollection)
        string.append(NSMutableAttributedString(string: title, attributes: [.font: titleFont]))

        if let detailText = configuredDetailText {
            var detailColor = UIColor.black
            if #available(iOS 13.0, *) {
                detailColor = .label
            }
            let detailFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .systemFont(ofSize: 15.0, weight: .regular), compatibleWith: traitCollection)
            string.append(NSAttributedString(string: "\n"))
            // Separate the heading and byline without adding space between wrapped lines.
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 3
            string.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: string.length))
            string.append(NSAttributedString(string: detailText,
                                             attributes: [.font: detailFont, .foregroundColor: detailColor]))
        }

        label.attributedText = string
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory else {
            return
        }
        updateTextFonts()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        guard sizingUpdateToken == nil, promoView?.contentView === self else { return }
        let token = UUID()
        sizingUpdateToken = token
        // Insertion can change traits before the host finishes displaying this card.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sizingUpdateToken == token else { return }
            self.sizingUpdateToken = nil
            guard let promoView = self.promoView, promoView.contentView === self,
                  let provider = promoView.currentProvider else { return }
            promoView.invalidateIntrinsicContentSize()
            promoView.setNeedsLayout()
            promoView.delegate?.promoView?(promoView, didUpdateProvider: provider)
        }
    }
}

// MARK: - Layout
extension PromoTableListContentView {

    private var isRightToLeft: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }

    // Applying alignment updates the attributed label's paragraph styles and can change wrapping.
    // Resolve it before both the host's initial measurement and the final layout.
    private func updateTextAlignment() {
        label.textAlignment = isRightToLeft ? .right : .left
        footnoteLabel.textAlignment = label.textAlignment
    }

    private func imageSpacing(forWidth width: CGFloat) -> CGFloat {
        guard let promoView else { return 0 }
        var padding = promoView.contentPadding
        if promoView.contentView === self, promoView.currentProvider != nil || bounds.width == 0 {
            // A new or reused card can be measured before the host assigns its current frame.
            padding = promoView.currentProvider?.contentPadding?(for: promoView) ?? promoView.defaultContentPadding
        }
        return min(max(0, isRightToLeft ? padding.right : padding.left), width)
    }

    public override func sizeThatFits(_ size: CGSize) -> CGSize {
        guard let preferredSize else { return super.sizeThatFits(size) }
        updateTextAlignment()
        let width = max(0, min(preferredSize.width, size.width))
        let spacing = imageSpacing(forWidth: width)
        let thumbnail = thumbnailSize(fitting: CGSize(width: width, height: .greatestFiniteMagnitude), spacing: spacing)
        let textWidth = max(0, width - thumbnail.width - spacing)
        let textHeight = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        let footnoteHeight = (footnoteLabel.text?.isEmpty ?? true) ? 0
            : footnoteLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        let contentHeight = max(thumbnail.height, textHeight + footnoteHeight + (footnoteHeight > 0 ? labelSpacing : 0))
        return CGSize(width: width, height: max(0, min(size.height, max(preferredSize.height, ceil(contentHeight)))))
    }

    private func thumbnailSize(fitting size: CGSize, spacing: CGFloat) -> CGSize {
        guard !imageView.isHidden, let imageSize = imageView.image?.size,
              imageSize.width > 0, imageSize.height > 0 else { return .zero }
        // Enlarging text should not also enlarge a small cached thumbnail.
        let height = max(0, min(size.height, preferredSize?.height ?? size.height))
        // Fit landscape art to the row height while reserving at least half the row for text.
        let width = max(0, size.width - spacing) * 0.5
        let scale = min(width / imageSize.width, height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func layoutBadge() {
        guard let badge = liveBadge else { return }
        let inset: CGFloat = 5
        let available = imageView.bounds.insetBy(dx: inset, dy: inset)
        let size = badge.bounds.size
        badge.isHidden = available.width < size.width || available.height < size.height
        guard !badge.isHidden else { return }
        badge.frame.origin = CGPoint(x: isRightToLeft ? available.maxX - size.width : available.minX,
                                     y: available.minY)
        badge.layer.cornerRadius = min(size.height / 2, max(0, imageView.layer.cornerRadius - inset))
    }

    public override func layoutSubviews() {
        super.layoutSubviews()

        let size = bounds.size
        let imageSpacing = imageSpacing(forWidth: size.width)
        var leadingInset = imageSpacing
        let imageFrameSize = thumbnailSize(fitting: size, spacing: imageSpacing)
        if imageFrameSize != .zero {
            imageView.frame = CGRect(x: isRightToLeft ? size.width - imageFrameSize.width : 0,
                                     y: (size.height - imageFrameSize.height) * 0.5,
                                     width: imageFrameSize.width, height: imageFrameSize.height)
            if let promoView = self.promoView {
                let radius = promoView.cornerRadius - promoView.contentPadding.top
                imageView.layer.cornerRadius = max(0, radius)
            }
            leadingInset += imageFrameSize.width
        } else {
            imageView.frame = .zero
        }
        layoutBadge()

        updateTextAlignment()
        let textX = isRightToLeft ? 0 : leadingInset
        let textWidth = max(0, size.width - leadingInset)
        let hasFootnote = !(footnoteLabel.text?.isEmpty ?? true)
        footnoteLabel.isHidden = !hasFootnote
        var footnoteHeight = 0.0
        var footnoteSpacing = 0.0
        if hasFootnote {
            let measuredSize = footnoteLabel.sizeThatFits(CGSize(width: textWidth, height: size.height))
            footnoteHeight = min(size.height, measuredSize.height)
            footnoteSpacing = min(labelSpacing, max(0, size.height - footnoteHeight))
        }

        let fittingSize = CGSize(width: textWidth,
                                 height: max(0, size.height - footnoteHeight - footnoteSpacing))
        let labelHeight = min(fittingSize.height, label.sizeThatFits(fittingSize).height)
        let height = labelHeight + footnoteHeight + footnoteSpacing

        label.frame = CGRect(origin: CGPoint(x: textX, y: (size.height - height) * 0.5),
                             size: CGSize(width: fittingSize.width, height: labelHeight))
        footnoteLabel.frame = hasFootnote
            ? CGRect(x: textX, y: label.frame.maxY + footnoteSpacing, width: textWidth, height: footnoteHeight)
            : .zero
    }
}
