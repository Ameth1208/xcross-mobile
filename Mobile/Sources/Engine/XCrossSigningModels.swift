// XCross Mobile. AGPL-3.0; uses the vendored SideSign signing implementation.
import Foundation

struct XCrossSigningTeam: Codable, Sendable, Identifiable, Equatable {
    let identifier: String
    let name: String
    let isFree: Bool
    var id: String { identifier }
}

struct XCrossSigningAccount: Codable, Sendable, Equatable {
    let appleID: String
    let teams: [XCrossSigningTeam]
    let selectedTeamIdentifier: String?
    let certificateSerialNumber: String?
}

/// Public provisioning material only. Private keys and Apple tokens never enter
/// the app's JSON store or this structure.
struct XCrossSignedComponent: Codable, Sendable, Equatable {
    let originalBundleIdentifier: String
    let bundleIdentifier: String
    let teamIdentifier: String
    let certificateSerialNumber: String
    let profileData: Data
    let profileUUID: String
    let expirationDate: Date
}

struct XCrossAppDescriptor: Codable, Sendable, Equatable {
    let name: String
    let version: String
    let originalBundleIdentifier: String
    let installedBundleIdentifier: String
    let teamIdentifier: String
    let components: [XCrossSignedComponent]

    /// An extension can expire before its containing app.
    var expirationDate: Date { components.map(\.expirationDate).min() ?? .distantPast }
}

/// A signed output is not an installation receipt. The transport must install
/// it, read the device's actual profiles, and verify them before reporting success.
struct XCrossSignedIPA: Codable, Sendable {
    let ipaURL: URL
    let workspaceURL: URL
    let descriptor: XCrossAppDescriptor
    let iconData: Data?
}

enum XCrossSigningError: Error, LocalizedError, Sendable, Equatable {
    case busy
    case anisetteUnavailable
    case notAuthenticated
    case sessionExpired
    case selectTeam
    case unknownTeam
    case noTeams
    case invalidDevice
    case invalidIPA(String)
    case unsupportedEmbeddedApp(String)
    case encryptedApp
    case invalidHostIdentity
    case differentHostTeam
    case missingSigningCertificate
    case certificateLimit
    case requiresResigning
    case invalidProfile(String)
    case profileNotExtended(String)
    case missingAppGroups(String)
    case unsupportedTeam
    case keychain(Int32)

    var errorDescription: String? {
        switch self {
        case .busy:
            return "Ya hay una operación de firma o autenticación en curso."
        case .anisetteUnavailable:
            return "El servicio Anisette no está disponible. Comprueba tu conexión e inténtalo más tarde."
        case .notAuthenticated:
            return "Inicia sesión con tu cuenta de Apple para renovar las apps."
        case .sessionExpired:
            return "La sesión de Apple ha caducado. Inicia sesión de nuevo en XCross Mobile."
        case .selectTeam:
            return "Selecciona el equipo de desarrollo de tu cuenta de Apple."
        case .unknownTeam:
            return "El equipo seleccionado no pertenece a la cuenta autenticada."
        case .noTeams:
            return "Apple no ha devuelto ningún equipo de desarrollo para esta cuenta."
        case .invalidDevice:
            return "No se ha podido obtener un UDID válido de este dispositivo. Revisa el emparejamiento."
        case .invalidIPA(let detail):
            return "No se puede preparar esta IPA: \(detail)"
        case .unsupportedEmbeddedApp(let name):
            return "La IPA contiene una app integrada que esta versión no puede aprovisionar: \(name)."
        case .encryptedApp:
            return "La app está cifrada con DRM. Necesitas una IPA que permita su instalación con firma de desarrollo."
        case .invalidHostIdentity:
            return "La identidad instalada de XCross Mobile no coincide con su firma. No se cambiará su contenedor de datos."
        case .differentHostTeam:
            return "Inicia sesión con el mismo equipo de Apple que instaló XCross Mobile desde el PC."
        case .missingSigningCertificate:
            return "No se dispone de una clave privada válida para firmar esta app."
        case .certificateLimit:
            return "Apple no permite crear otro certificado de desarrollo. Importa el certificado .p12 usado desde el PC o gestiona tus certificados en Apple; XCross no revoca certificados automáticamente."
        case .requiresResigning:
            return "Esta app necesita una firma completa y reinstalación; renovar sólo su perfil no basta."
        case .invalidProfile(let identifier):
            return "Apple ha devuelto un perfil que no corresponde a la app, al equipo, al dispositivo o al certificado: \(identifier)."
        case .profileNotExtended(let identifier):
            return "El perfil recibido no amplía la caducidad de \(identifier). La renovación no se ha confirmado."
        case .missingAppGroups(let identifier):
            return "El perfil no conserva los grupos de datos requeridos por \(identifier)."
        case .unsupportedTeam:
            return "No se reconoce el tipo de equipo de desarrollo devuelto por Apple."
        case .keychain(let status):
            return "No se ha podido acceder al llavero de iOS (\(status)). Desbloquea el teléfono y vuelve a intentarlo."
        }
    }
}
