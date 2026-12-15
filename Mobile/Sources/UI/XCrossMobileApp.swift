// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
import UIKit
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
                .task {
                    if ProcessInfo.processInfo.arguments.contains("--xcross-network-diagnostics") {
                        await model.startup()
                        await model.checkConnection()
                    } else {
                        await model.becameActive()
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.becameActive() } }
                }
                .onOpenURL { url in
                    guard url.scheme == "xcross" else { return }
                    if url.host == "refresh", url.query == nil {
                        Task { _ = await model.refresh(manual: true) }
                    } else if url.host == nil {
                        Task { await model.becameActive() }
                    }
                }
        }
    }
}

private enum XCrossImportKind { case ipa, certificate }
private enum XCrossTab: Hashable, CaseIterable { case home, apps, activity, settings }
private enum XCrossAppFilter: String, CaseIterable, Identifiable {
    case all = "Todas"
    case pending = "Pendientes"
    case expiring = "Por vencer"
    var id: String { rawValue }
}
private enum XCrossActivityFilter: String, CaseIterable, Identifiable {
    case all = "Todo"
    case verified = "Correctas"
    case attention = "Avisos"
    var id: String { rawValue }
}

private extension XCrossActivity {
    var displayMessage: String {
        if result == .pending && message == "No se pudo confirmar la renovación. Revisa cuenta, conexión y emparejamiento." {
            return "La conexión local respondió. Apple alcanzó el límite de apps con perfiles gratuitos; libera un espacio y reintenta la instalación."
        }
        return message
    }
}

private struct XCrossCertificateFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct XCrossRootView: View {
    @EnvironmentObject private var model: XCrossMobileModel
    @State private var importKind = XCrossImportKind.ipa
    @State private var isImporting = false
    @State private var certificateFile: XCrossCertificateFile?
    @State private var selectedTab: XCrossTab = .home
    @State private var selectedActivity: XCrossActivity?
    @State private var appQuery = ""
    @State private var appFilter: XCrossAppFilter = .all
    @State private var activityQuery = ""
    @State private var activityFilter: XCrossActivityFilter = .all
    @State private var selectedApplication: XCrossManagedApplication?

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack { dashboard }
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label("Inicio", systemImage: "square.grid.2x2") }
                .tag(XCrossTab.home)
            NavigationStack { applications }
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label("Apps", systemImage: "app.badge") }
                .tag(XCrossTab.apps)
            NavigationStack { activity }
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label("Actividad", systemImage: "clock.arrow.circlepath") }
                .tag(XCrossTab.activity)
            NavigationStack {
                XCrossSettingsView(importCertificate: { beginImport(.certificate) })
            }
            .toolbar(.hidden, for: .tabBar)
            .tabItem { Label("Ajustes", systemImage: "gearshape") }
            .tag(XCrossTab.settings)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: model.isBusy ? 8 : 0) {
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
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                XCrossFloatingTabBar(selection: $selectedTab)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 6)
            .background {
                LinearGradient(colors: [.clear, Color(uiColor: .systemBackground).opacity(0.78)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 125).frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom).allowsHitTesting(false)
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                switch importKind {
                case .ipa: Task { await model.importIPA(from: url) }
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
        .sheet(item: $selectedActivity) { event in
            XCrossActivityDetailView(event: event)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedApplication) { app in
            XCrossManagedAppDetailView(application: app,
                pending: model.state.pending[app.id.uuidString],
                hasOriginal: app.sourceArchive != nil,
                iconURL: model.iconURL(for: app),
                onRenew: { Task { _ = await model.refresh(manual: true, only: app.id) } },
                onRemove: { uninstall in
                    Task { @MainActor in
                        if await model.removeApplication(app.id, uninstallFromDevice: uninstall) {
                            selectedApplication = nil
                        }
                    }
                })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("Revisa este paso", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Aceptar", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var dashboard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                dashboardHero

                if !model.hasPairing || model.connectionStatus != "iPhone conectado" {
                    Button {
                        if model.hasPairing { model.activateLocalVPN() }
                        else { Task { await model.startOnDevicePairing() } }
                    } label: {
                        Label(model.isPairing ? "Enlazando este iPhone…" :
                              (model.hasPairing ? "Activar conexión local" : "Conectar este iPhone"),
                              systemImage: model.hasPairing ? "network" : "cable.connector")
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                    }
                    .xcrossProminentButton().disabled(model.isBusy || model.isPairing)
                } else {
                    Button { Task { _ = await model.refresh(manual: true) } } label: {
                        Label("Renovar apps", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                    }
                    .xcrossProminentButton().disabled(model.isBusy)
                }

                HStack(spacing: 12) {
                    Button { beginImport(.ipa) } label: {
                        Label("Instalar IPA", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity).padding(.vertical, 3)
                    }
                    .xcrossGlassButton().disabled(model.isBusy)

                    Button { Task { await model.startOnDevicePairing() } } label: {
                        Label(model.isPairing ? "Enlazando…" : "Enlazar", systemImage: "cable.connector")
                            .frame(maxWidth: .infinity).padding(.vertical, 3)
                    }
                    .xcrossGlassButton().disabled(model.isBusy || model.isPairing)
                }

                if model.isPairing || model.pairingPIN != nil {
                    pairingCard
                }

                appsPreview
                recentActivityPreview
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Inicio")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { selectedTab = .settings } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("Cuenta y ajustes")
            }
        }
    }

    private var dashboardHero: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                XCrossLogo(size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("XCROSS MOBILE").font(.caption.weight(.bold)).tracking(1.2)
                        .foregroundStyle(.white.opacity(0.76))
                    Text("Tus apps, al día.").font(.title2.bold()).foregroundStyle(.white)
                }
                Spacer(minLength: 0)
            }
            Text("Firma, instala y renueva desde tu iPhone.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.86))

            HStack(spacing: 8) {
                Label(model.connectionStatus == "iPhone conectado" ? "Conexión activa" : "Conexión pendiente",
                      systemImage: model.connectionStatus == "iPhone conectado" ? "checkmark.circle.fill" : "network")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(.white.opacity(0.16), in: Capsule())
                Spacer(minLength: 2)
                Text("\(userApplications.count) \(userApplications.count == 1 ? "app" : "apps")")
                    .font(.caption.weight(.semibold))
                Circle().fill(.white.opacity(0.65)).frame(width: 3, height: 3)
                Text(model.dueCount == 0 ? "Todo al día" : "\(model.dueCount) por revisar")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.18, green: 0.42, blue: 0.92),
                                              Color(red: 0.31, green: 0.31, blue: 0.82),
                                              Color(red: 0.55, green: 0.29, blue: 0.72)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .topTrailing) {
                    Circle().fill(.white.opacity(0.10)).frame(width: 160)
                        .blur(radius: 1).offset(x: 52, y: -76).clipped()
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(.white.opacity(0.2), lineWidth: 1))
        .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: .indigo.opacity(0.16), radius: 18, y: 8)
    }

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(model.pairingPIN == nil ? "Enlace en curso" : "Código de emparejamiento",
                  systemImage: "cable.connector")
                .font(.headline)
            if let hostName = model.pairingHostName {
                LabeledContent("Selecciona esta entrada", value: hostName)
                    .font(.subheadline.weight(.semibold))
                    .textSelection(.enabled)
            }
            Text(model.pairingMessage)
                .font(.subheadline).foregroundStyle(.secondary)
            if let code = model.pairingPIN {
                Text(code).font(.title2.monospacedDigit().bold())
                    .accessibilityLabel("Código de emparejamiento \(code)")
                    .textSelection(.enabled)
            } else if model.isPairing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Esperando a que iOS solicite el enlace…")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .background(.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var appsPreview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tus apps").font(.title3.bold())
                Spacer()
                Button("Ver todas") { selectedTab = .apps }
                    .font(.subheadline.weight(.semibold))
            }
            if userApplications.isEmpty {
                ContentUnavailableView("Aún no hay apps", systemImage: "app.badge.plus",
                    description: Text("Importa una IPA para empezar."))
                    .frame(minHeight: 145)
                    .background(.background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(userApplications.prefix(3))) { app in
                        if app.id != userApplications.first?.id { Divider().padding(.leading, 72) }
                        Button { selectedTab = .apps } label: {
                            HStack(spacing: 13) {
                                appIcon(app, size: 48)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(app.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text(app.descriptor.version).font(.caption).foregroundStyle(.secondary)
                                    if let pending = model.state.pending[app.id.uuidString] {
                                        Text(pending.action == .install ? "Instalación pendiente" : "Renovación pendiente")
                                            .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                Text(app.expirationDate, style: .relative)
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(.background.opacity(0.76), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
    }

    private var recentActivityPreview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Actividad reciente").font(.title3.bold())
                Spacer()
                Button("Ver actividad") { selectedTab = .activity }
                    .font(.subheadline.weight(.semibold))
            }
            if let event = model.state.activity.last {
                Button { selectedActivity = event } label: {
                    HStack(spacing: 12) {
                        Image(systemName: activitySymbol(event.result))
                            .font(.title3).foregroundStyle(activityColor(event.result)).frame(width: 38, height: 38)
                            .background(activityColor(event.result).opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.applicationName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(event.displayMessage).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.opacity(0.76), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(.plain)
                .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            } else {
                Text("Las renovaciones e instalaciones aparecerán aquí.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func appIcon(_ application: XCrossManagedApplication, size: CGFloat = 56) -> some View {
        if let url = model.iconURL(for: application), let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
                .accessibilityLabel("Icono de \(application.name)")
        } else if application.isSelf {
            XCrossLogo(size: size)
        } else {
            Image(systemName: "app.fill")
                .font(.title2).foregroundStyle(.indigo)
                .frame(width: size, height: size)
                .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
                .accessibilityLabel("Icono no disponible para \(application.name)")
        }
    }

    private func activitySymbol(_ result: XCrossActivity.Result) -> String {
        switch result {
        case .verified: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .pending, .started: "clock.fill"
        }
    }

    private func activityColor(_ result: XCrossActivity.Result) -> Color {
        switch result {
        case .verified: .green
        case .failed: .red
        case .pending, .started: .orange
        }
    }

    private var applications: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if userApplications.isEmpty {
                    ContentUnavailableView("Todavía no hay apps", systemImage: "app.badge.plus",
                        description: Text("Importa una IPA para firmarla e instalarla."))
                        .padding(.top, 50)
                } else {
                    Text("Consulta versiones, caducidad y estado de instalación.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Buscar una app", text: $appQuery)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !appQuery.isEmpty {
                            Button { appQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .accessibilityLabel("Borrar búsqueda")
                        }
                    }
                    .padding(12).background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Picker("Filtrar apps", selection: $appFilter) {
                        ForEach(XCrossAppFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
                    }
                    .pickerStyle(.segmented)

                    Text("\(visibleApplications.count) \(visibleApplications.count == 1 ? "app" : "apps")")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, 2)
                    if visibleApplications.isEmpty {
                        ContentUnavailableView("No hay apps con este filtro", systemImage: "line.3.horizontal.decrease.circle",
                            description: Text("Prueba otro filtro o cambia la búsqueda."))
                            .padding(.top, 20)
                    } else {
                        ForEach(visibleApplications) { app in appCard(app) }
                    }

                    Text("Una renovación se confirma leyendo el perfil instalado. Si Apple rechaza una instalación por el límite de perfiles gratuitos, libera un espacio y reinténtala desde su ficha.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 3).padding(.top, 4)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Apps")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { beginImport(.ipa) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Importar IPA").disabled(model.isBusy)
            }
        }
    }

    private var visibleApplications: [XCrossManagedApplication] {
        userApplications.filter { app in
            let matchesQuery = appQuery.isEmpty || app.name.localizedCaseInsensitiveContains(appQuery) ||
                app.descriptor.installedBundleIdentifier.localizedCaseInsensitiveContains(appQuery)
            let pending = model.state.pending[app.id.uuidString] != nil
            let matchesFilter: Bool
            switch appFilter {
            case .all: matchesFilter = true
            case .pending: matchesFilter = pending
            case .expiring: matchesFilter = app.expirationDate.timeIntervalSinceNow <= 48 * 60 * 60
            }
            return matchesQuery && matchesFilter
        }
        .sorted { left, right in
            let leftPending = model.state.pending[left.id.uuidString] != nil
            let rightPending = model.state.pending[right.id.uuidString] != nil
            if leftPending != rightPending { return leftPending }
            return left.expirationDate < right.expirationDate
        }
    }

    private var userApplications: [XCrossManagedApplication] {
        model.state.applications.filter { !$0.isSelf }
    }

    private func appCard(_ app: XCrossManagedApplication) -> some View {
        let pending = model.state.pending[app.id.uuidString]
        let needsInstallRetry = pending.map { $0.action == .install && !$0.installationConfirmed } ?? false
        let isExpired = app.expirationDate <= Date()
        let warning = pending != nil || isExpired || app.expirationDate.timeIntervalSinceNow < 48 * 60 * 60
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                appIcon(app, size: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text("Versión \(app.descriptor.version)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                Image(systemName: pending != nil ? "clock.fill" : (isExpired ? "exclamationmark.circle.fill" : "checkmark.circle.fill"))
                    .font(.title3).foregroundStyle(pending != nil ? .orange : (isExpired ? .red : .green))
                    .accessibilityLabel(pending != nil ? "Pendiente" : (isExpired ? "Caducada" : "Instalada"))
            }

            if let pending {
                Label(pending.action == .install ? "Instalación pendiente" : "Renovación pendiente",
                      systemImage: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isExpired ? "Caducó" : "Caduca")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(app.expirationDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                }
                Spacer()
                Text(isExpired ? "Vencida" : "en \(app.expirationDate, style: .relative)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(warning ? .orange : .secondary)
            }

            HStack(spacing: 10) {
                Button(needsInstallRetry ? "Reintentar instalación" : "Renovar") {
                    Task { _ = await model.refresh(manual: true, only: app.id) }
                }
                .xcrossProminentButton().disabled(model.isBusy)
                Button("Detalles") { selectedApplication = app }
                    .xcrossGlassButton().disabled(model.isBusy)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.82), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var activity: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Instalaciones y renovaciones recientes.")
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Buscar en la actividad", text: $activityQuery)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !activityQuery.isEmpty {
                        Button { activityQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .accessibilityLabel("Borrar búsqueda")
                    }
                }
                .padding(12).background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Picker("Filtrar actividad", selection: $activityFilter) {
                    ForEach(XCrossActivityFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
                }
                .pickerStyle(.segmented)

                if visibleActivity.isEmpty {
                    ContentUnavailableView(activityQuery.isEmpty ? "Sin actividad en este filtro" : "No hay coincidencias",
                        systemImage: "clock", description: Text("Prueba otro filtro o busca otra app."))
                        .padding(.top, 38)
                } else {
                    Text("\(visibleActivity.count) registros")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
                    ForEach(visibleActivity) { event in
                        Button { selectedActivity = event } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: activitySymbol(event.result))
                                    .font(.title3).foregroundStyle(activityColor(event.result))
                                    .frame(width: 42, height: 42)
                                    .background(activityColor(event.result).opacity(0.13), in: Circle())
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(event.applicationName).font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer(minLength: 3)
                                        Text(event.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(event.displayMessage).font(.subheadline).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading).lineLimit(3)
                                    Text(event.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                                    .padding(.top, 12)
                            }
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background.opacity(0.82), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Actividad")
        .navigationBarTitleDisplayMode(.large)
    }

    private var visibleActivity: [XCrossActivity] {
        model.state.activity.reversed().filter { event in
            let matchesQuery = activityQuery.isEmpty || event.applicationName.localizedCaseInsensitiveContains(activityQuery) ||
                event.message.localizedCaseInsensitiveContains(activityQuery)
            let matchesFilter: Bool
            switch activityFilter {
            case .all: matchesFilter = true
            case .verified: matchesFilter = event.result == .verified
            case .attention: matchesFilter = event.result == .failed || event.result == .pending || event.result == .started
            }
            return matchesQuery && matchesFilter
        }
    }

    private func beginImport(_ kind: XCrossImportKind) {
        importKind = kind
        isImporting = true
    }
}

private struct XCrossLogo: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = UIImage(contentsOfFile: Bundle.main.url(forResource: "AppIcon60x60@3x", withExtension: "png")?.path ?? "") {
                Image(uiImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "arrow.up.right.and.arrow.down.left")
                    .resizable().scaledToFit().padding(size * 0.22)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .shadow(color: .blue.opacity(0.25), radius: 8)
        .accessibilityLabel("XCross")
    }
}

private extension XCrossTab {
    var title: String {
        switch self {
        case .home: "Inicio"
        case .apps: "Apps"
        case .activity: "Actividad"
        case .settings: "Ajustes"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .apps: "square.stack.3d.up.fill"
        case .activity: "clock.arrow.circlepath"
        case .settings: "slider.horizontal.3"
        }
    }
}

private struct XCrossFloatingTabBar: View {
    @Binding var selection: XCrossTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace

    var body: some View {
        HStack(spacing: 3) {
            ForEach(XCrossTab.allCases, id: \.self) { tab in
                Button { select(tab) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.symbol).font(.system(size: 18, weight: .semibold))
                        Text(tab.title).font(.caption2.weight(selection == tab ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(selection == tab ? Color.accentColor : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Capsule())
                    .background {
                        if selection == tab {
                            Capsule().fill(Color.accentColor.opacity(0.14))
                                .matchedGeometryEffect(id: "selected-tab", in: selectionNamespace)
                        }
                    }
                }
                .buttonStyle(XCrossTabPressStyle())
                .accessibilityLabel(tab.title)
                .accessibilityValue(selection == tab ? "Seleccionada" : "")
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.primary.opacity(0.08), lineWidth: 0.8))
        .xcrossGlassCard(in: Capsule())
        .shadow(color: .black.opacity(0.16), radius: 18, y: 7)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection)
    }

    private func select(_ tab: XCrossTab) {
        guard !reduceMotion else { selection = tab; return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) { selection = tab }
    }
}

private struct XCrossTabPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78),
                       value: configuration.isPressed)
    }
}

private struct XCrossActivityDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let event: XCrossActivity

    private var symbol: String {
        switch event.result {
        case .verified: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .pending, .started: "clock.fill"
        }
    }

    private var tint: Color {
        switch event.result {
        case .verified: .green
        case .failed: .red
        case .pending, .started: .orange
        }
    }

    private var resultTitle: String {
        switch event.result {
        case .verified: "Completada"
        case .failed: "Necesita atención"
        case .pending: "Pendiente de verificar"
        case .started: "Iniciada"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    Image(systemName: symbol).font(.largeTitle).foregroundStyle(tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.applicationName).font(.title3.bold())
                        Text(resultTitle).font(.subheadline).foregroundStyle(tint)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Detalle").font(.headline)
                    Text(event.displayMessage).font(.body).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Fecha").font(.caption).foregroundStyle(.secondary)
                    Text(event.date.formatted(date: .complete, time: .standard))
                        .font(.subheadline.monospacedDigit())
                }
                Spacer(minLength: 0)
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Actividad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } } }
        }
    }
}

private struct XCrossManagedAppDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showsRemovalOptions = false
    let application: XCrossManagedApplication
    let pending: XCrossPendingOperation?
    let hasOriginal: Bool
    let iconURL: URL?
    let onRenew: () -> Void
    let onRemove: (Bool) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        if let iconURL, let icon = UIImage(contentsOfFile: iconURL.path) {
                            Image(uiImage: icon).resizable().scaledToFill()
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                        } else {
                            Image(systemName: "app.fill").font(.largeTitle).foregroundStyle(.indigo)
                                .frame(width: 58, height: 58)
                                .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(application.name).font(.title3.bold())
                            Text("Versión \(application.descriptor.version)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    VStack(spacing: 0) {
                        detailRow("Estado", statusText)
                        Divider()
                        detailRow("Caducidad", application.expirationDate.formatted(date: .complete, time: .shortened))
                        Divider()
                        detailRow("Última comprobación", lastCheckedText)
                        Divider()
                        detailRow("Equipo", application.descriptor.teamIdentifier)
                        Divider()
                        detailRow("Perfiles", "\(application.descriptor.components.count)")
                        Divider()
                        detailRow("Bundle ID original", application.descriptor.originalBundleIdentifier)
                        Divider()
                        detailRow("Bundle ID instalado", application.descriptor.installedBundleIdentifier)
                        Divider()
                        detailRow("IPA original", hasOriginal ? "Guardada en este iPhone" : "No disponible")
                    }
                    .padding(.horizontal, 14)
                    .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .xcrossGlassCard(in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Componentes firmados").font(.headline)
                        ForEach(application.descriptor.components, id: \.bundleIdentifier) { component in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(component.bundleIdentifier).font(.caption.weight(.semibold))
                                    .textSelection(.enabled)
                                Text("Certificado \(component.certificateSerialNumber) · vence \(component.expirationDate.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }

                    if let pending {
                        Text(pending.action == .install
                            ? "La instalación quedó pendiente. Revisa el mensaje de Apple; cuando lo resuelvas, puedes reintentar sin importar la IPA otra vez."
                            : "XCross aún no ha podido confirmar el perfil instalado.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Button(pending?.action == .install ? "Reintentar instalación" : "Renovar app", action: onRenew)
                        .xcrossProminentButton()
                    Button("Quitar app", role: .destructive) { showsRemovalOptions = true }
                        .xcrossGlassButton()
                }
                .padding(18)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Detalles de la app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } } }
            .confirmationDialog("Quitar \(application.name)", isPresented: $showsRemovalOptions,
                                titleVisibility: .visible) {
                Button("Desinstalar del iPhone y quitar de XCross", role: .destructive) { onRemove(true) }
                Button("Quitar solo de XCross", role: .destructive) { onRemove(false) }
                Button("Cancelar", role: .cancel) { }
            } message: {
                Text("Quitar de XCross borra la IPA original guardada. Si dejas la app instalada, no podrás renovarla desde XCross hasta importar otra IPA.")
            }
        }
    }

    private var statusText: String {
        if pending != nil { return "Pendiente de verificar" }
        if application.expirationDate <= Date() { return "Caducada" }
        return "Instalada y registrada"
    }

    private var lastCheckedText: String {
        application.refreshedAt == .distantPast ? "Sin comprobar" :
            application.refreshedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.subheadline).padding(.vertical, 12)
    }
}

private struct XCrossGlassCardModifier<S: Shape>: ViewModifier {
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(true), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.06), lineWidth: 0.7))
        }
    }
}

private struct XCrossProminentButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

private struct XCrossGlassButtonModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private extension View {
    func xcrossGlassCard<S: Shape>(in shape: S) -> some View {
        modifier(XCrossGlassCardModifier(shape: shape))
    }

    func xcrossProminentButton() -> some View {
        modifier(XCrossProminentButtonModifier())
    }

    func xcrossGlassButton() -> some View {
        modifier(XCrossGlassButtonModifier())
    }
}

private struct XCrossSettingsView: View {
    @EnvironmentObject private var model: XCrossMobileModel
    let importCertificate: () -> Void
    @State private var appleID = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var port = "0"

    var body: some View {
        Form {
            Section {
                if let account = model.account {
                    LabeledContent {
                        Text(account.appleID).foregroundStyle(.secondary).textSelection(.enabled)
                    } label: {
                        Label("Apple ID", systemImage: "person.crop.circle")
                    }
                    LabeledContent("Sesión", value: "Guardada en este iPhone")
                    Picker("Equipo de firma", selection: Binding(get: { account.selectedTeamIdentifier ?? "" }, set: { value in
                        Task { await model.selectTeam(value) }
                    })) {
                        Text("Selecciona un equipo").tag("")
                        ForEach(account.teams) { team in
                            Text(team.name + (team.isFree ? " · Gratis" : "")).tag(team.identifier)
                        }
                    }
                    LabeledContent("Certificado", value: account.certificateSerialNumber == nil ? "Se configurará al firmar" : "Disponible")
                    Button { importCertificate() } label: {
                        Label("Importar certificado .p12", systemImage: "key.horizontal")
                    }
                    Button("Cerrar sesión", role: .destructive) { Task { await model.signOut() } }
                } else {
                    Label("Inicia sesión para firmar", systemImage: "person.crop.circle.badge.plus")
                        .font(.headline)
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
                    Button {
                        let submitted = password
                        password = ""
                        Task { await model.signIn(appleID: appleID, password: submitted) }
                    } label: { Label("Iniciar sesión", systemImage: "arrow.right.circle.fill") }
                    .disabled(appleID.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
            } header: {
                Label("Apple ID y sesión", systemImage: "person.crop.circle")
            } footer: {
                Text("La contraseña no se conserva. Apple puede pedir un código de verificación. Para mantener los datos de XCross, usa el mismo equipo que instaló esta app.")
            }
            .disabled(model.isBusy)

            Section {
                HStack(spacing: 12) {
                    Image(systemName: model.connectionStatus == "iPhone conectado" ? "checkmark.circle.fill" : "network")
                        .font(.title2).foregroundStyle(model.connectionStatus == "iPhone conectado" ? .green : .orange)
                        .frame(width: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.connectionStatus == "iPhone conectado" ? "Conexión activa" : "Conexión local")
                            .font(.headline)
                        Text(model.connectionStatus).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Emparejamiento", value: model.hasPairing ? "Guardado en este iPhone" : "Pendiente")
                if model.connectionStatus != "iPhone conectado" {
                    Button { model.activateLocalVPN() } label: {
                        Label("Abrir LocalDevVPN", systemImage: "network")
                    }
                    .disabled(model.isBusy || model.isPairing)
                }
                Button { Task { await model.checkConnection() } } label: {
                    Label("Comprobar conexión", systemImage: "arrow.triangle.2.circlepath")
                }
                Button {
                    Task { await model.startOnDevicePairing() }
                } label: {
                    Label(model.isPairing ? "Esperando autorización…" :
                          (model.hasPairing ? "Volver a enlazar" : "Iniciar emparejamiento"),
                          systemImage: "cable.connector")
                }
                .disabled(model.isBusy || model.isPairing)
                if model.isPairing || model.pairingPIN != nil {
                    Text(model.pairingMessage).font(.footnote).foregroundStyle(.secondary)
                    if let hostName = model.pairingHostName {
                        LabeledContent("Entrada actual", value: hostName)
                            .font(.subheadline.weight(.semibold))
                            .textSelection(.enabled)
                    }
                    if let code = model.pairingPIN {
                        Text(code).font(.title2.monospacedDigit().bold()).textSelection(.enabled)
                    } else if model.isPairing {
                        Label("Esperando la solicitud desde Macs enlazados…", systemImage: "hourglass")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Label("Conexión local", systemImage: "network")
            } footer: {
                Text(model.hasPairing
                    ? "La conexión se confirma con una lectura del iPhone, no solo por el indicador de VPN. LocalDevVPN gestiona el túnel."
                    : "Inicia el enlace en Inicio y toca la entrada con el nombre único que XCross muestra. Las entradas XCross Mobile de intentos anteriores ya no sirven.")
            }
            .disabled(model.isBusy)

            Section {
                Toggle("Intentar automáticamente", isOn: Binding(get: { model.state.settings.automaticRefresh }, set: { value in
                    model.updateSettings { $0.automaticRefresh = value }
                }))
                .disabled(model.isBusy)
                Button { Task { await model.requestNotifications() } } label: {
                    Label("Avisos de caducidad", systemImage: "bell.badge")
                }
            } header: {
                Label("Renovación", systemImage: "arrow.clockwise")
            } footer: {
                Text("XCross revisa las apps al abrirse y cuando iOS le da tiempo en segundo plano. Las IPA importadas aquí se guardan para volver a firmarlas si hace falta.")
            }

            Section {
                DisclosureGroup("Opciones avanzadas") {
                    Text("Deja el puerto en 0 para que XCross lo detecte automáticamente.")
                        .font(.footnote).foregroundStyle(.secondary)
                    TextField("Puerto Remote Pairing", text: $port).keyboardType(.numberPad)
                    Button("Guardar puerto") {
                        guard let value = UInt16(port) else { model.errorMessage = "Usa un puerto de 0 a 65535."; return }
                        model.updateSettings { $0.remotePairingPort = value }
                    }
                }
            } header: {
                Label("Avanzado", systemImage: "slider.horizontal.3")
            }
            .disabled(model.isBusy)

            Section {
                LabeledContent("Versión", value: appVersion)
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                Text("Firma y renovación local con SideSign y Minimuxer.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Label("Acerca de XCross", systemImage: "info.circle")
            }
        }
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.large)
        .onAppear { port = String(model.state.settings.remotePairingPort) }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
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
