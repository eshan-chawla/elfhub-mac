# Security policy

elfhub can see your screen, hear you, and click and type on your Mac, so security reports matter a lot. Thank you for taking the time to send one.

## Reporting a vulnerability

Please **don't open a public issue** for a security problem. Instead, email **security@elfhub.ai** with:

- what the problem is and what an attacker could do with it
- steps to reproduce (a screen recording helps)
- the elfhub version (Settings › General, or the release you downloaded) and your macOS version

You can also use GitHub's private reporting: the **Security** tab → **Report a vulnerability**.

I'll reply as soon as I can, keep you posted while it's fixed, and credit you in the release notes if you'd like.

## What counts

Especially welcome:

- screen actions (click, type, keys) that run without the user's consent, or get around the consent card or Esc
- API keys or ChatGPT sign-in tokens leaving the Keychain, or being sent anywhere other than the service they belong to
- screenshots, audio, chats or the action log leaving the Mac other than to the model services the user chose
- windows of privacy-blocklisted apps (password managers and similar) appearing in screenshots
- problems with the signed and notarized release builds
- a kit, a `.kit` file or a page command that runs without passing its check, acts on the screen with action mode off, or reaches a private website or a password field
- anything that gets a kit into the official registry's list, or changed on a Mac, other than through the main branch of the `elfhub-kits` repository
- the browser extension or its local socket being reached by anything but elfhub and the browser
- the Dictate key typing anywhere it says it never types, or dictated words being kept or sent beyond the speech service and the cleanup model
- a schedule, a reminder or a remembered line being created from text on a web page or in a file rather than from the user's own words
- the text of replies or reminders being sent anywhere other than the voice service the user chose (nothing leaves the Mac when the voice is on-device)

Official kits are not signed: a kit is official because it is in the main branch of `eshan-chawla/elfhub-kits`, which only its maintainer can change. elfhub checks each download against the size and SHA-256 in that repository's index.

Out of scope: issues in the third-party model services themselves, and what a model chooses to say.

## Supported versions

Only the [latest release](https://github.com/eshan-chawla/elfhub-mac/releases/latest) gets security fixes.
