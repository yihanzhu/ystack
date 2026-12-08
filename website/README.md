# ystack — landing page

The page at **ystack.yihanzhu.com**. Its copy says only what
[`NORTH_STAR.md`](../NORTH_STAR.md) and [`ROADMAP.md`](../ROADMAP.md) say.

## Deploy (Cloudflare Pages)

This folder is the publish root.

- **Build command:** *(none)*
- **Build output directory:** `website`
- **Framework preset:** None / Static HTML

Point the custom domain `ystack.yihanzhu.com` at the Pages project.

To preview locally:

```sh
cd website && python3 -m http.server 8000   # then open http://localhost:8000
```

## Social preview image

The tagline on `og.png` matches the hero headline. When the headline changes,
rasterize a self-contained card at 1200×630 (for example with headless Chrome
`--screenshot`) and overwrite `og.png`.
