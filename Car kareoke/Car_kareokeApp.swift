//
//  Car_kareokeApp.swift
//  Car kareoke
//
//  Created by Patricio Salazar on 11/25/26.
//

import SwiftUI

@main
struct Car_kareokeApp: App {
    @StateObject private var appModel = KaraokeAppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appModel)
        }
    }
}
