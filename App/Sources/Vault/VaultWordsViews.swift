import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import HearthChat
import HearthChatKit

// The four words and the recovery sheet belong to the Vault now (hearthd 0.148.0: "<realm name> Vault", optional), not to
// chat: chat opens with this phone's device key and asks for no words. These pieces are kept -- built, tested, unwired --
// for the Vault's enrolment (a later release): `StrictSetup` (HearthChatKit) is the state they run on, the core's
// `generatePasscodeWords()` / `recoverySheet(...)` the words and the sheet. Nothing here is reachable from a screen yet.

/// The four words, large, one tap away from hidden.
struct WordsCard: View {
    let words: [String]
    let revealed: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(words.enumerated()), id: \.offset) { i, w in
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.callout.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 22, alignment: .trailing)
                    Text(revealed ? w : String(repeating: "\u{2022}", count: max(5, w.count)))
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        // one element for VoiceOver and the tests: the words in order while shown, nothing while hidden
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(revealed ? words.joined(separator: " ") : String(localized: "The four words are hidden."))
        .accessibilityIdentifier("strictWords")
    }
}

// MARK: the recovery sheet

enum RecoverySheetPrinter {
    /// A page (US Letter) with the title, the four words large, the same words as a QR code (the core's payload), the
    /// warning and the date and address -- printed through the system's print sheet (which also saves a PDF through
    /// Share). Made in memory; no file of it is written by the app.
    static func pdf(_ sheet: RecoverySheet) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let r = UIGraphicsPDFRenderer(bounds: page)
        return r.pdfData { ctx in
            ctx.beginPage()
            func draw(_ text: String, _ y: CGFloat, _ font: UIFont, color: UIColor = .black, align: NSTextAlignment = .left) -> CGFloat {
                let p = NSMutableParagraphStyle(); p.alignment = align
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
                let rect = CGRect(x: 56, y: y, width: page.width - 112, height: 400)
                let b = (text as NSString).boundingRect(with: rect.size, options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
                (text as NSString).draw(in: CGRect(x: rect.minX, y: y, width: rect.width, height: b.height), withAttributes: attrs)
                return y + b.height
            }
            var y: CGFloat = 64
            y = draw(sheet.title, y, .boldSystemFont(ofSize: 26)) + 28
            for (i, w) in sheet.words.enumerated() {
                y = draw("\(i + 1).  \(w)", y, UIFont.monospacedSystemFont(ofSize: 32, weight: .semibold)) + 8
            }
            y += 24
            if let qr = qrImage(sheet.qrPayload, side: 200) { qr.draw(in: CGRect(x: 56, y: y, width: 200, height: 200)) }
            y += 224
            y = draw(sheet.warning, y, .systemFont(ofSize: 15)) + 14
            _ = draw(sheet.madeOn, y, .systemFont(ofSize: 13), color: .darkGray)
        }
    }

    /// The payload as a QR code (CoreImage's generator), scaled without smoothing.
    static func qrImage(_ payload: String, side: CGFloat) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(payload.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let scale = max(1, floor(side / out.extent.width))
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    @MainActor
    static func present(_ sheet: RecoverySheet) {
        let data = pdf(sheet)
        let pc = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = sheet.title
        pc.printInfo = info
        pc.printingItem = data
        if UIDevice.current.userInterfaceIdiom == .pad, let v = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            pc.present(from: CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1), in: v, animated: true, completionHandler: nil)
        } else {
            pc.present(animated: true, completionHandler: nil)
        }
    }
}
