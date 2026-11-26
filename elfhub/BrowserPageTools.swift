//
//  BrowserPageTools.swift
//  elfhub
//
//  The screen agent's tools for working in a browser from the page itself
//  rather than from screenshots. read_page hands back the whole page at
//  once (BrowserPageReader.swift): it acts on nothing, so it needs no
//  consent, takes no screenshot and uses none of the run's steps.
//  click_element clicks element N of the latest list
//  (BrowserPageElementClicking.swift): it finds the element again, scrolls
//  it into view when needed, and is then an ordinary click — the same
//  consent, snapping, audit record and trace as any click, and one step.
//

import Foundation

extension GuidanceToolDefinitions {
    static let readPageToolName = "read_page"

    /// Offered beside the screen steps in every round of a run (a tool list
    /// that changed between rounds would break the prompt cache).
    static let readPageToolDefinition = LanguageModelToolDefinition(
        name: readPageToolName,
        description: "Read the page in the browser in front, all of it at once: its text, headings and every link, button and field, numbered — not only what's on screen. Use it when a page opens instead of scrolling screenshots to look for things.",
        // No arguments, written as look_at_screen's are.
        inputSchema: ["type": "object", "properties": [:]]
    )

    static let clickElementToolName = "click_element"

    /// Offered beside read_page in every round, for the same reason.
    static let clickElementToolDefinition = LanguageModelToolDefinition(
        name: clickElementToolName,
        description: "Click an element from the latest read_page list by its number. It scrolls the element into view first if it's off screen. Returns a fresh screenshot.",
        inputSchema: [
            "type": "object",
            "properties": [
                "number": ["type": "integer", "description": "the element's number in the latest read_page list"],
            ],
            "required": ["number"],
        ]
    )
}
