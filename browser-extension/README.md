# elfhub browser extension

Lets elfhub's screen agent read the page in front of it from the page itself (one pass over the DOM) instead of through
Accessibility. Chromium browsers, Manifest V3. Load it unpacked: open `chrome://extensions`, switch on Developer mode, press
"Load unpacked" and choose the folder holding these files (elfhub's setup writes them for you).

What it reads: the active tab of the focused window, only http and https pages, and only while that browser window is the one in
front (otherwise it answers "browser window not in front"). elfhub never asks it for a website elfhub treats as private: elfhub
checks the address before asking and again on the page that comes back. The extension itself doesn't know that list, so it can't
tell who is asking: any program running as you could stand in for elfhub on its socket while elfhub isn't running (such a program
could already read your files and browser profile). It lists the interactive elements (role, name, link, value, state,
position), the headings and the visible text. Password and one-time-code fields never carry their value. The only change it makes
to a page is a `data-elfhub-id` attribute on elements; the page's own scripts can see those attributes.

What it never does on its own: click, type, submit, navigate, or make network requests. It talks only to elfhub's native
messaging host (`com.elfhub.browser_bridge`). Every click elfhub makes still goes through elfhub's consent checks.

Page commands: the one way a page is changed through the extension is a kit's page command (`run.js`), which elfhub sends with a
`runPageCode` request after checking it (the kit passed elfhub's check, the page is on one of the kit's sites and not on
elfhub's private list, action mode is on). The extension runs it once, in the active tab of the focused window, only if that tab
is still on the site elfhub named, through `chrome.userScripts.execute` in a world of its own (`elfhub-kit-commands`: the page's
scripts can't see it; no eval). The code gets `elfhub.inputs`, `elfhub.find`, `elfhub.findAll`, `elfhub.text`,
`elfhub.waitFor`, `elfhub.sleep`, `elfhub.timeLeft`, and `elfhub.loadAll(itemSelector)` / `elfhub.scrollToEnd()` (scroll the list
and press its "Show more" until nothing new comes), and returns its result, which goes back to elfhub as JSON (at most 64,000 characters). A result that holds
what a password or one-time-code field holds is dropped. This needs the `userScripts` permission and, from Chrome 138, the
extension's "Allow User Scripts" switch on its details page (before 138, Developer mode); the chrome kit's
`allow-user-scripts` command turns it on.

Page outline: to write that code, elfhub can ask for a page's structure (`pageOutline`, read only, like the page map): one line
per element with its tag, id and classes, role, labels, link path and its own text (never a field's value), siblings alike shown
three times with how many more, at most 1,500 lines or 40,000 characters, after a few facts: how many screens tall the page is,
what scrolls, which buttons load more, and the counts the page shows. With `loadAll` it loads the whole page first. elfhub's check
of a new page command runs it a second time with `loadWholePageFirst` (the page scrolled to its end and its "Show more" buttons
pressed first) to see whether it returns more; a run also says whether the page continued below what the code loaded.

Limits in this version: the main frame only (same-origin iframes are a later addition); open shadow roots are included.

Reconnecting: the extension reconnects to elfhub with quick retries (1, 2 and 5 seconds) and then every 30 seconds through a
repeating alarm (the "alarms" permission), which also wakes a suspended service worker. It reconnects when the browser window
focus or the active tab changes too (at most once every 10 seconds for those). This is why the extension asks for the permissions nativeMessaging, scripting, tabs and alarms (and userScripts, for page
commands).
