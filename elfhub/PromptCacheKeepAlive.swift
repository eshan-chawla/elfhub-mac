//
//  PromptCacheKeepAlive.swift
//  elfhub
//
//  When to keep Claude's prompt cache warm while the screen agent waits.
//  The cache lasts 5 minutes from its last use, and a read refreshes it at
//  no extra cost (Claude's docs, "Prompt caching"); so during a long wait
//  the round's request is sent again with no output every 270 s — a margin
//  under 5 minutes for the steps and the request itself — and the next
//  round reads the cache instead of writing the whole conversation again.
//  Re-reading every 270 s costs less than a 1-hour cache write for the
//  waits a run makes (at most 5 minutes each, 30 in all).
//

import Foundation

enum PromptCacheKeepAlivePlanner {
    static let secondsBetweenKeepAlives: Double = 270
    /// How long the cache lives after its last use: a keep-alive sent later
    /// would write it again, not read it.
    static let cacheLifetimeSeconds: Double = 300

    /// When, counted from the wait's start, to send a keep-alive: every 270 s
    /// after the cache was last used, strictly before the wait ends (the
    /// round after the wait uses the cache itself). `secondsSinceCacheLastUsed`
    /// is the waiting already done since the round's request or the last
    /// keep-alive.
    static func keepAliveOffsets(forWaitSeconds waitSeconds: Double, secondsSinceCacheLastUsed: Double = 0) -> [Double] {
        var offsets: [Double] = []
        var nextOffset = max(0, secondsBetweenKeepAlives - secondsSinceCacheLastUsed)
        while nextOffset < waitSeconds {
            offsets.append(nextOffset)
            nextOffset += secondsBetweenKeepAlives
        }
        return offsets
    }
}
