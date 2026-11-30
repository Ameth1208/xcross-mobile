//  
//  URLHandler.swift
//  SideStore
//
//  Created by Magesh K on 2/7/26.
//  Copyright © 2026 SideStore. All rights reserved.

@preconcurrency import UIKit

@MainActor
class URLHandler {
    static let shared = URLHandler()
    
    private init() {}
    
    @discardableResult
    func handle(_ url: URL) -> Bool {
        debugLog("[URLHandler] Received a URL with scheme: \(url.scheme ?? "none")")
        if url.isFileURL {
            return FileImportHandler.shared.handle(fileURL: url)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            debugLog("[URLHandler] Failed to parse URLComponents")
            return false
        }
        guard let host = components.host?.lowercased() else {
            debugLog("[URLHandler] Host is nil for \(url)")
            return false
        }
        debugLog("[URLHandler] Matched host: \(host), path: \(url.path.lowercased())")
        
        switch host {
        case "appbackupresponse":
            let result: Result<Void, Error>
            switch url.path.lowercased() {
            case "/success": 
                result = .success(())
            case "/failure":
                let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name] = $1.value } ?? [:]
                guard
                    let errorDomain = queryItems["errorDomain"],
                    let errorCodeString = queryItems["errorCode"], let errorCode = Int(errorCodeString),
                    let errorDescription = queryItems["errorDescription"]
                else { return false }
                
                let error = NSError(domain: errorDomain, code: errorCode, userInfo: [NSLocalizedDescriptionKey: errorDescription])
                result = .failure(error)
                
            default: 
                return false
            }
            
            Task {
                NotificationCenter.default.post(name: AppDelegate.appBackupDidFinish, object: nil, userInfo: [AppDelegate.appBackupResultKey: result])
            }
            return true
            
        case "install":
            let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
            guard let downloadURLString = queryItems["url"], let downloadURL = URL(string: downloadURLString) else { return false }
            
            Task {
                NotificationCenter.default.post(name: AppDelegate.importAppDeepLinkNotification, object: nil, userInfo: [AppDelegate.importAppDeepLinkURLKey: downloadURL])
            }
            return true
            
        case "source":
            let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
            guard let sourceURLString = queryItems["url"], let sourceURL = URL(string: sourceURLString) else { return false }
            
            Task {
                NotificationCenter.default.post(name: AppDelegate.addSourceDeepLinkNotification, object: nil, userInfo: [AppDelegate.addSourceDeepLinkURLKey: sourceURL])
            }
            return true
            
        case "pairing", "certificate":
            // XCross does not expose pairing secrets or private signing material
            // through caller-controlled URL callbacks. Settings retains explicit
            // user-directed export flows where needed.
            return false

        default:
            return false
        }
    }
}
