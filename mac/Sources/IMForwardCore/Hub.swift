import Foundation

/// The pairing hub and the frontend site.
///
/// The hub is where the six-digit code comes from. The frontend is where you
/// create an account and read messages — it is a static site on GitHub Pages,
/// and this Mac only ever talks to your own Worker.
public enum Hub {
    public static let url = URL(string: "https://imforward-hub.beckett-clarke.workers.dev")!
    public static let pagesURL = URL(string: "https://imfwd.beckettclarke.ca")!
    public static var setupURL: URL { pagesURL.appendingPathComponent("setup.html") }
}
