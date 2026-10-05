# AGENTS.md — site/

The marketing website (static, SEO-focused): Pug templates + indented Sass, built by
`build.js` (≈100 lines, no framework). Goal: find users, get downloads and donations.

```
bun install          # once (pug, sass)
bun run dev          # build + serve on :8080, rebuild + live-reload on save
bun run build        # → dist/ (deploy that folder to any static host)
```

Bun is required: the system Node (v12) is too old for current Sass.

## Layout

```
build.js               pages → dist/<path>/index.html, Sass inlined in <head>, sitemap.xml, robots.txt
src/data/site.js       URLs, download/donation links, TODOs. Empty link = hidden button.
src/layouts/base.pug   <head>: title, description, canonical, Open Graph, JSON-LD, breadcrumbs
src/includes/          header, footer, icons.pug (SVG sprite), mixins.pug (+icon, +ph, +faq, +download, +notify)
src/pages/             one .pug per URL; file path = URL path
src/styles/            main.sass + partials (tokens = CSS vars, dark mode via prefers-color-scheme)
src/static/            copied as-is (favicon, logo, hero SVG, webmanifest, future images)
```

## Rules

- Each page `extends /layouts/base.pug` and sets `page` in `block vars`
  (title ≤ 60 chars, description ≤ 155). Multi-line JS must use a `-` block
  (indented under a bare `-`); consecutive `- ` lines break Pug's debug build.
- Tag interpolation `#[…]` can't span lines.
- Image placeholders are `+ph(w, h, 'what the image should show')`. Replace with
  `<img>` keeping width/height. Still missing: `/img/og.png` (1200×630),
  `/img/apple-touch-icon.png` (180×180), `/img/icon-512.png`.
- No third-party scripts, cookies or analytics (the site promises this in the footer
  and on /privacy/). No JS frameworks.
- Copy must match what the app really does (README.md, mac/README.md).
