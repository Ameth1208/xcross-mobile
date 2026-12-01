// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
import SideSign

@main
struct XCrossMobileApp: App {
    @UIApplicationDelegateAdaptor(XCrossMobileAppDelegate.self) private var appDelegate
    @StateObject private var model = XCrossMobileModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            XCrossRootView()
                .environmentObject(model)
                .tint(.indigo)
                .task { await model.becameActive() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.becameActive() } }
                }
                .onOpenURL { url in
                    guard url.scheme == "xcross", url.host == "refresh", url.query == nil else { return }
                    Task { _ = await model.refresh(manual: true) }
                }
        }
    }
}

private enum XCrossImportKind { case ipa, pairing, certificate }

private struct XCrossCertificateFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct XCrossRootView: View {
    @EnvironmentObject private var model: XCrossMobileModel
    @State private var importKind = XCrossImportKind.ipa
    @State private var isImporting = false
    @State private var certificateFile: XCrossCertificateFile?

    var body: some View {
        TabView {
            NavigationStack { dashboard }
                .tabItem { Label("Inicio", systemImage: "square.grid.2x2") }
            NavigationStack { applications }
                .tabItem { Label("Apps", systemImage: "app.badge") }
            NavigationStack { activity }
                .tabItem { Label("Actividad", systemImage: "clock.arrow.circlepath") }
            NavigationStack {
                XCrossSettingsView(importPairing: { beginImport(.pairing) },
                                   importCertificate: { beginImport(.certificate) })
            }
            .tabItem { Label("Ajustes", systemImage: "gearshape") }
        }
        .safeAreaInset(edge: .bottom) {
            if model.isBusy {
                VStack(alignment: .leading, spacing: 12) {
                    if model.needsReturnHome {
                        Label("Ve a la pantalla de Inicio para que iOS termine de reinstalar XCross Mobile. Después, vuelve a abrirla.", systemImage: "iphone.and.arrow.forward")
                            .font(.subheadline.bold()).foregroundStyle(.orange)
                    }
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(model.phase).font(.footnote).lineLimit(2)
                        Spacer(minLength: 0)
                        Button("Cancelar") { model.cancelCurrentOperation() }.font(.footnote)
                    }
                }
                .padding().background(.regularMaterial)
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                switch importKind {
                case .ipa: Task { await model.importIPA(from: url) }
                case .pairing: Task { await model.importPairing(from: url) }
                case .certificate: certificateFile = XCrossCertificateFile(url: url)
                }
            case .failure: model.errorMessage = "No se pudo abrir el archivo seleccionado."
            }
        }
        .sheet(item: $certificateFile) { file in
            XCrossCertificateImportView(url: file.url).environmentObject(model)
        }
        .sheet(item: $model.verificationPrompt) { prompt in
            XCrossVerificationView(prompt: prompt).id(prompt.id).environmentObject(model).interactiveDismissDisabled()
        }
        .sheet(item: $model.accountRepairPrompt) { prompt in
            NavigationStack {
                Form {
                    Section("Apple necesita una confirmación") {
                        Text(prompt.message)
                        Link("Abrir la página de Apple", destination: prompt.url)
                        Button("Continuar con la confirmación") { model.answerRepair(.proceed) }
                    }
                }
                .navigationTitle("Cuenta de Apple")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { model.answerRepair(.cancel) } } }
            }
            .interactiveDismissDisabled()
        }
        .alert("Revisa este paso", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Aceptar", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var dashboard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    XCrossLogo(size: 58)
                    Text("Tus apps, al día.").font(.largeTitle.bold())
                    Text("Firma y renueva desde tu iPhone con tu cuenta de Apple.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    HStack {
                        Text("\(model.state.applications.count) apps").font(.headline)
                        Spacer()
                        Text(model.dueCount == 0 ? "Sin renovaciones próximas" : "\(model.dueCount) por revisar")
                            .font(.caption.bold())
                    }
                    .padding(.top, 10)
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.white)
                .background {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .fill(LinearGradient(colors: [Color(red: 0.55, green: 0.75, blue: 1), .blue, .indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing).opacity(0.82))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .stroke(.white.opacity(0.22), lineWidth: 1)
                        }
                }

                VStack(spacing: 0) {
                    readinessRow("Cuenta de Apple", detail: model.selectedTeam?.name ?? "Inicia sesión en Ajustes",
                                 ready: model.selectedTeam != nil, symbol: "person.crop.circle")
                    Divider().padding(.leading, 46)
                    readinessRow("Emparejamiento", detail: model.hasPairing ? "Guardado en este iPhone" : "Importa el archivo o usa xcm mobile setup",
                                 ready: model.hasPairing, symbol: "cable.connector")
                    Divider().padding(.leading, 46)
                    readinessRow("Conexión local", detail: model.connectionStatus,
                                 ready: model.connectionStatus == "iPhone conectado", symbol: "network")
                }
                .padding(.horizontal, 16).background(.background, in: RoundedRectangle(cornerRadius: 18))

                Button { Task { _ = await model.refresh(manual: true) } } label: {
                    Label("Renovar apps", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.isBusy)

                Button { beginImport(.ipa) } label: {
                    Label("Instalar una IPA", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered).controlSize(.large).disabled(model.isBusy)

                VStack(alignment: .leading, spacing: 8) {
                    Label("Renovación automática", systemImage: "clock.badge.checkmark").font(.headline)
                    Text("XCross revisa las firmas al abrirse y cuando iOS le concede tiempo en segundo plano. Activa la VPN local y los avisos para recuperar una renovación pendiente.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(18).background(.background, in: RoundedRectangle(cornerRadius: 18))
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("XCross Mobile")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func readinessRow(_ title: String, detail: String, ready: Bool, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.indigo).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.bold())
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: ready ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ready ? Color.green : Color.secondary)
                .accessibilityLabel(ready ? "Configurado" : "Pendiente")
        }
        .padding(.vertical, 15)
    }

    private var applications: some View {
        List {
            if model.state.applications.isEmpty {
                ContentUnavailableView("Todavía no hay apps", systemImage: "app.dashed",
                    description: Text("Importa una IPA para firmarla e instalarla."))
            }
            ForEach(model.state.applications) { app in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: app.isSelf ? "arrow.triangle.2.circlepath" : "app.fill")
                            .font(.title2).foregroundStyle(.indigo).frame(width: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.headline)
                            Text(app.isSelf ? "Esta app · \(app.descriptor.version)" : app.descriptor.version)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    if model.state.pending[app.id.uuidString] != nil {
                        Label("Pendiente de verificar en el iPhone", systemImage: "clock")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    LabeledContent("Caducidad", value: app.expirationDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                    if app.refreshedAt != .distantPast {
                        LabeledContent("Última comprobación", value: app.refreshedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let retry = app.nextRetryAt {
                        Text("Próximo intento permitido: \(retry.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Renovar") { Task { _ = await model.refresh(manual: true, only: app.id) } }
                        .buttonStyle(.bordered).disabled(model.isBusy)
                }
                .padding(.vertical, 8)
            }
            Section {
                Text("La vigencia se confirma leyendo los perfiles instalados. Una operación pendiente conserva ese estado hasta que pueda comprobarse.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Mis apps")
        .scrollContentBackground(.hidden)
        .background(XCrossAuroraBackground())
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { beginImport(.ipa) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Importar IPA").disabled(model.isBusy)
            }
        }
    }

    private var activity: some View {
        List {
            if model.state.activity.isEmpty {
                ContentUnavailableView("Aún no hay actividad", systemImage: "clock",
                    description: Text("Aquí aparecerán las instalaciones y renovaciones comprobadas."))
            }
            ForEach(model.state.activity.reversed()) { event in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: event.result == .verified ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(event.result == .verified ? .green : .orange)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(event.applicationName).font(.headline)
                        Text(event.message).font(.subheadline)
                        Text(event.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 5)
            }
        }
        .navigationTitle("Actividad")
        .scrollContentBackground(.hidden)
        .background(XCrossAuroraBackground())
    }

    private func beginImport(_ kind: XCrossImportKind) {
        importKind = kind
        isImporting = true
    }
}

private struct XCrossLogo: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.07, green: 0.07, blue: 0.12), Color(red: 0.03, green: 0.03, blue: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 1))
            // The original XCross mark: two crossing, arrow-ended ribbons.
            ZStack {
                XCrossRibbon(angle: 45)
                XCrossRibbon(angle: -45)
            }
            .frame(width: size * 0.72, height: size * 0.72)
            .foregroundStyle(LinearGradient(colors: [Color(red: 0.72, green: 0.87, blue: 1), .blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .frame(width: size, height: size)
        .shadow(color: .blue.opacity(0.35), radius: 12)
        .accessibilityLabel("XCross")
    }
}

private struct XCrossRibbon: Shape {
    let angle: Double
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        p.move(to: CGPoint(x: w * 0.06, y: h * 0.42))
        p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.42))
        p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.20))
        p.addLine(to: CGPoint(x: w * 0.98, y: h * 0.50))
        p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.80))
        p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.58))
        p.addLine(to: CGPoint(x: w * 0.06, y: h * 0.58))
        p.closeSubpath()
        return p.applying(CGAffineTransform(translationX: w / 2, y: h / 2).rotated(by: angle * .pi / 180).translatedBy(x: -w / 2, y: -h / 2))
    }
}

private struct XCrossSettingsView: View {
    @EnvironmentObject private var model: XCrossMobileModel
    let importPairing: () -> Void
    let importCertificate: () -> Void
    @State private var appleID = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var port = ""

    var body: some View {
        Form {
            Section("Cuenta de Apple") {
                if let account = model.account {
                    LabeledContent("Cuenta", value: account.appleID)
                    Picker("Equipo", selection: Binding(get: { account.selectedTeamIdentifier ?? "" }, set: { value in
                        Task { await model.selectTeam(value) }
                    })) {
                        Text("Selecciona un equipo").tag("")
                        ForEach(account.teams) { team in
                            Text(team.name + (team.isFree ? " · Gratis" : "")).tag(team.identifier)
                        }
                    }
                    Button("Importar certificado del PC (.p12)", action: importCertificate)
                    Button("Cerrar sesión", role: .destructive) { Task { await model.signOut() } }
                } else {
                    TextField("Correo de Apple", text: $appleID)
                        .textContentType(.username).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack(spacing: 8) {
                        Group {
                            if showPassword {
                                TextField("Contraseña", text: $password)
                            } else {
                                SecureField("Contraseña", text: $password)
                            }
                        }
                        .textContentType(.password)
                        Button(showPassword ? "Ocultar" : "Ver") { showPassword.toggle() }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                    Button("Iniciar sesión") {
                        let submitted = password
                        password = ""
                        Task { await model.signIn(appleID: appleID, password: submitted) }
                    }
                    .disabled(appleID.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
                Text("Inicia sesión aquí con tu Apple ID y contraseña. Si Apple solicita verificación, introduce el código de seis dígitos. Utiliza el mismo equipo que firmó XCross Mobile desde el PC.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .disabled(model.isBusy)

            Section("Conexión con este iPhone") {
                LabeledContent("Emparejamiento", value: model.hasPairing ? "Guardado" : "Falta importar")
                Button("Importar archivo de emparejamiento", action: importPairing)
                Button("Comprobar conexión") { Task { await model.checkConnection() } }
                Text(model.connectionStatus).font(.footnote).foregroundStyle(.secondary)
                Link("Instalar y configurar la VPN local", destination: URL(string: "https://docs.sidestore.io/docs/installation/prerequisites.html")!)
                Text("Activa LocalDevVPN y Wi-Fi. El archivo de emparejamiento debe pertenecer a este dispositivo; xcm mobile setup puede prepararlo y transferirlo.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .disabled(model.isBusy)

            Section("Renovación") {
                Toggle("Intentar automáticamente", isOn: Binding(get: { model.state.settings.automaticRefresh }, set: { value in
                    model.updateSettings { $0.automaticRefresh = value }
                }))
                .disabled(model.isBusy)
                Button("Activar avisos de caducidad") { Task { await model.requestNotifications() } }
                Text("Se intenta renovar cuando faltan 48 horas o han pasado 5 días desde la última comprobación. iOS decide cuándo permite ejecutar la tarea en segundo plano.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("Conexión avanzada") {
                Toggle("Usar EMProxy con WireGuard", isOn: Binding(get: { model.state.settings.wireGuardProxy }, set: { value in
                    model.updateSettings { $0.wireGuardProxy = value }
                }))
                Text("Déjalo desactivado para LocalDevVPN. WireGuard requiere su configuración de túnel compatible.")
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Puerto Remote Pairing (0 = automático)", text: $port).keyboardType(.numberPad)
                Button("Guardar puerto") {
                    guard let value = UInt16(port) else { model.errorMessage = "Usa un puerto de 0 a 65535."; return }
                    model.updateSettings { $0.remotePairingPort = value }
                }
            }
            .disabled(model.isBusy)

            Section("XCross Mobile") {
                Text("0.2.0 · Compilación local con xtool")
                Text("Motores: SideSign y Minimuxer. Este proyecto conserva sus licencias y avisos en el código fuente.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Ajustes")
        .scrollContentBackground(.hidden)
        .background(XCrossAuroraBackground())
        .onAppear { port = String(model.state.settings.remotePairingPort) }
    }
}

private struct XCrossAuroraBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.055)
            Circle().fill(Color.blue.opacity(0.18)).frame(width: 280).blur(radius: 70).offset(x: 130, y: -260)
            Circle().fill(Color.indigo.opacity(0.14)).frame(width: 240).blur(radius: 70).offset(x: -150, y: 240)
        }
        .ignoresSafeArea()
    }
}

private struct XCrossVerificationView: View {
    @EnvironmentObject private var model: XCrossMobileModel
    let prompt: XCrossVerificationPrompt
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                if let error = prompt.request.error { Section { Text(error).foregroundStyle(.red) } }
                switch prompt.request {
                case .selectDeliveryMethod(_, let numbers):
                    Section("Elige dónde recibir el código") {
                        Button("Dispositivo de confianza") { model.answerVerification(.requestTrustedDevice) }
                        phoneButtons(numbers)
                    }
                case .trustedDevice:
                    codeSection("Introduce el código que muestra tu dispositivo de confianza.")
                    Section { Button("Enviar otro código") { model.answerVerification(.requestTrustedDevice) } }
                case .sms(let numbers, let activeID, _):
                    codeSection("Introduce el código enviado por SMS a \(numbers.first { $0.id == activeID }?.number ?? "tu número de confianza").")
                    Section("Enviar otro código") { phoneButtons(numbers) }
                case .voice(let numbers, let activeID, _):
                    codeSection("Introduce el código de la llamada a \(numbers.first { $0.id == activeID }?.number ?? "tu número de confianza").")
                    Section("Enviar otro código") { phoneButtons(numbers) }
                }
            }
            .navigationTitle("Verificación de Apple")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { model.answerVerification(.cancel) } } }
        }
    }

    private func codeSection(_ message: String) -> some View {
        Section {
            Text(message).font(.subheadline)
            TextField("Código de seis dígitos", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
            Button("Verificar") { model.answerVerification(.verificationCode(code)) }
                .disabled(code.filter(\.isNumber).count != 6 || code.count != 6)
        }
    }

    @ViewBuilder private func phoneButtons(_ numbers: [TrustedPhoneNumber]) -> some View {
        ForEach(numbers) { phone in
            Button("SMS a \(phone.number)") { model.answerVerification(.requestSMS(phoneID: phone.id)) }
            Button("Llamar a \(phone.number)") { model.answerVerification(.requestVoice(phoneID: phone.id)) }
        }
    }
}

private struct XCrossCertificateImportView: View {
    @EnvironmentObject private var model: XCrossMobileModel
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Certificado del PC") {
                    Text(url.lastPathComponent)
                    SecureField("Contraseña del .p12 (si tiene)", text: $password)
                    Text("Se comprueba que el certificado siga activo en el equipo seleccionado y se guarda en el llavero.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Importar") {
                        let submitted = password
                        password = ""
                        dismiss()
                        Task { await model.importCertificate(from: url, password: submitted) }
                    }
                }
            }
            .navigationTitle("Importar certificado")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
    }
}
