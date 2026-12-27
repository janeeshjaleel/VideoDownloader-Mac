// Video Downloader's Safari extension (by Janeesh Jaleel): receives the page address from the
// extension and opens the Video Downloader app with it. Accepts only https addresses; the app
// then puts the link in the box and waits for you to press Download.
import Foundation
import SafariServices
import AppKit

@objc(SafariWebExtensionHandler)
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        var ok = false
        if let page = message?["download"] as? String, page.count <= 2048,
           let url = URL(string: page), url.scheme?.lowercased() == "https",
           let host = url.host, !host.isEmpty, url.user == nil, url.password == nil {
            // Escape everything but letters, digits and -._~ so the address stays one value.
            let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            if let value = url.absoluteString.addingPercentEncoding(withAllowedCharacters: safe),
               let link = URL(string: "videodownloader://download?url=" + value) {
                ok = NSWorkspace.shared.open(link)
            }
        }
        let reply = NSExtensionItem()
        reply.userInfo = [SFExtensionMessageKey: ["opened": ok]]
        context.completeRequest(returningItems: [reply], completionHandler: nil)
    }
}
