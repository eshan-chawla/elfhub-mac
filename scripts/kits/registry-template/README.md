# elfhub kits

The official kits for [elfhub](https://github.com/eshan-chawla/elfhub-mac). A kit is a set of commands for one app or
website (LinkedIn, GitHub, Blender…) that elfhub's Elfs run without redoing the work step by step. In elfhub, open
**Settings › Kits › Official kits** and press **Browse** to add one.

Every kit here is reviewed by elfhub's maintainer and then signed. elfhub adds a kit only when its `.kit` matches the size,
SHA-256 and Ed25519 signature that `index.json` lists for it. The key's public half is built into the app. So nobody who
can change this repo can slip a kit past the review. An official kit runs without the check elfhub gives other kits, and
Elfs leave it as signed. It keeps that trust only while its files stay exactly as they were added.

elfhub reads this repo only when the user presses Browse, Add or Update.

## What's here

| Path | What it is |
|------|------------|
| `index.json` | Every kit with its version, size, SHA-256 and signature. Written by the signing tool; never edit it by hand. |
| `kits/<slug>.kit` | One kit, exactly as elfhub exports it. |
| `submissions/` | Kits people have proposed and that aren't reviewed yet. |

## Publishing a kit

1. In elfhub, open **Settings › Kits**, open the kit's menu and choose **Publish…**. elfhub saves the kit as a `.kit` file
   and opens this repo's upload page in your browser.
2. Drag the `.kit` in and press **Propose changes**. If you can't write to this repo, GitHub forks it for you and opens a
   pull request.
3. Everything in a kit becomes public, so read its commands first (**View code** in Settings › Kits) for anything
   personal.

A kit needs a `version:` in its KIT.md. To update a kit, raise its version and publish it again.

## For the maintainer: reviewing and signing

1. Read every file of the proposed kit: unzip it, or import it into elfhub, which runs its own check. Look for anything
   that isn't what its descriptions say, reaches the network, or touches more than its app or site.
2. Move it to `kits/<slug>.kit`. The file must be named after the kit's slug in its `manifest.json`.
3. Sign it with the tool in the elfhub repo. The private key stays in your login keychain:

   ```bash
   swift <elfhub repo>/scripts/kits/kit-registry.swift sign .
   swift <elfhub repo>/scripts/kits/kit-registry.swift verify .
   ```

   `sign` checks each `.kit` and rewrites `index.json`. An unchanged kit keeps its signature. A kit whose file changed
   while its version didn't is refused, because elfhub offers updates by version.
4. Commit `kits/<slug>.kit` and `index.json` together, and merge.

The signing key is made once, with `swift <elfhub repo>/scripts/kits/kit-registry.swift make-key`. Its public half goes
into `KitRegistrySignature.officialPublicKeyBase64` in elfhub. Back up the private half: elfhub builds that carry its public
half accept only kits it signed.
