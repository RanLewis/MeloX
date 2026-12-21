import SwiftUI

protocol MarkedMusicTitle {
    var name: String { get }
    var mark: Int? { get }
}

/// 只有 Song 有后端 `alia` 别名；Album 没有，所以单独拆一个协议。
protocol AliasDisplayable {
    var aliases: [String] { get }
}

extension Song: MarkedMusicTitle {}
extension Album: MarkedMusicTitle {}
extension Song: AliasDisplayable {}

extension MarkedMusicTitle {
    var isExplicit: Bool { (mark ?? 0) & (1 << 20) != 0 }

    // String-only media cards and headers use the Unicode squared E.
    var markedName: String { isExplicit ? "🅴 " + name : name }

    var accessibleName: String {
        isExplicit ? name + " · " + L10n.string("ui.metadata.explicit") : name
    }

    var markedTitle: Text {
        // 别名（alia）跟在主标题后面，用 secondary 淡一级；
        // 两处都加无障碍标签，避免读屏把徽标/别名念成标题的一部分。
        let aliasText = (self as? AliasDisplayable)?.aliases.first {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let base: Text
        if isExplicit {
            let badge = Image(systemName: "e.square.fill")
            base = Text("\(badge) \(name)")
        } else {
            base = Text(verbatim: name)
        }
        let title = aliasText.map { alias in
            base + Text(verbatim: "  \(alias)").foregroundStyle(.secondary)
        } ?? base
        return title.accessibilityLabel(Text(verbatim: accessibleName))
    }
}

extension NeteaseAPI {
    // Album responses can omit mark. Keep the album's order, disc numbers and artwork.
    func albumTracksWithMarks(_ tracks: [Song]) async throws -> [Song] {
        let missing = tracks.filter { $0.mark == nil }.map(\.id)
        guard !missing.isEmpty else { return tracks }
        do {
            let details = try await songDetailsCollection(ids: missing)
            let marks = Dictionary(details.map { ($0.id, $0.mark) }, uniquingKeysWith: { first, _ in first })
            return tracks.map { song in
                var track = song
                if let mark = marks[song.id] { track.mark = mark }
                return track
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return tracks
        }
    }
}
