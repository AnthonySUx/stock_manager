import SwiftUI

// 卡片 → 详情页的“放大衔接”（iOS 18+）。没有来源卡片或系统较旧时退回普通推入。

private struct ZoomNamespaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }

extension EnvironmentValues {
    var zoomNamespace: Namespace.ID? {
        get { self[ZoomNamespaceKey.self] }
        set { self[ZoomNamespaceKey.self] = newValue }
    }
}

private struct ZoomSource: ViewModifier {
    @Environment(\.zoomNamespace) private var ns
    let id: AnyHashable
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let ns {
            content.matchedTransitionSource(id: id, in: ns) { $0.clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)) }
        } else {
            content
        }
    }
}

private struct ZoomDestination: ViewModifier {
    @Environment(\.zoomNamespace) private var ns
    let id: AnyHashable
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let ns {
            content.navigationTransition(.zoom(sourceID: id, in: ns))
        } else {
            content
        }
    }
}

extension View {
    func zoomSource(_ id: AnyHashable) -> some View { modifier(ZoomSource(id: id)) }
    func zoomDestination(_ id: AnyHashable) -> some View { modifier(ZoomDestination(id: id)) }
}
