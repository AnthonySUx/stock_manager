import SwiftUI

/// 4 位数字密码键盘：圆点进度 + 数字键。输满 4 位自动交给 onComplete；返回 false 时抖一下清空。
struct PinPad: View {
    let title: String
    var subtitle: String? = nil
    var member: Member? = nil
    /// 输错时的提示；不传就是「密码不对，再试一次」（服务器锁定时传等待时间）
    var failureText: String? = nil
    /// 连服务器时要等校验结果，所以是 async
    let onComplete: (String) async -> Bool

    @State private var digits = ""
    @State private var shake: CGFloat = 0
    @State private var wrong = false

    var body: some View {
        VStack(spacing: Space.l) {
            if let member {
                MemberAvatar(member: member, size: 64)
            }
            VStack(spacing: 6) {
                Text(title).font(.title(.title3)).foregroundStyle(Tone.ink)
                Text(wrong ? (failureText ?? L("密码不对，再试一次")) : (subtitle ?? " "))
                    .font(.footnote).foregroundStyle(wrong ? Tone.expired : Tone.inkSoft)
                    .contentTransition(.opacity)
            }
            HStack(spacing: 18) {
                ForEach(0..<4, id: \.self) { i in
                    Circle()
                        .fill(i < digits.count ? Tone.ink : Color.clear)
                        .overlay(Circle().strokeBorder(Tone.inkSoft, lineWidth: 1.5))
                        .frame(width: 14, height: 14)
                }
            }
            .modifier(Shake(amount: shake))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("已输入 \(digits.count) 位，共 4 位")

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 18), count: 3), spacing: 14) {
                ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9"], id: \.self) { key($0) }
                Color.clear.frame(width: 72, height: 72)
                key("0")
                Button {
                    if !digits.isEmpty { digits.removeLast() }
                } label: {
                    Image(systemName: "delete.left").font(.title3).foregroundStyle(Tone.inkSoft)
                        .frame(width: 72, height: 72).contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("删除")
            }
        }
        .padding(.vertical, Space.l)
        .animation(Motion.snappy, value: digits)
        .animation(Motion.snappy, value: wrong)
    }

    private func key(_ d: String) -> some View {
        Button { press(d) } label: {
            Text(d).font(.system(size: 30, weight: .medium, design: .rounded)).foregroundStyle(Tone.ink)
                .frame(width: 72, height: 72)
                .background(Tone.wash, in: Circle())
        }
        .buttonStyle(PressableStyle())
    }

    private func press(_ d: String) {
        guard digits.count < 4 else { return }
        wrong = false
        digits += d
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard digits.count == 4 else { return }
        let entered = digits
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            if await onComplete(entered) {
                digits = ""
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
                wrong = true
                digits = ""
            }
        }
    }
}

private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 4), y: 0))
    }
}

/// 选人时验密码
struct PinEntrySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let member: Member
    let onSuccess: () -> Void
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            PinPad(title: L("\(member.name) 的进入密码"), subtitle: L("输入 4 位数字"), member: member, failureText: failure) { pin in
                if store.isServerMode {
                    // 服务器校验：对了 204，错了 pin_incorrect，错太多次 pin_locked
                    do {
                        guard try await store.verifyServerPin(member.id, pin) else { failure = nil; return false }
                    } catch {
                        failure = error.localizedDescription
                        return false
                    }
                } else {
                    guard store.checkPin(member.id, pin) else { return false }
                }
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onSuccess() }
                return true
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Tone.paper)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.large])
        .presentationBackground(Tone.paper)
    }
}

/// 设 / 改 / 取消自己的进入密码
struct PinSetupSheet: View {
    enum Mode { case set, change, remove }
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode

    private enum Step { case verifyOld, enterNew, confirmNew }
    @State private var step: Step = .enterNew
    @State private var first = ""
    /// 连服务器时：验过的旧密码，改密码时要一起交给服务器
    @State private var oldPin: String?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .verifyOld:
                    PinPad(title: L("先输入现在的密码"), subtitle: mode == .remove ? L("验证后取消密码") : L("验证后设新密码"), member: store.me, failureText: failure) { pin in
                        if store.isServerMode {
                            do {
                                if mode == .remove {
                                    try await store.clearServerPin(current: pin, for: store.meID)
                                    store.showToast(L("已取消进入密码，选你时直接进"))
                                    dismiss()
                                    return true
                                }
                                guard try await store.verifyServerPin(store.meID, pin) else { failure = nil; return false }
                            } catch {
                                failure = error.localizedDescription
                                return false
                            }
                            oldPin = pin
                            withAnimation(Motion.smooth) { step = .enterNew }
                            return true
                        }
                        guard store.checkPin(store.meID, pin) else { return false }
                        if mode == .remove {
                            store.commit("取消进入密码", toast: L("已取消进入密码，选你时直接进")) { store.setPin(nil, for: store.meID) }
                            dismiss()
                        } else {
                            withAnimation(Motion.smooth) { step = .enterNew }
                        }
                        return true
                    }
                    .id("old")
                case .enterNew:
                    PinPad(title: L("设一个 4 位数字密码"), subtitle: L("以后选你时要先输入它"), member: store.me) { pin in
                        first = pin
                        withAnimation(Motion.smooth) { step = .confirmNew }
                        return true
                    }
                    .id("new")
                case .confirmNew:
                    PinPad(title: L("再输一遍确认"), subtitle: L("两次一致才会保存"), member: store.me) { pin in
                        guard pin == first else {
                            first = ""
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { withAnimation(Motion.smooth) { step = .enterNew } }
                            return false
                        }
                        if store.isServerMode {
                            do { try await store.setServerPin(pin, current: oldPin, for: store.meID) }
                            catch {
                                failure = error.localizedDescription
                                return false
                            }
                            store.showToast(L("进入密码已设好"))
                            dismiss()
                            return true
                        }
                        store.commit("进入密码", toast: L("进入密码已设好")) { store.setPin(pin, for: store.meID) }
                        dismiss()
                        return true
                    }
                    .id("confirm")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Tone.paper)
            .transition(.push(from: .trailing))
            .navigationTitle(mode == .set ? L("设进入密码") : (mode == .change ? L("改进入密码") : L("取消进入密码")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationBackground(Tone.paper)
        .onAppear { step = mode == .set ? .enterNew : .verifyOld }
    }
}
