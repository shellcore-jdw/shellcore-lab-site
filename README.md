# corsair: lab site

A portfolio write-up of an Active Directory homelab: the design, the build, a read-only AI-assisted
audit, and the fixes. Built with [Hugo](https://gohugo.io/) and hosted on Cloudflare Pages.

## Build

Requires Hugo **0.171.2** (standard edition). Cloudflare uses the same version through `HUGO_VERSION`.

```sh
hugo --minify                     # build into public/
hugo server --bind 127.0.0.1      # local preview
scripts/check-publish.sh          # content safety check (also run by the pre-push hook)
python3 -I scripts/linkcheck.py   # internal links, fragments and images in public/
```

After cloning, run `git config core.hooksPath .githooks` once so the pre-push hook runs.

## Layout

- `layouts/`: a small custom theme (Hugo's template system: `baseof.html`, `home.html`,
  `page.html`, `section.html`, `_partials/`). No external themes or modules.
- `assets/css/site.css`: site styles, based on the shellcore.net / mikanko `--sc-*` tokens (dark by
  default with an optional light theme, dot-grid background, Inter and JetBrains Mono), adjusted after the 2026-12-14 design
  review: neutral slate hairlines, a softer accent (#38bdf8), Inter for h1/h2, mono for labels,
  navigation, numbers and code, and an off-white primary button.
  `assets/css/chroma.css` is generated with `hugo gen chromastyles --style=github-dark`, plus
  light-theme rules from `--style=github` scoped to `:root[data-theme="light"]`.
- `assets/css/fonts.css` and `static/fonts/`: the self-hosted fonts (SIL OFL 1.1, licences beside them).
- `layouts/_partials/diagrams/`: hand-written inline SVG diagrams, coloured by site.css.
- `static/img/`: the social card and the author photo (the photo is not CC BY; see LICENSE).
- `content/`: the pages. Front matter `sources:` (a list of `title`, `url`, `note`) renders a
  "Sources" section.

## Local preview (the normal way to review)

Claude runs `hugo server --bind 127.0.0.1 --port 1313` on audit01, with live reload. To view it from
corsair, open a tunnel and browse to http://localhost:1313:

```sh
ssh -N -L 1313:127.0.0.1:1313 shellcore@<audit01 address>
```

Edits show up in the browser within a second. Cloudflare previews are only for the final check
before a pull request is merged.

## Branches and publishing

- `main` is production. It is branch-protected, so changes reach it only through a pull request
  that the site owner merges.
- Work happens on `draft` or `post/<date>`. Each push gets a Cloudflare preview URL.
- The pre-push hook refuses pushes to `main` from this machine (except the one-time initial push,
  done with `ALLOW_MAIN_PUSH=1`).

## Content rules

1. **Sources.** Base every page on the lab's build runbook and on official documentation
   (Microsoft Learn, OPNsense, Red Hat/Rocky, OpenSSH, Hugo). Say on the page which runbook
   section a design choice comes from, and list the docs used under `sources:`.
2. **Honest credit.** The audit tooling and fix scripts were written by an AI coding agent; the owner
   reviewed and ran every change. Mistakes and regressions stay in.
3. **Never publish:**
   - domain or account SIDs, MAC addresses, the home LAN subnet
   - key fingerprints, hashes, revision IDs, LAPS timestamps
   - any password, including the runbook's placeholder ones
   - private keys or keytabs
   - the owner's email (the owner's name, Justin Walters, is public by the owner's choice, 2026-12-15)
4. **Fine to publish:** lab hostnames, `ad.shellcore.net`, the 10.10.x.0/24 lab addresses, and
   commands, trimmed to what matters.
5. The lab journal stays the raw record. This site is the edited version.

`scripts/check-publish.sh` enforces rule 3 mechanically. Extra local-only patterns, such as the
owner's name, go in the untracked `.publish-deny.local`, one regex per line.

## Production URL

`baseURL` in `hugo.toml` is the production address, `https://corsair.shellcore.net/` (a custom
domain on the Cloudflare Pages project since 2026-12-14). It is used for canonical links, the
sitemap, the log's RSS feed and the social card. The project's `shellcore-lab-site.pages.dev`
address still serves production; canonical links point search engines at the custom domain.
Cloudflare sends `X-Robots-Tag: noindex` on preview URLs such as `draft.…pages.dev`.

## Browser tests

`scripts/ui/uitest.py` drives headless Chromium (`chromium-headless` from EPEL) against the local
preview server only. See the docstring at the top for how to run it.
