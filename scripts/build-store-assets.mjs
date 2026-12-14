#!/usr/bin/env node
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const storeDir = join(root, 'assets', 'store')
const tmpDir = join(root, '.orca', 'asset-build')
const chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const svgMarkup = readFileSync(join(root, 'assets', 'appshot.svg'), 'utf8')
const iconDataUri = `data:image/svg+xml;base64,${Buffer.from(svgMarkup).toString('base64')}`

mkdirSync(storeDir, { recursive: true })
mkdirSync(tmpDir, { recursive: true })

const palette = {
  dark: {
    bg: '#080D18',
    bgGlow1: 'rgba(37, 99, 235, 0.28)',
    bgGlow2: 'rgba(14, 165, 233, 0.14)',
    surface: '#111827',
    surface2: '#161F33',
    surface3: '#0D1322',
    border: 'rgba(148, 163, 184, 0.16)',
    borderStrong: 'rgba(59, 130, 246, 0.55)',
    text: '#F8FAFC',
    muted: '#94A3B8',
    subtle: '#64748B',
    accent: '#3B82F6',
    accentBright: '#60A5FA',
    accentBg: 'rgba(59, 130, 246, 0.14)',
    green: '#22C55E',
    greenBg: 'rgba(34, 197, 94, 0.14)',
    amber: '#FACC15',
    chipBg: '#1E293B',
    windowBg: '#0F172A',
    shadow: '0 30px 80px rgba(0, 0, 0, 0.55)',
  },
  light: {
    bg: '#EEF4FF',
    bgGlow1: 'rgba(37, 99, 235, 0.14)',
    bgGlow2: 'rgba(56, 189, 248, 0.12)',
    surface: '#FFFFFF',
    surface2: '#F8FAFC',
    surface3: '#F1F5F9',
    border: 'rgba(15, 23, 42, 0.10)',
    borderStrong: 'rgba(37, 99, 235, 0.50)',
    text: '#0F172A',
    muted: '#475569',
    subtle: '#64748B',
    accent: '#2563EB',
    accentBright: '#1D4ED8',
    accentBg: 'rgba(37, 99, 235, 0.10)',
    green: '#16A34A',
    greenBg: 'rgba(22, 163, 74, 0.10)',
    amber: '#EAB308',
    chipBg: '#E2E8F0',
    windowBg: '#FFFFFF',
    shadow: '0 24px 64px rgba(15, 23, 42, 0.12)',
  },
}

function baseCss(t) {
  return `
    * { box-sizing: border-box; margin: 0; padding: 0; }
    html, body {
      width: 1600px; height: 1000px; overflow: hidden;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", system-ui, sans-serif;
      background: ${t.bg}; color: ${t.text};
      -webkit-font-smoothing: antialiased;
    }
    .stage {
      position: relative; width: 1600px; height: 1000px; padding: 56px 64px;
      background:
        radial-gradient(900px 620px at 14% 18%, ${t.bgGlow1}, transparent 68%),
        radial-gradient(760px 560px at 88% 84%, ${t.bgGlow2}, transparent 70%),
        ${t.bg};
      display: flex; flex-direction: column; justify-content: space-between;
    }
    .grid-bg {
      position: absolute; inset: 0; pointer-events: none;
      background-image:
        linear-gradient(to right, ${t.border} 1px, transparent 1px),
        linear-gradient(to bottom, ${t.border} 1px, transparent 1px);
      background-size: 48px 48px;
      mask-image: radial-gradient(ellipse 80% 80% at 50% 50%, rgba(0,0,0,0.45), transparent 85%);
      opacity: 0.45;
    }
    .mono { font-family: "SF Mono", ui-monospace, Menlo, monospace; }
    .dots { display: flex; gap: 7px; align-items: center; }
    .dot { width: 11px; height: 11px; border-radius: 50%; }
    .dot.r { background: #FF5F57; }
    .dot.y { background: #FEBC2E; }
    .dot.g { background: #28C840; }
    .kbd {
      display: inline-flex; align-items: center; justify-content: center; gap: 6px;
      padding: 8px 14px; border-radius: 10px;
      background: ${t.surface2}; border: 1px solid ${t.border};
      box-shadow: 0 2px 0 ${t.border};
      font-size: 16px; font-weight: 600; color: ${t.text};
    }
    .pill {
      display: inline-flex; align-items: center; gap: 8px;
      padding: 6px 13px; border-radius: 999px;
      font-size: 13px; font-weight: 600;
      background: ${t.accentBg}; color: ${t.accentBright};
      border: 1px solid ${t.borderStrong};
    }
    .pill.green {
      background: ${t.greenBg}; color: ${t.green};
      border-color: rgba(34, 197, 94, 0.35);
    }
    .card {
      background: ${t.surface}; border: 1px solid ${t.border};
      border-radius: 18px; box-shadow: ${t.shadow};
    }
  `
}

const photoWindow = id => `
    <svg viewBox="0 0 830 272" width="100%" style="display:block">
      <defs>
        <linearGradient id="sky-${id}" x2="0" y2="1">
          <stop stop-color="#667bea"/><stop offset=".55" stop-color="#f090aa"/><stop offset=".79" stop-color="#ffbf83"/><stop offset="1" stop-color="#866ad4"/>
        </linearGradient>
      </defs>
      <rect width="830" height="272" fill="#1c273d"/>
      <circle cx="26" cy="24" r="7" fill="#ff6059"/><circle cx="49" cy="24" r="7" fill="#ffbd44"/><circle cx="72" cy="24" r="7" fill="#28ca42"/>
      <text x="415" y="31" font-size="21" fill="white" text-anchor="middle">Sunset.jpg</text>
      <rect y="48" width="830" height="224" fill="url(#sky-${id})"/>
      <circle cx="489" cy="158" r="42" fill="#fff1bb"/>
      <path fill="#7860ac" d="M0 109L146 145 232 115 390 190 440 201H0ZM530 201L682 132 724 145 830 83V201Z"/>
      <path fill="#40418b" d="M0 98L88 125 147 163 239 156 375 207H0ZM558 208L671 165 713 171 830 118V208Z"/>
      <path fill="#22295d" d="M0 141Q90 198 183 186L313 216 0 238ZM830 157L752 195 636 212 830 228Z"/>
      <path stroke="#ffe2a0" stroke-width="4" stroke-linecap="round" d="M448 208h83m-68 10h50m-41 11h52m-62 13h35m-15 14h19"/>
    </svg>`

function renderCoverHtml() {
  const t = palette.dark
  const step = (n, title, detail) => `
    <section><b>${n}</b><div><h2>${title}</h2><p>${detail}</p></div></section>`
  return `<!doctype html><html><head><meta charset="utf-8"><style>${baseCss(t)}
    .stage {display:grid;grid-template-columns:565px 1fr;grid-template-rows:112px 316px 150px 288px;
      padding:56px 80px;align-items:center;column-gap:44px;align-content:center}
    header, section, .keys {display:flex;align-items:center;gap:22px;position:relative}
    header {grid-column:1/-1;gap:24px}
    h1 {font-size:60px;letter-spacing:-2.5px;font-weight:800}
    h1 span {color:#69adff}
    header em {font:500 30px system-ui;color:#c3d3ed;margin-left:auto;letter-spacing:-.7px}
    section {align-items:flex-start}
    section b {border-radius:50%;background:#2165df;width:52px;height:52px;flex:none;
      display:grid;place-items:center;font-size:27px;box-shadow:0 0 32px #2563eb40}
    section h2 {font-size:36px;line-height:52px;letter-spacing:-1.2px}
    section p {font-size:25px;color:#b6c6df;line-height:1.4;margin-top:8px;max-width:450px}
    .keys {justify-content:center;font-size:36px;color:#8dbbff;gap:26px}
    .keys:before,.keys:after {content:"";height:1px;background:#33507b;flex:1}
    kbd {display:flex;align-items:center;gap:15px;font:600 25px system-ui;padding:12px 27px;
      border:2px solid #679fff;border-radius:18px;color:white;background:linear-gradient(#214883,#122952);
      box-shadow:0 6px #153768,0 12px 40px #2563eb33}
    kbd strong {font-size:40px;line-height:1}
    .photo,.draft {position:relative;border-radius:20px;overflow:hidden;border:2px solid #528eff;box-shadow:0 16px 46px #0005}
    .draft {background:#141f34;border-color:#334362;padding:20px 28px 24px}
    .draft h3,.message {display:flex;align-items:center;justify-content:space-between;font-size:24px}
    .draft h3 span {font-size:19px;color:#83dcb6;font-weight:500}
    .preview {width:310px;border-radius:9px;overflow:hidden;border:1px solid #5472a6;margin:16px 0}
    .message {color:#eef4ff}
    .message b {background:#2563eb;border-radius:50%;width:44px;height:44px;display:grid;place-items:center;font-size:28px}
  </style></head><body>
    <div class="stage">
      <div class="grid-bg"></div>
      <header><img src="${iconDataUri}" width="88" height="88">
        <h1>AppShot <span>for Orca</span></h1><em>From Mac window to chat draft in one shortcut</em>
      </header>
      ${step(1,'Bring a window forward','AppShot captures only that window. Other apps stay out of the shot.')}
      <div class="photo">${photoWindow('source')}</div>
      ${step(2,'Press both ⌘ keys','Press the left and right Command keys at the same time.')}
      <div class="keys"><kbd>Left <strong>⌘</strong></kbd>+<kbd>Right <strong>⌘</strong></kbd></div>
      ${step(3,'Review your Orca draft','The screenshot appears in your chat. Add a question and send when ready.')}
      <div class="draft">
        <h3>Orca <span>Draft · Not sent</span></h3>
        <div class="preview">${photoWindow('attachment')}</div>
        <div class="message">Can you suggest a caption for this sunset?<b>↑</b></div>
      </div>
    </div>
  </body></html>`
}

function gallery(mode, title, subtitle, body) {
  const t = palette[mode]
  return `<!doctype html><meta charset="utf-8"><style>${baseCss(t)}
    .stage {padding:64px 86px 80px;justify-content:start}
    header,.row,.keys {display:flex;align-items:center;gap:18px}
    header {font-size:32px;font-weight:750;letter-spacing:-1px}
    header span,.blue {color:${t.accentBright}}
    h1 {font-size:62px;letter-spacing:-2.5px;margin:28px 0 10px}
    p {font-size:26px;line-height:1.4;color:${t.muted}}
    main {display:flex;align-items:center;gap:68px;flex:1;position:relative}
    main>section {flex:1;min-width:0}
    article,.photo {overflow:hidden;background:${t.surface};border-radius:24px;border:2px solid ${t.border};box-shadow:${t.shadow}}
    article {padding:32px}
    .photo {border-color:${t.accent};border-radius:17px}
    .row {justify-content:space-between;font-size:24px}
    h2 {font-size:30px;letter-spacing:-.7px}
    .ok {color:${mode==='dark'?'#78e4bf':'#08734c'};font-size:21px;font-weight:600}
    .thumb {width:360px;margin:30px 0;border-radius:12px;overflow:hidden;border:1px solid ${t.borderStrong}}
    .send,.action {background:#2464de;color:white;padding:12px 22px;border-radius:13px;font-size:21px;font-weight:600}
    .send {border-radius:50%;font-size:32px;padding:5px 15px}
    .keys {justify-content:center;margin-top:42px;font-size:30px}
    kbd,.field,.option {background:${t.surface2};border:2px solid ${t.border};border-radius:16px;padding:17px 22px;font:550 23px system-ui}
    kbd {font-size:27px;border-color:${t.borderStrong};box-shadow:0 5px ${t.border}}
    .field,.option {margin-top:15px}
    .option p,article p {font-size:22px;margin-top:6px}
    .chosen {background:${t.accentBg};border-color:${t.accent}}
    .line {height:1px;background:${t.border};margin:24px 0}
    .stack {display:grid;gap:18px}
  </style><div class="stage"><div class="grid-bg"></div>
    <header><img src="${iconDataUri}" width="62" height="62"><div>AppShot <span>for Orca</span></div></header>
    <h1>${title}</h1><p>${subtitle}</p><main>${body}</main></div>`
}

function draft() {
  return `<article><div class="row"><h2>Orca</h2><span class="ok">Draft · Not sent</span></div>
    <div class="thumb">${photoWindow('draft')}</div>
    <div class="row">Can you suggest a caption for this sunset?<span class="send">↑</span></div></article>`
}

function renderCaptureHtml(mode) {
  return gallery(mode, 'Capture just the window in front',
    'Press both Command keys together. Your screenshot appears in your Orca draft.', `
    <section style="position:relative;padding-top:72px">
      <article style="position:absolute;top:0;width:82%;height:225px;opacity:.65;padding:20px 26px">
        <div class="row"><div class="dots"><i class="dot r"></i><i class="dot y"></i><i class="dot g"></i></div>Notes</div>
      </article>
      <div class="photo" style="position:relative;margin-left:54px">${photoWindow('front')}</div>
      <div class="keys"><kbd>Left ⌘</kbd>+<kbd>Right ⌘</kbd></div>
    </section>
    <svg width="76" height="60" class="blue"><path d="M4 30H70L47 7M70 30L47 53" stroke="currentColor" fill="none" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/></svg>
    <section>${draft()}</section>`)
}

function renderPanelHtml(mode) {
  return gallery(mode, 'Set up AppShot in the Orca sidebar',
    'Choose a shortcut and check your Mac permissions without leaving the chat.', `
    <section style="flex:1.3">
      <h2 style="margin-bottom:16px">Sunset captions</h2>
      <p style="margin-bottom:36px">Your screenshot stays in the draft until you send it.</p>
      ${draft()}
    </section>
    <section><article>
      <div class="row"><h2>AppShot for Orca</h2><span class="ok">On</span></div>
      <div class="row" style="margin:24px 0"><span class="action">Disable shortcut</span><span class="blue" style="font-size:20px">Choose window</span></div>
      <p>Chat destination</p><div class="row field">Selected chat<span>⌄</span></div>
      <p style="margin-top:20px">Global shortcut</p><div class="row field">Left ⌘ + Right ⌘<span>⌄</span></div>
      <div class="line"></div>
      <div class="stack"><h2>Mac permissions</h2>
        <div class="row">Screen recording<span class="ok">On</span></div>
        <div class="row">Accessibility<span class="ok">On</span></div>
      </div>
    </article></section>`)
}

function renderDestinationsHtml(mode) {
  const choices = [
    ['Selected chat','Add the screenshot to your current chat.'],
    ['Automatic · 60 sec','Use a recent chat or start a new one after a minute.'],
    ['New agent tab','Start a new chat for a series of screenshots.'],
    ['Clipboard only','Paste the screenshot wherever you like.']
  ]
  return gallery(mode, 'Choose where your screenshot goes',
    'Pick a destination in AppShot. You can also review window text before including it.', `
    <section><h2>Chat destination</h2>
      ${choices.map(([name,detail],i)=>`<div class="option ${i?'':'chosen'}">
        <div class="row"><b>${name}</b>${i?'':'<strong class="blue">✓</strong>'}</div><p>${detail}</p></div>`).join('')}
    </section>
    <section><article>
      <div class="row"><h2>Preview window text</h2><span class="blue">Optional</span></div>
      <p style="margin:14px 0 22px">Window text may include items outside the visible area. Check it before adding it below the image.</p>
      <div class="photo">${photoWindow('preview')}</div>
      <div class="field">Sunset.jpg</div>
      <div class="row" style="justify-content:flex-end;margin-top:22px"><span style="font-size:21px">Image only</span><span class="action">Include text</span></div>
    </article></section>`)
}

function renderIconHtml() {
  return `<!doctype html><html><head><meta charset="utf-8"><style>
    html, body { margin:0; padding:0; width:512px; height:512px; background:transparent; overflow:hidden; }
    img { display:block; width:512px; height:512px; }
  </style></head><body><img src="${iconDataUri}" width="512" height="512"/></body></html>`
}

function renderPngFromHtml(name, html, width, height, transparent = false) {
  const htmlPath = join(tmpDir, `${name}.html`)
  const pngPath = join(tmpDir, `${name}.png`)
  writeFileSync(htmlPath, html)
  const args = [
    '--headless=new',
    '--disable-gpu',
    '--hide-scrollbars',
    '--force-device-scale-factor=1',
    `--window-size=${width},${height}`,
    ...(transparent ? ['--default-background-color=00000000'] : []),
    `--screenshot=${pngPath}`,
    `file://${htmlPath}`,
  ]
  execFileSync(chrome, args, { stdio: 'pipe' })
  return pngPath
}

function toWebp(pngPath, outPath, quality = 90) {
  execFileSync('cwebp', ['-q', String(quality), '-quiet', pngPath, '-o', outPath])
}

const specs = [
  { name: 'icon', kind: 'icon', out: join(root, 'assets', 'icon.webp'), width: 512, height: 512, maxBytes: 256 * 1024, html: renderIconHtml(), transparent: true, quality: 92 },
  { name: 'cover', kind: 'cover', out: join(storeDir, 'cover.webp'), width: 1600, height: 1000, maxBytes: 1024 * 1024, html: renderCoverHtml(), quality: 92 },
  { name: 'capture-dark', kind: 'screenshot', out: join(storeDir, 'capture-dark.webp'), width: 1600, height: 1000, maxBytes: 1536 * 1024, html: renderCaptureHtml('dark'), quality: 90 },
  { name: 'capture-light', kind: 'screenshot', out: join(storeDir, 'capture-light.webp'), width: 1600, height: 1000, maxBytes: 1536 * 1024, html: renderCaptureHtml('light'), quality: 90 },
  { name: 'panel-dark', kind: 'screenshot', out: join(storeDir, 'panel-dark.webp'), width: 1600, height: 1000, maxBytes: 1536 * 1024, html: renderPanelHtml('dark'), quality: 90 },
  { name: 'panel-light', kind: 'screenshot', out: join(storeDir, 'panel-light.webp'), width: 1600, height: 1000, maxBytes: 1536 * 1024, html: renderPanelHtml('light'), quality: 90 },
  { name: 'destinations-dark', kind: 'screenshot', out: join(storeDir, 'destinations-dark.webp'), width: 1600, height: 1000, maxBytes: 1536 * 1024, html: renderDestinationsHtml('dark'), quality: 90 },
  { name: 'destinations-light', kind: 'screenshot', out: join(storeDir, 'destinations-light.webp'), width: 1600, height: 1000, maxBytes: 1536 * 1024, html: renderDestinationsHtml('light'), quality: 90 },
]

let totalBytes = 0
for (const spec of specs) {
  const pngPath = renderPngFromHtml(spec.name, spec.html, spec.width, spec.height, spec.transparent)
  toWebp(pngPath, spec.out, spec.quality)
  const size = statSync(spec.out).size
  totalBytes += size
  if (size > spec.maxBytes) {
    throw new Error(`${spec.name} exceeded budget: ${size} > ${spec.maxBytes}`)
  }
  console.log(`${spec.kind.padEnd(10)} ${spec.out.replace(root + '/', '').padEnd(36)} ${(size / 1024).toFixed(1)} KB`)
}
rmSync(tmpDir, { recursive: true, force: true })
console.log(`Total generated assets: ${(totalBytes / 1024).toFixed(1)} KB`)
