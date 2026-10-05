// Static site build: Pug pages + Sass → dist/. No framework on purpose; the whole
// pipeline is this file. Run with Bun (the system Node is too old for current Sass).
//   bun build.js           build into dist/
//   bun build.js --serve   build, serve on :8080, rebuild + live-reload on change
import fs from 'node:fs'
import path from 'node:path'
import pug from 'pug'
import * as sass from 'sass'

const SRC = 'src', OUT = 'dist', PORT = Number(process.env.PORT) || 8080
const serve = process.argv.includes('--serve')

function walk(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap(e => {
    const p = path.join(dir, e.name)
    return e.isDirectory() ? walk(p) : [p]
  })
}

// pages/index.pug → /, pages/download.pug → /download/, pages/404.pug → /404.html
function urlFor(rel) {
  const base = rel.replace(/\.pug$/, '').split(path.sep).join('/')
  if (base === '404') return '/404.html'
  if (base === 'index') return '/'
  return '/' + base.replace(/\/index$/, '') + '/'
}

function outFile(url) {
  return path.join(OUT, url.endsWith('/') ? url + 'index.html' : url)
}

async function build() {
  const t0 = Date.now()
  fs.rmSync(OUT, { recursive: true, force: true })
  fs.cpSync(path.join(SRC, 'static'), OUT, { recursive: true })

  // Fresh import each rebuild so edits to site data show up in dev.
  const site = (await import(path.resolve(SRC, 'data/site.js') + '?' + t0)).default
  // CSS is small, so it's inlined into every page: no render-blocking request.
  const css = sass.compile(path.join(SRC, 'styles/main.sass'), { style: 'compressed' }).css

  const pagesDir = path.join(SRC, 'pages')
  const pages = walk(pagesDir).filter(f => f.endsWith('.pug')).map(file => {
    const url = urlFor(path.relative(pagesDir, file))
    const html = pug.renderFile(file, { site, css, url, dev: serve, basedir: SRC })
    fs.mkdirSync(path.dirname(outFile(url)), { recursive: true })
    fs.writeFileSync(outFile(url), html)
    return { url, file, noindex: html.includes('name="robots" content="noindex') }
  })

  const urls = pages.filter(p => !p.noindex).map(p =>
    `  <url><loc>${site.url}${p.url}</loc><lastmod>${fs.statSync(p.file).mtime.toISOString().slice(0, 10)}</lastmod></url>`)
  fs.writeFileSync(path.join(OUT, 'sitemap.xml'),
    `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls.join('\n')}\n</urlset>\n`)
  fs.writeFileSync(path.join(OUT, 'robots.txt'), `User-agent: *\nAllow: /\n\nSitemap: ${site.url}/sitemap.xml\n`)

  console.log(`built ${pages.length} pages in ${Date.now() - t0} ms`)
}

await build()

if (serve) {
  const clients = new Set()
  let timer
  fs.watch(SRC, { recursive: true }, () => {
    clearTimeout(timer)
    timer = setTimeout(async () => {
      try { await build(); for (const c of clients) c.enqueue('data: reload\n\n') }
      catch (e) { console.error(e.message) }
    }, 80)
  })

  Bun.serve({
    port: PORT,
    idleTimeout: 0,
    fetch(req) {
      const { pathname } = new URL(req.url)
      if (pathname === '/__reload') {
        let ctl
        return new Response(new ReadableStream({
          start(c) { ctl = c; clients.add(c) },
          cancel() { clients.delete(ctl) },
        }), { headers: { 'Content-Type': 'text/event-stream' } })
      }
      let f = path.join(OUT, decodeURIComponent(pathname))
      if (fs.existsSync(f) && fs.statSync(f).isDirectory()) f = path.join(f, 'index.html')
      if (fs.existsSync(f)) return new Response(Bun.file(f))
      return new Response(Bun.file(path.join(OUT, '404.html')), { status: 404 })
    },
  })
  console.log(`http://localhost:${PORT}`)
}
