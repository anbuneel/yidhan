import Foundation
import Supabase
import YidhanCore
import YidhanStore

/// Builds the app's session from its Info.plist. With no configuration the session has no
/// gateway: no Supabase client and no URL session are created, so nothing can reach the
/// network.
public enum SessionFactory {
    /// - Parameter background: `beginBackgroundTask`, from the app. Nil in tests.
    @MainActor
    public static func makeSession(
        infoDictionary: [String: Any]?,
        urlSession: @autoclosure () -> URLSession = SupabaseAuthGateway.makeURLSession(),
        storage: @autoclosure () -> any AuthLocalStorage = KeychainLocalStorage(service: "com.yidhan.app.auth"),
        background: (any BackgroundTaskRunner)? = nil
    ) -> AppSession {
        guard let configuration = SupabaseConfiguration(infoDictionary: infoDictionary) else {
            return AppSession(gateway: nil)
        }
        #if os(iOS)
        let webSession: (any WebAuthenticationSession)? = SystemWebAuthenticationSession()
        #else
        let webSession: (any WebAuthenticationSession)? = nil
        #endif
        let gateway = SupabaseAuthGateway(configuration: configuration, urlSession: urlSession(), storage: storage(), webSession: webSession)
        #if os(iOS)
        let keyRecords: KeyRecordCopy? = .system()
        #else
        let keyRecords: KeyRecordCopy? = nil
        #endif
        let clientVersionGate = ClientVersionGate(
            clientVersion: ClientVersionGuard.clientVersion(from: infoDictionary),
            storage: UserDefaultsClientVersionFloorStorage()
        )
        let appSession = AppSession(gateway: gateway, keyRecords: keyRecords, clientVersionGate: clientVersionGate)
        appSession.attachSync(makeSyncHost(
            gateway: gateway,
            configuration: configuration,
            testAccount: TestAccountSetting(infoDictionary: infoDictionary),
            clientVersionGate: clientVersionGate,
            makeReachability: { PathReachability() },
            background: background
        ))
        return appSession
    }

    /// The sync engine's owner (168-5), over the gateway's client. Only the test account
    /// ever gets parts: `NoteSyncHost` asks `EditingPermission` before it calls
    /// `makeParts`, and each part refuses any other account again.
    @MainActor
    public static func makeSyncHost(
        gateway: SupabaseAuthGateway,
        configuration: SupabaseConfiguration,
        testAccount: TestAccountSetting,
        directory: URL? = nil,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        makeReachability: (@Sendable () -> any NetworkReachability)? = nil,
        background: (any BackgroundTaskRunner)? = nil
    ) -> NoteSyncHost {
        let client = gateway.client
        let requests = gateway.requests, gate = gateway.gate
        return NoteSyncHost(
            testAccount: testAccount,
            directory: directory,
            clientVersionGate: clientVersionGate,
            makeParts: { userId in
                let server = try SupabaseNoteWriteServer(client: client, configuration: configuration, urlSession: requests, userId: userId, testAccount: testAccount)
                let realtime = try SupabaseRealtimeSource(client: client, gate: gate, userId: userId, testAccount: testAccount)
                // 172-3: letters, through the same permission and session checks.
                let letters = try SupabaseLetterServer(client: client, configuration: configuration, urlSession: requests, userId: userId, testAccount: testAccount)
                return NoteSyncParts(
                    server: server,
                    realtime: realtime,
                    readSchema: { await server.readSchemaVersion() },
                    readClientVersion: { await server.readMinIosVersion() },
                    letters: letters
                )
            },
            makeReachability: makeReachability,
            background: background
        )
    }
}
