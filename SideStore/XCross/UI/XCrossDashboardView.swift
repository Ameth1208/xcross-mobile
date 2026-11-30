// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import SwiftUI
import UIKit

@MainActor
struct XCrossDashboardView: View {
    @StateObject private var model = XCrossDashboardModel()
    @ObservedObject private var refresh = XCrossRefreshCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsHelp = false

    let onImport: () -> Void
    let onApps: () -> Void
    let onSettings: () -> Void
    let onRefresh: () -> Void

    private let accent = Color(red: 0.24, green: 0.43, blue: 0.97)

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    renewalCard
                    actionButtons
                    readinessCard
                    appsCard
                    activityCard
                    Text(XCrossText.text("Tu cuenta de Apple · Tus aplicaciones · Sin suscripción a XCross", "Your Apple account · Your apps · No XCross subscription"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 8)
                }
                .padding(20)
                .frame(maxWidth: 650)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("XCross Mobile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    SwiftUI.Button { showsHelp = true } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .accessibilityLabel(XCrossText.text("Ayuda y créditos", "Help and credits"))
                }
            }
            .sheet(isPresented: $showsHelp) { helpSheet }
            .onAppear { model.reload() }
            .task {
                await refresh.reconcileAfterLaunch()
                if UserDefaults.standard.hasCompletedOnboarding,
                   model.isSignedIn, model.hasPairing {
                    _ = await refresh.refreshDue()
                    model.reload()
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { model.reload() }
            }
            .onChange(of: refresh.isRefreshing) { _ in model.reload() }
        }
        .navigationViewStyle(.stack)
        .tint(accent)
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image("XCrossMark")
                .resizable()
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(XCrossText.text("Tus apps, al día.", "Keep your apps ready."))
                    .font(.title2.bold())
                Text(XCrossText.text("Firma y renovación desde tu iPhone", "Sign and refresh from your iPhone"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var renewalCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top) {
                Image(systemName: refresh.isRefreshing ? "arrow.triangle.2.circlepath" : "checkmark.shield")
                    .font(.title2)
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(XCrossText.text("Renovación automática", "Automatic refresh"))
                        .font(.headline)
                    Text(XCrossText.text("Empieza con 48 horas de margen", "Starts with a 48-hour margin"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle(XCrossText.text("Renovación automática", "Automatic refresh"), isOn: Binding(
                    get: { refresh.automaticRefreshEnabled },
                    set: { refresh.automaticRefreshEnabled = $0 }
                ))
                .labelsHidden()
            }
            Divider()
            HStack(spacing: 10) {
                if refresh.isRefreshing { ProgressView() }
                Text(refresh.statusMessage)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(XCrossText.text("iOS decide cuándo permite trabajar en segundo plano. Abre la app si recibes un aviso de caducidad.",
                                "iOS decides when background work can run. Open the app if you receive an expiry reminder."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            SwiftUI.Button(action: onImport) {
                Label(XCrossText.text("Importar IPA", "Import IPA"), systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .padding(11)
            }
            .buttonStyle(.borderedProminent)
            .disabled(refresh.isRefreshing)
            SwiftUI.Button(action: onRefresh) {
                Label(XCrossText.text("Renovar ahora", "Refresh now"), systemImage: "arrow.clockwise")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .padding(9)
            }
            .buttonStyle(.bordered)
            .disabled(refresh.isRefreshing || model.apps.isEmpty)
        }
    }

    private var readinessCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(XCrossText.text("Antes de renovar", "Before refreshing")).font(.headline)
            readinessRow(XCrossText.text("Cuenta de Apple", "Apple account"),
                         detail: model.isSignedIn ? XCrossText.text("Sesión guardada", "Session saved") : XCrossText.text("Inicia sesión en Ajustes", "Sign in in Settings"),
                         ready: model.isSignedIn, symbol: "person.crop.circle")
            readinessRow(XCrossText.text("Emparejamiento", "Pairing"),
                         detail: model.hasPairing ? XCrossText.text("Archivo importado", "File imported") : XCrossText.text("Importa el archivo de tu dispositivo", "Import your device's file"),
                         ready: model.hasPairing, symbol: "link")
            readinessRow(XCrossText.text("Conexión local", "Local connection"), detail: connectionText,
                         ready: model.connection == .connected, symbol: "wifi")
            if model.backgroundStatus != .available {
                Text(XCrossText.text("La actualización en segundo plano no está disponible. Revisa Ajustes de iOS y el modo de bajo consumo.",
                                    "Background App Refresh is unavailable. Check iOS Settings and Low Power Mode."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error = model.bootstrapError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                SwiftUI.Button(XCrossText.text("Comprobar conexión", "Check connection")) {
                    Task { await model.checkConnection() }
                }
                .disabled(model.connection == .checking || refresh.isRefreshing)
                Spacer()
                SwiftUI.Button(XCrossText.text("Configurar", "Settings"), action: onSettings)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private func readinessRow(_ title: String, detail: String, ready: Bool, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 5)
            Image(systemName: ready ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ready ? Color.green : Color.secondary)
                .accessibilityLabel(ready ? XCrossText.text("Listo", "Ready") : XCrossText.text("Pendiente", "Pending"))
        }
    }

    private var connectionText: String {
        switch model.connection {
        case .unchecked: return XCrossText.text("Activa LocalDevVPN y comprueba", "Enable LocalDevVPN, then check")
        case .checking: return XCrossText.text("Comprobando…", "Checking…")
        case .connected: return XCrossText.text("Dispositivo accesible", "Device reachable")
        case .unavailable: return XCrossText.text("Revisa la VPN, Wi-Fi y el emparejamiento", "Check VPN, Wi-Fi and pairing")
        }
    }

    private var appsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(XCrossText.text("Aplicaciones", "Applications")).font(.headline)
                Spacer()
                SwiftUI.Button(XCrossText.text("Gestionar", "Manage"), action: onApps).font(.subheadline)
            }
            if let error = model.dataError {
                Text(error).foregroundStyle(.orange).font(.subheadline)
            } else if model.apps.isEmpty {
                Text(XCrossText.text("Las apps instaladas aparecerán aquí con su fecha real de caducidad.",
                                    "Installed apps will appear here with their actual expiry date."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(model.apps) { app in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: app.isHost ? "arrow.triangle.2.circlepath.circle.fill" : "app.fill")
                            .font(.title2).foregroundStyle(accent).frame(width: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.isHost ? "XCross Mobile" : app.name).font(.subheadline.weight(.semibold))
                            Text(app.expirationDate, style: .date).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(app.expiryLabel).font(.caption.weight(.semibold))
                            .foregroundStyle(app.needsAttention ? Color.orange : Color.green)
                    }
                    ProgressView(value: app.validityFraction)
                        .tint(app.needsAttention ? .orange : .green)
                        .accessibilityLabel(XCrossText.text("Vigencia de la firma", "Signature validity"))
                }
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(XCrossText.text("Actividad", "Activity")).font(.headline)
            if refresh.journal.isEmpty {
                Text(XCrossText.text("Todavía no hay renovaciones registradas.", "No refresh attempts recorded yet."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(refresh.journal.prefix(8).enumerated()), id: \.offset) { entry in
                XCrossRefreshEventRow(event: entry.element)
            }
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var helpSheet: some View {
        NavigationView {
            List {
                Section(XCrossText.text("Primera instalación", "First installation")) {
                    Text(XCrossText.text("1. Instala LocalDevVPN desde su enlace oficial y activa su conexión.", "1. Install LocalDevVPN from its official link and connect it."))
                    Text(XCrossText.text("2. Importa el emparejamiento y usa la misma cuenta de Apple que en Windows.", "2. Import pairing and use the same Apple account as on Windows."))
                    Text(XCrossText.text("3. Pulsa Renovar ahora y comprueba la nueva caducidad antes de importar otras apps.", "3. Tap Refresh now and check the new expiry before importing other apps."))
                }
                Section(XCrossText.text("Automatización", "Automation")) {
                    Text(XCrossText.text("Puedes crear una automatización personal en Atajos que ejecute Renovar apps de XCross Mobile al conectar el cargador. Esta acción abre la app y necesita el iPhone desbloqueado y la VPN local activa.",
                                        "You can create a personal Shortcuts automation that runs XCross Mobile's Renovar apps when connecting a charger. This action opens the app and needs an unlocked iPhone and the local VPN enabled."))
                    Text(XCrossText.text("La cuenta gratuita mantiene el límite de siete días. Si XCross Mobile caduca, reinstálala desde Windows conservando la misma identidad.",
                                        "A free account keeps the seven-day limit. If XCross Mobile expires, reinstall it from Windows with the same identity."))
                }
                Section(XCrossText.text("Proyecto y créditos", "Project and credits")) {
                    Text("XCross Mobile \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")")
                    Text(XCrossText.text("Derivado de SideStore y AltStore. El motor de firma utiliza SideSign y Minimuxer. Licencia AGPL-3.0; avisos y código fuente incluidos en el proyecto.",
                                        "Derived from SideStore and AltStore. The signing engine uses SideSign and Minimuxer. AGPL-3.0; notices and source code are included in the project."))
                    Link("SideStore", destination: URL(string: "https://github.com/SideStore/SideStore")!)
                    Link(XCrossText.text("Guía de conexión local", "Local connection guide"), destination: URL(string: "https://docs.sidestore.io/docs/installation/prerequisites.html")!)
                }
            }
            .navigationTitle(XCrossText.text("Ayuda", "Help"))
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                SwiftUI.Button(XCrossText.text("Listo", "Done")) { showsHelp = false }
            } }
        }
    }
}
