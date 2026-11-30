//
//  TabBarController.swift
//  AltStore
//
//  Created by Riley Testut on 9/19/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import SwiftUI

extension TabBarController
{
    private enum Tab: Int, CaseIterable
    {
        case home
        case myApps
        case settings
    }
}

final class TabBarController: UITabBarController
{
    private var initialSegue: (identifier: String, sender: Any?)?
    
    private var _viewDidAppear = false
    
    private var sourcesViewController: SourcesViewController!
    private var sourcesNavigationController: UINavigationController?
    private var appsNavigationController: UINavigationController?
    private weak var homeController: UIViewController?
    
    required init?(coder aDecoder: NSCoder)
    {
        super.init(coder: aDecoder)
        
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.importApp(_:)), name: AppDelegate.importAppDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.presentSources(_:)), name: AppDelegate.addSourceDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.openErrorLog(_:)), name: ToastView.openErrorLogNotification, object: nil)
    }
    
    override func viewDidLoad() 
    {
        super.viewDidLoad()
        debugLog("[TabBarController] viewDidLoad()")
        
        // Keep the upstream controllers and their signing/permission flows.
        // The storyboard's original order is News, Sources, Browse, My Apps, Settings.
        guard let original = self.viewControllers, original.count >= 5,
              let sources = original[1] as? UINavigationController,
              let apps = original[3] as? UINavigationController,
              let settings = original[4] as? UINavigationController else { return }
        self.sourcesNavigationController = sources
        self.sourcesViewController = sources.viewControllers.first as? SourcesViewController
        self.appsNavigationController = apps

        let home = UIHostingController(rootView: XCrossDashboardView(
            onImport: { [weak self] in self?.importFromDashboard() },
            onApps: { [weak self] in self?.selectedIndex = Tab.myApps.rawValue },
            onSettings: { [weak self] in self?.selectedIndex = Tab.settings.rawValue },
            onRefresh: { [weak self] in self?.refreshFromDashboard() }
        ))
        home.tabBarItem = UITabBarItem(title: XCrossText.text("Inicio", "Home"), image: UIImage(systemName: "square.grid.2x2"), tag: 0)
        apps.tabBarItem = UITabBarItem(title: XCrossText.text("Aplicaciones", "Apps"), image: UIImage(systemName: "square.stack.3d.up"), tag: 1)
        settings.tabBarItem = UITabBarItem(title: XCrossText.text("Ajustes", "Settings"), image: UIImage(systemName: "gearshape"), tag: 2)
        self.homeController = home
        self.setViewControllers([home, apps, settings], animated: false)
        self.selectedIndex = Tab.home.rawValue
    }
    
    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        debugLog("[TabBarController] viewDidAppear() — TabBarController is now visible")
        
        _viewDidAppear = true
        
        if let (identifier, sender) = self.initialSegue
        {
            self.initialSegue = nil
            self.performSegue(withIdentifier: identifier, sender: sender)
        }
    }
    
    override func performSegue(withIdentifier identifier: String, sender: Any?)
    {
        guard _viewDidAppear else {
            self.initialSegue = (identifier, sender)
            return
        }
        
        super.performSegue(withIdentifier: identifier, sender: sender)
    }
}

extension TabBarController
{
    @objc func presentSources(_ sender: Any)
    {
        if let presentedViewController = self.presentedViewController
        {
            presentedViewController.dismiss(animated: true) {
                self.presentSources(sender)
            }
            
            return
        }
                
        if let notification = (sender as? Notification), let sourceURL = notification.userInfo?[AppDelegate.addSourceDeepLinkURLKey] as? URL
        {
            self.sourcesViewController?.deepLinkSourceURL = sourceURL
        }
        
        // Sources remain available from the app manager and deep links, but do
        // not occupy a tab in the simplified XCross interface.
        if let sources = self.sourcesNavigationController {
            self.sourcesViewController.navigationItem.leftBarButtonItem = UIBarButtonItem(
                barButtonSystemItem: .done, target: self, action: #selector(dismissSources))
            self.present(sources, animated: true)
        }
    }

    @objc private func dismissSources() {
        self.presentedViewController?.dismiss(animated: true)
    }
}

private extension TabBarController
{
    func importFromDashboard() {
        self.selectedIndex = Tab.myApps.rawValue
        self.appsNavigationController?.popToRootViewController(animated: false)
        guard let apps = self.appsNavigationController?.viewControllers.first as? MyAppsViewController else { return }
        apps.loadViewIfNeeded()
        DispatchQueue.main.async {
            apps.xcrossPresentImport()
        }
    }

    func refreshFromDashboard() {
        Task { @MainActor [weak self] in
            _ = await XCrossRefreshCoordinator.shared.refreshAll(presentingViewController: self?.homeController)
        }
    }

    @objc func importApp(_ notification: Notification)
    {
        self.selectedIndex = Tab.myApps.rawValue
    }

    @objc func openErrorLog(_ notification: Notification)
    {
        self.selectedIndex = Tab.settings.rawValue
    }
}
