// SPDX-License-Identifier: GPL-3.0-only

import Foundation

enum AppResourceLoader {
    static func resourceURL(name: String, ext: String) -> URL? {
        if let mainURL = Bundle.main.url(forResource: name, withExtension: ext) {
            return mainURL
        }
        #if SWIFT_PACKAGE
        if Bundle.main.bundleURL.pathExtension != "app" {
            return Bundle.module.url(forResource: name, withExtension: ext)
        }
        #endif
        return nil
    }
}
