import SwiftUI
import UIKit

struct Design {
    static let forest = Color(red: 0.035, green: 0.145, blue: 0.101)
    static let forestLight = Color(red: 0.075, green: 0.255, blue: 0.168)
    static let jade = Color(red: 0.28, green: 0.56, blue: 0.38)
    static let gold = Color(red: 0.91, green: 0.78, blue: 0.45)
    static let cream = Color(red: 0.965, green: 0.944, blue: 0.866)
    static let textDim = Color(red: 0.78, green: 0.83, blue: 0.76).opacity(0.70)
}

struct GlassPanel<Content: View>: View {
    var radius: CGFloat
    let content: Content

    init(radius: CGFloat = 24, @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Design.jade.opacity(0.24)), in: .rect(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).stroke(.white.opacity(0.14), lineWidth: 0.7).allowsHitTesting(false))
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    private var fallback: some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius).fill(LinearGradient(colors: [.white.opacity(0.085), .white.opacity(0.025)], startPoint: .topLeading, endPoint: .bottomTrailing)).allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(.white.opacity(0.16), lineWidth: 0.8).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 12)
    }
}

struct TileFace: View {
    let code: Int
    var width: CGFloat = 43
    var selected = false

    private var localImage: UIImage? {
        guard let url = Bundle.main.url(forResource: "\(code)", withExtension: "png", subdirectory: "Tiles")
                ?? Bundle.main.url(forResource: "\(code)", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    var body: some View {
        Group {
            if let localImage {
                Image(uiImage: localImage).resizable().aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 7).fill(Design.cream).overlay(Text("?"))
            }
        }
        .frame(width: width, height: width * 1.32)
        .clipShape(RoundedRectangle(cornerRadius: width > 34 ? 7 : 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: width > 34 ? 7 : 5).stroke(selected ? Design.gold : .white.opacity(0.45), lineWidth: selected ? 2 : 0.55))
        .shadow(color: .black.opacity(0.22), radius: 5, x: 0, y: 3)
    }
}

struct SectionHeading: View {
    let title: String
    var subtitle: String? = nil
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.96))
                if let subtitle { Text(subtitle).font(.system(size: 10, weight: .regular)).foregroundStyle(Design.textDim).lineLimit(2) }
            }
            Spacer(minLength: 8)
            if let trailing { Text(trailing).font(.system(size: 10, weight: .medium)).foregroundStyle(Design.textDim) }
        }
    }
}

struct IPAActivitySheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
