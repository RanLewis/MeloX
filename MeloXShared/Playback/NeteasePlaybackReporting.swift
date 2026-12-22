import Foundation

extension NeteaseAPI {
    // Melody 后端没有播放上报接口。保留方法签名让调用点不动，但不再向网易云发请求，
    // 上报失败也不该打扰用户。
    func recordRecentPlayback(songID: Int, sourceID: Int) async throws {
    }

    func recordPlaybackDuration(songID: Int, sourceID: Int, time: Int) async throws {
    }
}
