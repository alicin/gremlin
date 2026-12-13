import AppKit
import SwiftUI

private typealias Row = DevicesParts.Row
private typealias Step = DevicesParts.Step

struct PhoneScreen: View {
    @EnvironmentObject private var model: MenuModel

    var body: some View {
        PhoneContent(phones: model.phones, clipboard: model.clipboard, files: model.files, buds: model.buds)
    }
}

private struct PhoneContent: View {
    @ObservedObject var phones: KDEConnect
    @ObservedObject var clipboard: PhoneClipboard
    @ObservedObject var files: PhoneFiles
    @ObservedObject var buds: Buds

    var body: some View {
        ScreenCard(module: .phone) {
            HeaderNote(text: "This Mac is “\(phones.name)”", symbol: "desktopcomputer")
        } content: {
            HStack(alignment: .top, spacing: 18) {
                DevicesPanel(phones: phones, clipboard: clipboard, files: files)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 14) {
                    BudsPanel(buds: buds)
                    AwayPanel(phones: phones)
                    Well("Setting up a phone", fill: true) {
                        VStack(alignment: .leading, spacing: 11) {
                            Step(number: 1, text: "Install KDE Connect on the phone from the Play Store", tint: Palette.gold)
                            Step(number: 2, text: "Open it on the same Wi-Fi: “\(phones.name)” shows up there, and the phone shows up here", tint: Palette.gold)
                            Step(number: 3, text: "Pair from either side, and accept only if both show the same code", tint: Palette.gold)
                            Step(number: 4, text: "For away from home, turn on Tailscale on both and add this Mac on the phone", tint: Palette.gold)
                        }
                    }
                }
                .frame(width: 320)
                .frame(maxHeight: .infinity)
            }
        }
    }
}

private struct DevicesPanel: View {
    @ObservedObject var phones: KDEConnect
    @ObservedObject var clipboard: PhoneClipboard
    @ObservedObject var files: PhoneFiles

    var body: some View {
        Well("Devices", fill: true) {
            VStack(alignment: .leading, spacing: 14) {
                if let problem = phones.problem {
                    Row(symbol: "exclamationmark", tint: Palette.warn, title: "Phones can't reach this Mac", detail: problem)
                }
                ForEach(files.transfers.sorted { $0.key < $1.key }, id: \.key) { _, transfer in
                    TransferRow(title: "Receiving from \(transfer.device)", symbol: "arrow.down.circle", transfer: transfer)
                }
                ForEach(files.outgoing.sorted { $0.key < $1.key }, id: \.key) { _, transfer in
                    TransferRow(title: "Sending to \(transfer.device)", symbol: "arrow.up.circle", transfer: transfer)
                }
                if clipboard.blocked {
                    Row(symbol: "doc.on.clipboard", tint: Palette.warn, title: "Copies can't reach the phone",
                        detail: "Set Gremlin to Allow in Privacy & Security › Paste from Other Apps") {
                        Button("Open Settings") { clipboard.askForAccess() }.buttonStyle(CapsuleButton(neutral: true))
                            .help("macOS asks once, then lists Gremlin there")
                    }
                }
                if phones.devices.isEmpty {
                    Empty(name: phones.name)
                } else {
                    ForEach(phones.devices) { device in
                        DeviceRow(device: device, phones: phones)
                    }
                }
            }
        }
        .animation(Motion.snappy, value: phones.devices)
    }
}

private struct Empty: View {
    let name: String

    var body: some View {
        VStack(spacing: 12) {
            IconTile(symbol: "smartphone", size: 56)
            Text("No phones yet").font(.system(size: 17, weight: .bold))
            Text("Open KDE Connect on your phone. It finds “\(name)” on the same Wi-Fi, and this Mac finds the phone.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

private struct DeviceRow: View {
    let device: KDEConnect.Device
    let phones: KDEConnect

    private var detail: String {
        switch device.pairing {
        case .asking(let code): return "Waiting for the phone · code \(code)"
        case .asked(let code): return "Wants to pair · code \(code)"
        case .none: break
        }
        guard device.paired else { return "Not paired · \(device.address ?? "")" }
        if let address = device.address { return device.overTailnet ? "Over Tailscale · \(address)" : "Nearby · \(address)" }
        return device.seen.map { "Away · seen \($0.formatted(.relative(presentation: .named, unitsStyle: .wide)))" } ?? "Away"
    }

    var body: some View {
        Row(symbol: device.symbol, tint: device.online && device.paired ? Palette.gold : Palette.slate, title: device.name, detail: detail) {
            HStack(spacing: 6) {
                switch device.pairing {
                case .asking:
                    DevicesParts.Spinner(tint: Ink.gold, size: 16)
                    Button("Cancel") { phones.cancelPairing(device.id) }.buttonStyle(CapsuleButton(neutral: true))
                case .asked:
                    Button("Pair") { phones.answer(device.id, yes: true) }.buttonStyle(CapsuleButton(tint: Palette.gold))
                    Button("Not Now") { phones.answer(device.id, yes: false) }.buttonStyle(CapsuleButton(neutral: true))
                case .none:
                    if !device.paired {
                        Button("Pair") { phones.pair(device.id) }.buttonStyle(CapsuleButton(tint: Palette.gold))
                            .help("Asks \(device.name) to pair. Both show a code to compare.")
                    } else {
                        if device.online {
                            Button("Ping") { phones.ping(device.id) }.buttonStyle(CapsuleButton(tint: Palette.gold, soft: true))
                                .help("Shows a notification on \(device.name)")
                        }
                        Button("Unpair") { phones.unpair(device.id) }.buttonStyle(CapsuleButton(neutral: true))
                    }
                }
            }
        }
    }
}

private struct AwayPanel: View {
    @ObservedObject var phones: KDEConnect
    @StateObject private var draft = Box("")
    @StateObject private var copied = Box(false)

    var body: some View {
        Well("Away from home") {
            VStack(alignment: .leading, spacing: 10) {
                if let name = phones.tailnetName {
                    Text("On the phone, add this Mac in KDE Connect › Add devices by IP:")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(name).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button(copied.value ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(name, forType: .string)
                            copied.value = true
                        }
                        .buttonStyle(CapsuleButton(neutral: true))
                    }
                } else {
                    Text("Turn on Tailscale on this Mac and the phone to reach it away from home.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Phones on your tailnet are found by themselves. Others can be added by address:")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(phones.addresses, id: \.self) { address in
                    HStack {
                        Text(address).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                        Spacer()
                        Button { phones.removeAddress(address) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                .frame(width: 18, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(address)")
                    }
                }
                TextField("", text: $draft.value, prompt: Text("Phone's address or tailnet name"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.page))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1))
                    .onSubmit {
                        phones.addAddress(draft.value)
                        draft.value = ""
                    }
            }
        }
    }
}

private struct BudsPanel: View {
    @ObservedObject var buds: Buds
    @EnvironmentObject private var model: MenuModel

    var body: some View {
        let on = model.switches[AppSwitch.budsFollow] ?? false
        Well("Pixel Buds", trailing: "⌃⌥⌘B") {
            VStack(spacing: 14) {
                Row(symbol: "earbuds", tint: tint, title: title, detail: buds.note ?? detail) {
                    if case .here = buds.place {
                        EmptyView()
                    } else if buds.name != nil {
                        Button("Bring here") { buds.take(manual: true) }
                            .buttonStyle(CapsuleButton(neutral: true))
                            .disabled({ if case .moving = buds.place { true } else { false } }())
                    }
                }
                if case .here = buds.place, let battery = buds.battery {
                    Row(symbol: "battery.75percent", tint: Palette.mint, title: levels(battery),
                        detail: battery.case == nil ? "The case reports in only while a bud is in it" : nil)
                }
                if case .here = buds.place, let noise = buds.noise {
                    VStack(alignment: .leading, spacing: 8) {
                        NoisePicker(modes: buds.noiseModes, current: noise, enabled: buds.noiseSettable) { buds.setNoise($0) }
                        if !buds.noiseSettable {
                            Text("Noise control changes with both buds in").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                Row(symbol: "arrow.left.arrow.right", tint: on ? Palette.mint : Palette.slate, title: "Follow the Mac in use",
                    detail: "When audio starts on a Mac, the buds move there") {
                    ToggleSwitch(isOn: on, tint: Palette.accent, label: "Follow the Mac in use") {
                        model.perform(.setSwitch(AppSwitch.budsFollow, !on))
                    }
                }
            }
        }
    }

    private func levels(_ battery: (left: BudsStream.Level?, right: BudsStream.Level?, case: BudsStream.Level?)) -> String {
        func text(_ name: String, _ level: BudsStream.Level?) -> String {
            guard let level else { return "\(name) –" }
            return "\(name) \(level.percent)%\(level.charging ? " ⚡︎" : "")"
        }
        return [text("L", battery.left), text("R", battery.right), text("Case", battery.case)].joined(separator: "  ·  ")
    }

    private var title: String {
        switch buds.place {
        case .unknown: "No Pixel Buds found"
        case .here: "On this Mac"
        case .otherMac(let mac): "On \(mac)"
        case .away: "Not on a Mac"
        case .moving(let step): step
        }
    }

    private var detail: String {
        switch buds.place {
        case .unknown: buds.bluetoothAllowed ? "Pair them in Bluetooth settings" : "Allow Gremlin in Privacy & Security › Bluetooth"
        case .here: buds.phoneCall ? "The phone is on a call" : "The phone keeps its own connection"
        case .otherMac: "Audio starting here brings them over"
        case .away: "With the phone, or in their case"
        case .moving: "Every move plays the buds' connect sounds"
        }
    }

    private var tint: Color {
        switch buds.place {
        case .here: Palette.mint
        case .moving: Palette.gold
        default: Palette.slate
        }
    }
}

private struct NoisePicker: View {
    let modes: [BudsStream.Noise]
    let current: BudsStream.Noise
    let enabled: Bool
    let choose: (BudsStream.Noise) -> Void

    private static let order: [BudsStream.Noise] = [.cancelling, .adaptive, .transparency, .off]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.order.filter(modes.contains), id: \.self) { mode in
                let on = mode == current
                Button { if !on { choose(mode) } } label: {
                    Text(Self.name(mode))
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background(Capsule().fill(on ? Palette.accent : Palette.well2))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .animation(Motion.snappy, value: current)
    }

    static func name(_ mode: BudsStream.Noise) -> String {
        switch mode {
        case .cancelling: "ANC"
        case .adaptive: "Adaptive"
        case .transparency: "Transparency"
        case .off: "Off"
        }
    }
}

private struct TransferRow: View {
    let title: String
    let symbol: String
    let transfer: PhoneFiles.Transfer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Row(symbol: symbol, tint: Palette.gold, title: title, detail: detail)
            ProgressView(value: Double(transfer.done), total: Double(max(transfer.total, 1)))
                .tint(Palette.gold)
        }
    }

    private var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: transfer.total, countStyle: .file)
        let done = ByteCountFormatter.string(fromByteCount: transfer.done, countStyle: .file)
        let which = transfer.files > 1 ? "\(min(transfer.received + 1, transfer.files)) of \(transfer.files) · " : ""
        return "\(which)\(transfer.name) · \(done) of \(size)"
    }
}
