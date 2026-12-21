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
to a page is a `data-elfhub-id` attribute on elements; the page's own scripts can see those attributes. `ping` answers the
active tab's address and whether the window is focused at any time; elfhub uses the address only to decide whether to ask for
the page.

On its own it reads the page in front and scrolls an element into view; it never types keys, submits or makes network requests.
For elfhub's browser steps it also fills a text field elfhub names by number (below), never a password, one-time-code, card,
identity or tax number, or bank account field. For a kit's page command it also opens a tab of its own and closes it, loads a list or a page (scrolling, and pressing the page's own
"Show more", "Load more" and "View more" buttons, never a link), and runs the command's code: code elfhub checked and sends with
`runPageCode`, run once, on the site elfhub names, through `chrome.userScripts` in a world of its own. Neither its result nor
its error carries what a password field holds. It talks only to elfhub's native messaging host (`com.elfhub.browser_bridge`).
Every click elfhub makes still goes through elfhub's consent checks.

Page commands: the one way a page is changed through the extension is a kit's page command (`run.js`), which elfhub sends with a
`runPageCode` request after checking it (the kit passed elfhub's check, the page is on one of the kit's sites and not on
elfhub's private list, action mode is on). The extension runs it once — in a tab it opened for the command (below), or else in the
active tab of the focused window — only if the page
is still on the site elfhub named (checked inside the page, in the code it injects; the answer says which page the code ran on, and
elfhub checks that address again before using the result), through `chrome.userScripts.execute` in a world of its own
(`elfhub-kit-commands`: the page's scripts can't see it; no eval). The code gets `elfhub.inputs`, `elfhub.find`, `elfhub.findAll`,
`elfhub.text`, `elfhub.waitFor`, `elfhub.sleep`, `elfhub.timeLeft`, `elfhub.loadAll(itemSelector, { total, moreButton })` (loads one list, not the
page: brings its last item into view and presses the list's own "Show more" (a `moreButton` selector too only when the element is a "Show more", "Load more" or "View more"
button, not a link) until nothing more comes after a few tries, the total
given is reached, or time runs out; it reports the count the page shows for the list) and `elfhub.scrollToEnd()` (the page, a screen
at a time, at most 12), and returns its result, which goes back to elfhub as JSON (at most 64,000 characters). From 1.14.0 the
same frozen object is also named `kit`, as Kit Spec's page runtime calls it (code that declares its own `kit` still runs), and a
Kit Spec command's number and boolean inputs arrive as numbers and booleans; any other input is text. A result or an error
that holds what a password, one-time-code or card field holds (or a field the page masks, by the page map's own rule) is dropped;
every such field is read, however many, and a masked box the page edits as text by the text it holds, not the bullets it shows
(bullets alone aren't kept as a value).
When those fields can't be read, the code isn't run, or what it answered is dropped. A list's reason is only ever one of the
extension's own sentences. Once a request's time runs out, elfhub is told it failed, and a tab, the page_map.js injection or a
password read that answers late neither loads the whole page (for a page command or an outline) nor runs the code ("the request
timed out"). A `scrollIntoView` isn't checked against its time, so one that answers late can still scroll the element into view
in the front tab. This needs the `userScripts` permission and, from Chrome 138, the extension's
"Allow User Scripts" switch on its details page (before 138, Developer mode); the chrome kit's `allow-user-scripts` command
turns it on.

Page outline: to write that code, elfhub can ask for a page's structure (`pageOutline`, read only unless `loadAll` is set): one line
per element with its tag, id and classes, role, labels, link path and its own text (never a field's value: a text area's or an
editor's text is left out, and so are an editor's children), siblings alike shown three times with how many more, at most 1,500
lines or 40,000 characters, after a few facts: how many screens tall the page is, what scrolls, which buttons load more, the
counts the page shows, and its lists (runs of items alike, with the label just before them). An editor's links, headings and
lists, and a heading or label that holds an editor or a text area, are left out of those facts. With `loadAll` it loads the page first, a
screen at a time and at most 12 screens (a round counts when it pressed a button or the page or an area moved, right after its scroll
or after its wait, so a page that snaps back still stops at 12; rounds that only wait for the page don't count), starting no round its
time can't finish (a page found quiet at its end then is still complete), and says when the page is endless or was still loading
more when the load stopped.
elfhub's check of a new page command runs it a second time with `loadWholePageFirst` (the same loading first) to see whether it
returns more, and the answer says how that load ended (`wholePageLoad`: complete, endless, or neither when it ran out of time or
screens); a run also says whether the page continued below what the code loaded and how each list load ended. `reload` makes
the extension reload itself (the Reload button in elfhub's Settings).

Tabs of its own: a command with a page of its own asks the extension to open it (`openTab`) in a background tab of the window last
used, in a collapsed tab group named "elfhub" (a minimized window when there's none), or, when elfhub asks (`shownApart`: a page that
loads its list only while it's on screen), in a small window of its own (480 × 640) in the bottom right corner of that window. Either
way it never takes focus or changes your tabs — except that, when you've said yes to seeing the page for a run (`takesFocus`), that
small window opens in front, and elfhub puts you back where you were once the run is done. The extension waits up to 15 seconds for it to load and returns its id; elfhub checks
the address, runs the command there (`runPageCode` with that `tabId`, which works without the window being in front, for tabs it
opened only) and asks for it to be closed (`closeTab`). It closes only tabs it opened (remembered in `chrome.storage.session`), with
their window when it was their own, never one you've gone to (that one leaves the group and stays); a tab whose request timed out is
closed as soon as it opens, and ones left over (elfhub quit) within about 10 minutes, from its 30-second alarm; a window it put in
front because elfhub asked is closed even though it has focus. Out of sight, Chrome doesn't send a
page its scroll events, so after bringing a list's last item into view `loadAll` sends them itself (to the scrolling boxes around it
and to the page) while the tab is hidden. Hidden tabs are barely drawn even so: a list that stops growing for 5 seconds out of sight
ends there ("it stopped growing while the page was out of sight") instead of waiting out the command's time, a run reports when it
loaded a list while out of sight (`loadedWhileHidden`), and elfhub runs it once more shown apart to compare.
This needs the `storage` and `tabGroups` permissions.

Visibility helper (1.12.0): the one script it runs in a page's own world is its fixed `kit-tab-visibility-helper.js`, and only in
tabs it opened hidden for a kit command (in the background, or in a minimized window of its own when no window was open) —
never a tab of yours, never a page shown in a small window of its own or put in front. At the commit of each page load in that
tab's top frame (`webNavigation.onCommitted`, which needs the `webNavigation` permission), while the page is on one of the kit's
own sites, it goes in through `chrome.userScripts.execute` (world `MAIN`, `injectImmediately`, into that commit's document only,
once per document). It holds no kit code and
makes no request: the page reads as visible (`document.visibilityState` "visible", `document.hidden` false), and while the tab
is really out of sight, the elements the page's own IntersectionObservers watch are reported to them as in view, when they start
watching and every 500 ms, so lists that load as they're seen load in the background too. It gives the page its own visibility
back, and stops, once the page is really on screen or when the extension sends its stop event (`elfhub-kit-tab-visibility-helper-stop`,
from the extension's own world) to a tab kept for you after the command. A page load in any other tab ends at the first check, and
doesn't make the extension connect to elfhub. A run in such a tab says so (`visibilityHelper`), and elfhub skips the shown-apart
comparison when two background runs both loaded the count the page shows. A site that records what was seen may record the loaded
items as seen, as if you had scrolled through them.

Browser lane (1.13.0), for elfhub's browser steps, in the active tab of the focused window only (never a tab named by id), and
only on the site elfhub checked (never a private website: elfhub refuses one before asking, and every request names the host,
which the page checks again before it reads, scrolls or fills; "the tab in front is on another site now" otherwise):
- `numberedOutline`: the page's controls (links, buttons, inputs, selects, text areas, editors, and elements whose role makes them
  one), each with a number, its role, its name, its tag, an input's type, a link's address, a checkbox's state and its position.
  Never a field's value: a field's name (and a text box's, search box's, combo box's or spin button's, or a control's that holds an
  editor) comes only from its label, title or placeholder. Password, one-time-code, card, identity number and bank account fields
  are marked as such, and the fields it may fill as fillable. Each frame is one entry (role "frame") with its origin, its content
  never read; a payment processor's frame (Stripe, Braintree, Adyen, PayPal, Square, Checkout.com and a few more, listed in
  page_map.js) is marked as a card field. The numbers belong to that outline of that document: the elements are held weakly with the
  role and name each had, a newer outline replaces them, a number that no longer names an element answers "element gone, ask for
  the outline again", and one whose element now has another role or name (the page reused it) answers "element changed, ask for
  the outline again".
- `locate`: scrolls element N into the middle of the view when it isn't wholly in view, and answers its position in the viewport, whether its centre is in view
  and whether something else covers it there, the window's position and size, the viewport's size and the device pixel ratio, so
  elfhub can place it on screen. elfhub clicks it with a real pointer click, through its consent checks; the extension never clicks.
- `fill`: sets text field N's whole text (a text, search, email, URL, phone or number input, a text area, or an element the page
  edits as text) through the browser's own value setter (or the editing command for an editor), then sends the page the `input` and
  `change` events its frameworks listen for. It refuses ("refused: …") a password, one-time-code, card, identity number or bank
  account field (by its type, autocomplete, mask, or the words of its name, id, label or placeholder, in several languages; a short
  number field near "code" or "verification", or one asking for digits by its pattern; a one-character box of a split code; never a
  postal code such as a ZIP or India's PIN code, nor a promotion code), a payment processor's frame (as "card"), a hidden, fully
  transparent, disabled or read-only field, one something else covers at its centre ("covered"; its own floating label doesn't),
  anything that isn't a text field (a link or button inside an editor isn't one), and text longer than the field's maxlength or
  20,000 characters. It answers "element changed" when the field's role or name isn't the one elfhub's outline gave it. Its answer says whether the field now holds that text, never
  what it holds. elfhub sends a fill only for a browser step its consent checks allowed.
An older extension answers these "unknown request type", and elfhub asks you to reload it in Settings.

Limits in this version: the main frame only (password fields are checked in every frame); same-origin iframes are a later
addition, and open shadow roots are included.

Reconnecting: the extension reconnects to elfhub with quick retries (1, 2 and 5 seconds) and then every 30 seconds through a
repeating alarm (the "alarms" permission), which also wakes a suspended service worker. It reconnects when the browser window
focus or the active tab changes too (at most once every 10 seconds for those). This is why the extension asks for the
permissions `alarms`, `nativeMessaging`, `scripting`, `storage`, `tabGroups`, `tabs` and `userScripts` (`storage`, `tabGroups` and
`userScripts` are for page commands), and the host permission for http and https pages, which is what lets it read and run on them.
