import Foundation

extension NeteaseAPI {
    /// 每首歌真正开始播放时记一条 Melody 播放事件（后端按一次 = 完整播放整首歌统计）。
    /// 调用点已有去重，失败只记日志、不打扰播放。
    @MainActor
    func recordRecentPlayback(songID: Int, sourceID: Int) async throws {
        guard songID > 0 else { return }
        let tzOffsetMin = TimeZone.current.secondsFromGMT() / 60
        let payload: [String: Any] = [
            "songId": songID,
            "playedAt": Int(Date().timeIntervalSince1970 * 1_000),
            "tzOffsetMin": tzOffsetMin,
            "platform": "melox"
        ]
        try await melody.postIgnoringPayload("/api/melody/play/report", body: payload)
    }

    /// Melody 后端不统计播放时长，保留方法签名让调用点不动。
    @MainActor
    func recordPlaybackDuration(songID: Int, sourceID: Int, time: Int) async throws {
    }
}
