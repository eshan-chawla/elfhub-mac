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

What it never does: click, type, submit, navigate, or make network requests. It talks only to elfhub's native messaging host
(`com.elfhub.browser_bridge`). Every click still goes through elfhub's consent checks.

Limits in this version: the main frame only (same-origin iframes are a later addition); open shadow roots are included.

Reconnecting: the extension reconnects to elfhub with quick retries (1, 2 and 5 seconds) and then every 30 seconds through a
repeating alarm (the "alarms" permission), which also wakes a suspended service worker. It reconnects when the browser window
focus or the active tab changes too (at most once every 10 seconds for those). This is why the extension asks for the permissions nativeMessaging, scripting, tabs and alarms.
