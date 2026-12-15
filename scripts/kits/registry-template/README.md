# elfhub kits

The official kits for [elfhub](https://github.com/eshan-chawla/elfhub-mac). A kit is a set of commands for one app or
website (LinkedIn, GitHub, Blender…) that elfhub's Elfs run without redoing the work step by step.

elfhub keeps the kits here on every Mac that uses it: once a day (while **Settings › Kits › Official kits › Keep official
kits up to date** is on, which it is unless the user turns it off) it reads `index.json`, adds the kits the user doesn't
have and updates the ones whose version went up. An update never changes a command or file the user changed or added, and
adds a new command only when the user has none like it (same slug or name), so give a changed command a new slug only when
it does a different job. Users can also press **Update now** there, or **Browse** to see the kits and add or update one by
hand.

**Whatever is on this repo's `main` branch reaches every elfhub within a day.** Kits aren't signed: being here is what
makes a kit official. An official kit runs without the check elfhub gives other kits, and Elfs leave it as published. So
review every kit before it goes into `kits/`. The index tool refuses a kit that trips one of elfhub's blocking rules,
which catches slips, not a determined author. Keep two-factor authentication on for this account, and don't give others
write access lightly. elfhub checks each `.kit` against the size and SHA-256 `index.json` lists for it, which catches a
broken or half-written file, not a bad kit.

The kits that come with elfhub itself (Chrome, which loads elfhub's browser extension) are never here: they're part of the
app and change only with elfhub's own releases. elfhub ignores a kit here named like one of them, and the index tool won't
list one.

## What's here

| Path | What it is |
|------|------------|
| `index.json` | Every kit with its version, size and SHA-256. Written by the index tool; never edit it by hand. |
| `kits/<slug>.kit` | One kit, exactly as elfhub exports it. |
| `submissions/` | Kits people have proposed and that aren't reviewed yet. elfhub never reads them. |

## Publishing a kit

1. In elfhub, open **Settings › Kits**, open the kit's menu and choose **Publish…**. elfhub saves the kit as a `.kit` file
   and opens this repo's upload page in your browser.
2. Drag the `.kit` in and press **Propose changes**. If you can't write to this repo, GitHub forks it for you and opens a
   pull request.
3. Everything in a kit becomes public, so read its commands first (**View code** in Settings › Kits) for anything
   personal.

A kit needs a `version:` in its KIT.md. To update a kit, raise its version and publish it again: elfhub updates a kit only
when its version goes up.

## For the maintainer: reviewing and adding

1. Read every file of the proposed kit: unzip it, or import it into elfhub, which runs its own check. Look for anything
   that isn't what its descriptions say, reaches the network, or touches more than its app or site.
2. Move it to `kits/<slug>.kit`. The file must be named after the kit's slug in its `manifest.json`.
3. Write the index with the tool in the elfhub repo:

   ```bash
   <elfhub repo>/scripts/kits/kit-registry.sh index .
   <elfhub repo>/scripts/kits/kit-registry.sh check .
   ```

   `index` checks each `.kit` (including elfhub's blocking rules) and rewrites `index.json`. A kit whose file changed
   while its version didn't is refused, because elfhub updates by version.
4. Commit `kits/<slug>.kit` and `index.json` together, and push to `main`. Users get it within a day.

To take a kit back, remove it from `kits/` and run `index` again: elfhub stops offering it. Copies already added stay on
users' Macs until they delete them, so publish a fixed version rather than removing one that misbehaves.

## License

The kits here are under the MIT License (see `LICENSE`). Proposing a kit means you agree to its being shared under it.
elfhub itself is a separate project under AGPL-3.0.
