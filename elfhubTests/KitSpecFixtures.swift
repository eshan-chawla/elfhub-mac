//
//  KitSpecFixtures.swift
//  elfhubTests
//
//  Kit Spec 0.1's own kits, copied word for word from the kits-spec
//  repository (templates/minimal-kit and examples/linkedin), so the tests
//  read, check and run exactly what the spec publishes. Tests write them
//  into a throwaway Kits folder.
//

import Foundation

enum KitSpecFixtures {
    /// templates/minimal-kit: its files by path inside the kit.
    static let minimalKitFiles: [String: String] = [
        "SKILL.md": #"""
---
name: minimal-kit
description: REPLACE: what this kit does on which site or app, and when an agent should use it ("Use when the user wants to …").
license: MIT
compatibility: Commands need a Kit Spec host (such as elfhub); the instructions work in any agent that can use a browser.
metadata:
  kit-spec: "0.1"
---

# REPLACE: Kit name

REPLACE: one paragraph on what the kit does and what it never does (for example: "It only reads; sending and
accepting are always the user's step.").

## Commands

- `read-example` (read): REPLACE: what it returns. By hand: REPLACE: which page to open and what to read there.

## About the site

- REPLACE: where things are, what loads slowly, what the user must always do themselves, and any terms that limit
  automated use.
"""#,
        "kit.json": #"""
{
  "kitSpec": "0.1",
  "name": "Minimal Kit",
  "version": "1.0.0",
  "targets": { "sites": ["example.com"] },
  "effects": ["read", "navigate"],
  "publisher": { "name": "Your Name" },
  "license": "MIT",
  "requires": { "kinds": ["page"] }
}
"""#,
        "commands/read-example/command.json": #"""
{
  "name": "Read example",
  "description": "REPLACE: what it returns and when to use it.",
  "kind": "page",
  "effects": ["read", "navigate"],
  "page": "https://example.com/",
  "inputSchema": {
    "type": "object",
    "properties": {
      "limit": { "type": "integer", "description": "Optional: the most items to return", "minimum": 1 }
    },
    "required": []
  },
  "outputSchema": {
    "type": "object",
    "properties": {
      "count": { "type": "integer" },
      "items": { "type": "array", "items": { "type": "object" } },
      "note": { "type": "string" }
    }
  },
  "doneWhen": "Every item on the page is returned, or the note says what was left out.",
  "timeoutSeconds": 60
}
"""#,
        "commands/read-example/run.js": #"""
// Runs inside the page, as the body of an async function given `kit` (see spec/page-runtime.md).
// REPLACE the selectors with stable ones from the real site (data-testid, aria-label, role, name).
const ITEM_SELECTOR = "main p";

await kit.waitFor(ITEM_SELECTOR, 15000);
const loaded = await kit.loadAll(ITEM_SELECTOR);

const limit = Number(kit.inputs.limit) || Infinity;
const items = [];
for (const element of loaded.items) {
  if (items.length >= limit) break;
  const text = kit.text(element);
  if (!text) continue;
  const link = element.querySelector("a[href]");
  items.push({ text, link: link ? new URL(link.getAttribute("href"), location.origin).href : "" });
}

const result = { count: items.length, items };
if (!loaded.complete) result.note = "list may be incomplete: " + loaded.reason;
return result;
"""#,
    ]

    /// examples/linkedin: its files by path inside the kit.
    static let linkedInExampleFiles: [String: String] = [
        "SKILL.md": #"""
---
name: linkedin
description: Reads LinkedIn for the signed-in user, starting with the connection invitations waiting for them. Use when the user asks who wants to connect with them on LinkedIn or wants a list of their pending invitations.
license: MIT
compatibility: Commands need a Kit Spec host (such as elfhub); the instructions work in any agent that can use a browser signed in to LinkedIn.
metadata:
  kit-spec: "0.1"
---

# LinkedIn

Its commands only read LinkedIn's pages: none of them sends, accepts or changes anything there. Accepting, ignoring or
sending invitations and messages is always the user's own step.

## Commands

- `list-pending-invitations` (read): lists the pending connection invitations the user received, with each person's
  name, headline, mutual connections and profile link. By hand: open
  https://www.linkedin.com/mynetwork/invitation-manager/ , scroll the "Received" list until no more load (LinkedIn loads
  it as you scroll), and read each entry's name, headline and mutual-connections line.

## About the site

- The invitation list loads as you scroll; the "Focused" tab label shows the total ("Focused 32"). Compare against it to
  tell whether the whole list loaded.
- LinkedIn's terms restrict automated access. Keep to reading what the user could read themselves, at a human pace.
"""#,
        "kit.json": #"""
{
  "kitSpec": "0.1",
  "name": "LinkedIn",
  "version": "1.0.0",
  "description": "Reads LinkedIn for you, starting with the connection invitations waiting for you.",
  "targets": { "sites": ["www.linkedin.com"] },
  "effects": ["read", "navigate"],
  "publisher": { "name": "elfhub", "url": "https://github.com/eshan-chawla/elfhub-kits" },
  "license": "MIT",
  "repository": "https://github.com/eshan-chawla/elfhub-kits",
  "categories": ["social", "jobs"],
  "requires": { "kinds": ["page"] }
}
"""#,
        "commands/list-pending-invitations/command.json": #"""
{
  "name": "List pending invitations",
  "description": "Lists the pending connection invitations you've received on LinkedIn: name, headline, mutual connections and profile link.",
  "kind": "page",
  "effects": ["read", "navigate"],
  "page": "https://www.linkedin.com/mynetwork/invitation-manager/",
  "outputSchema": {
    "type": "object",
    "properties": {
      "count": { "type": "integer" },
      "pageTotal": { "type": "integer", "description": "The total LinkedIn shows, when it shows one" },
      "invitations": {
        "type": "array",
        "items": {
          "type": "object",
          "properties": {
            "name": { "type": "string" },
            "headline": { "type": "string" },
            "mutual": { "type": "string" },
            "profile": { "type": "string" }
          }
        }
      },
      "note": { "type": "string", "description": "Present when the list may be incomplete" }
    }
  },
  "doneWhen": "Every invitation in the Received list is returned, or the note says how many loaded.",
  "timeoutSeconds": 60
}
"""#,
        "commands/list-pending-invitations/run.js": #"""
const SEL = '[data-testid="lazy-column"] [role="listitem"]';
await kit.waitFor(SEL, 20000);
let total;
const lab = Array.from(document.querySelectorAll('label')).find(l => /^\s*Focused\s+\d+/i.test(l.innerText || l.textContent || ''));
if (lab) total = parseInt((lab.innerText || lab.textContent).match(/(\d+)/)[1], 10);
const res = await kit.loadAll(SEL, total ? { total } : {});
const items = res.items && res.items.length ? res.items : Array.from(document.querySelectorAll(SEL));
const out = [];
const seen = new Set();
for (const el of items) {
  const strong = el.querySelector('strong');
  const name = strong ? (strong.innerText || strong.textContent || '').trim() : '';
  if (!name) continue;
  const link = (strong && strong.closest('a[href]')) || el.querySelector('a[href*="/in/"]') || el.querySelector('a[href]');
  const href = link ? link.getAttribute('href') : '';
  const key = href || name;
  if (seen.has(key)) continue;
  seen.add(key);
  const ps = Array.from(el.querySelectorAll('p')).filter(p => !p.querySelector('strong')).map(p => (p.innerText || p.textContent || '').trim()).filter(Boolean);
  const mutual = ps.find(t => /mutual connection/i.test(t)) || '';
  const headline = ps.find(t => !/mutual connection/i.test(t) && !/wants to connect/i.test(t)) || '';
  out.push({ name, headline, mutual, profile: href ? new URL(href, location.origin).href : '' });
}
const result = { count: out.length, invitations: out };
if (total) result.pageTotal = total;
if (res.complete === false || (total && out.length < total)) result.note = 'list may be incomplete: loaded ' + out.length + (total ? ' of ' + total : '');
return result;
"""#,
    ]

    /// Writes a kit's files into `kitsFolderURL/<kitSlug>/`.
    static func write(_ kitFiles: [String: String], asKitSlug kitSlug: String, into kitsFolderURL: URL) throws {
        for (relativePath, fileText) in kitFiles {
            let fileURL = kitsFolderURL.appendingPathComponent(kitSlug).appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileText.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }
}
