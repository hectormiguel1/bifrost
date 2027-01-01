// Progressive enhancement for the Bifröst docs, wiki and API reference pages.
// No dependencies and no build step. Every page works without this file.
// Dynamically rendered content can call enhance(container) after it is inserted.

const ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
const escapeHtml = (text) => text.replace(/[&<>"']/g, (c) => ESC[c]);

const ODIN_KEYWORDS = new Set([
  'package', 'import', 'proc', 'struct', 'enum', 'union', 'bit_set', 'bit_field', 'distinct',
  'using', 'defer', 'if', 'else', 'for', 'switch', 'case', 'return', 'break', 'continue', 'when',
  'cast', 'transmute', 'auto_cast', 'or_return', 'or_else', 'or_break', 'or_continue', 'nil',
  'true', 'false', 'in', 'not_in', 'do', 'where', 'foreign', 'fallthrough', 'map', 'matrix',
  'dynamic', 'asm',
]);
const ODIN_TYPES = new Set([
  'int', 'uint', 'uintptr', 'i8', 'i16', 'i32', 'i64', 'i128', 'u8', 'u16', 'u32', 'u64', 'u128',
  'f16', 'f32', 'f64', 'complex32', 'complex64', 'complex128', 'quaternion64', 'quaternion128',
  'quaternion256', 'bool', 'b8', 'b16', 'b32', 'b64', 'string', 'cstring', 'rawptr', 'any',
  'typeid', 'byte', 'rune',
]);
const SH_KEYWORDS = new Set([
  'if', 'then', 'else', 'elif', 'fi', 'for', 'in', 'do', 'done', 'while', 'until', 'case', 'esac',
  'function', 'return', 'local', 'export', 'readonly', 'set', 'unset', 'exit', 'break', 'continue',
]);

// Alternatives are ordered so comments and strings win over the tokens inside them.
const ODIN_RE = new RegExp([
  /\/\*[\s\S]*?(?:\*\/|$)/.source,
  /\/\/[^\n]*/.source,
  /"(?:\\.|[^"\\\n])*"?/.source,
  /`[^`]*`?/.source,
  /'(?:\\.|[^'\\\n])*'?/.source,
  /@\([^)\n]*\)?|[#@][A-Za-z_]\w*/.source,
  /0[xX][\da-fA-F_]+|0[bBoO][\d_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?/.source,
  /[A-Za-z_]\w*/.source,
].join('|'), 'g');

const SH_RE = new RegExp([
  /(?<!\S)#[^\n]*/.source,
  /"(?:\\.|[^"\\\n])*"?/.source,
  /'[^'\n]*'?/.source,
  /\$(?:\{[^}\n]*\}|[A-Za-z_]\w*|[\d@*#?!$-])/.source,
  /--?[A-Za-z][\w-]*/.source,
  /[A-Za-z_][\w.-]*/.source,
  /\d+/.source,
].join('|'), 'g');

// A sticky regex that tells whether an identifier is called or declared as a proc.
const FN_AHEAD = /\s*(?:\(|::\s*proc\b)/y;

function classifyOdin(tok, text, end) {
  const c = tok[0];
  if (c === '/') return 'cmt';
  if (c === '"' || c === '`' || c === "'") return 'str';
  if (c === '#' || c === '@') return 'dir';
  if (c >= '0' && c <= '9') return 'num';
  if (ODIN_KEYWORDS.has(tok)) return 'kw';
  if (ODIN_TYPES.has(tok)) return 'type';
  FN_AHEAD.lastIndex = end;
  return FN_AHEAD.test(text) ? 'fn' : '';
}

function classifyShell(tok) {
  const c = tok[0];
  if (c === '#') return 'cmt';
  if (c === '"' || c === "'") return 'str';
  if (c === '$') return 'type';
  if (c === '-') return 'dir';
  if (c >= '0' && c <= '9') return 'num';
  return SH_KEYWORDS.has(tok) ? 'kw' : '';
}

// Escapes every plain span and wraps classified tokens. Nothing is left as raw markup.
function tokenize(text, re, classify) {
  let out = '';
  let last = 0;
  let m;
  re.lastIndex = 0;
  while ((m = re.exec(text)) !== null) {
    const tok = m[0];
    if (!tok) {
      re.lastIndex++;
      continue;
    }
    const end = re.lastIndex;
    out += escapeHtml(text.slice(last, m.index));
    const cls = classify(tok, text, end);
    out += cls ? `<span class="tok-${cls}">${escapeHtml(tok)}</span>` : escapeHtml(tok);
    last = end;
  }
  return out + escapeHtml(text.slice(last));
}

export function highlightOdin(text) {
  return tokenize(String(text), ODIN_RE, classifyOdin);
}

export function highlightShell(text) {
  return tokenize(String(text), SH_RE, classifyShell);
}

function highlightBlock(code) {
  if (code.dataset.hl) return;
  let html = null;
  if (code.classList.contains('lang-odin')) {
    html = highlightOdin(code.textContent);
    code.dataset.hl = 'odin';
  } else if (code.classList.contains('lang-sh')) {
    html = highlightShell(code.textContent);
    code.dataset.hl = 'sh';
  }
  if (html !== null) code.innerHTML = html;
}

export function highlightAll(root = document) {
  root.querySelectorAll('code.lang-odin, code.lang-sh').forEach(highlightBlock);
}

// Copy buttons

const copyTimers = new WeakMap();

async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    // Clipboard API is missing on plain http. Fall back to a hidden textarea.
  }
  const ta = document.createElement('textarea');
  ta.value = text;
  ta.setAttribute('readonly', '');
  ta.style.position = 'fixed';
  ta.style.opacity = '0';
  document.body.append(ta);
  ta.select();
  let ok = false;
  try {
    ok = document.execCommand('copy');
  } catch {
    ok = false;
  }
  ta.remove();
  return ok;
}

function copySource(btn) {
  if (btn.dataset.copy !== undefined) return btn.dataset.copy;
  const scope = btn.closest('.code-wrap') || btn.parentElement;
  const el = scope && scope.querySelector('pre, code');
  return el ? el.textContent.replace(/\n$/, '') : '';
}

function flashCopied(btn, ok) {
  if (!btn.dataset.label) btn.dataset.label = btn.textContent;
  clearTimeout(copyTimers.get(btn));
  btn.textContent = ok ? 'Copied' : 'Copy failed';
  btn.classList.toggle('is-copied', ok);
  copyTimers.set(btn, setTimeout(() => {
    btn.textContent = btn.dataset.label;
    btn.classList.remove('is-copied');
    copyTimers.delete(btn);
  }, 1500));
}

// Diagram lightbox

let lightbox = null;
let lastTrigger = null;

function onFallbackKey(e) {
  if (e.key === 'Escape') closeLightbox();
}

function onLightboxClosed() {
  document.removeEventListener('keydown', onFallbackKey);
  if (lastTrigger) lastTrigger.focus({ preventScroll: true });
  lastTrigger = null;
}

function ensureLightbox() {
  if (lightbox) return lightbox;
  lightbox = document.createElement('dialog');
  lightbox.className = 'lightbox';
  lightbox.setAttribute('aria-label', 'Diagram preview');
  lightbox.innerHTML =
    '<button type="button" class="lightbox-close" aria-label="Close preview">&times;</button>' +
    '<img class="lightbox-img" alt="">' +
    '<p class="lightbox-cap"></p>';
  lightbox.querySelector('.lightbox-close').addEventListener('click', closeLightbox);
  // A click on the dialog itself lands on its padding or the ::backdrop, not on the content.
  lightbox.addEventListener('click', (e) => {
    if (e.target === lightbox) closeLightbox();
  });
  lightbox.addEventListener('close', onLightboxClosed);
  document.body.append(lightbox);
  return lightbox;
}

function openLightbox(img) {
  const dlg = ensureLightbox();
  const big = dlg.querySelector('.lightbox-img');
  const caption = img.closest('figure')?.querySelector('figcaption')?.textContent.trim();
  big.src = img.dataset.full || img.currentSrc || img.src;
  big.alt = img.alt;
  dlg.querySelector('.lightbox-cap').textContent = caption || img.alt;
  lastTrigger = img;
  if (typeof dlg.showModal === 'function') {
    dlg.showModal();
  } else {
    dlg.setAttribute('open', '');
    document.addEventListener('keydown', onFallbackKey);
  }
  dlg.querySelector('.lightbox-close').focus();
}

function closeLightbox() {
  if (!lightbox || !lightbox.hasAttribute('open')) return;
  if (typeof lightbox.close === 'function') {
    lightbox.close();
  } else {
    lightbox.removeAttribute('open');
    onLightboxClosed();
  }
}

// Page structure

function addHeadingAnchors(root) {
  root.querySelectorAll('h2[id], h3[id]').forEach((h) => {
    if (!h.closest('.prose') || h.querySelector('.heading-anchor')) return;
    const a = document.createElement('a');
    a.className = 'heading-anchor';
    a.href = '#' + h.id;
    a.textContent = '#';
    a.setAttribute('aria-label', 'Link to ' + h.textContent.trim());
    h.append(a);
  });
}

function prepareZoom(root) {
  root.querySelectorAll('.diagram-card img[data-zoom]').forEach((img) => {
    if (!img.hasAttribute('tabindex')) img.tabIndex = 0;
  });
}

function initDrawer() {
  const toggle = document.getElementById('nav-toggle');
  const sidebar = document.getElementById('sidebar');
  if (!toggle || !sidebar) return;
  let backdrop = document.querySelector('.sidebar-backdrop');
  if (!backdrop) {
    backdrop = document.createElement('div');
    backdrop.className = 'sidebar-backdrop';
    document.body.append(backdrop);
  }
  const narrow = matchMedia('(max-width: 960px)');

  const setOpen = (open) => {
    sidebar.classList.toggle('is-open', open);
    backdrop.classList.toggle('is-open', open);
    toggle.setAttribute('aria-expanded', String(open));
    if (open) sidebar.querySelector('a')?.focus({ preventScroll: true });
  };

  toggle.setAttribute('aria-expanded', 'false');
  toggle.setAttribute('aria-controls', 'sidebar');
  toggle.addEventListener('click', () => setOpen(!sidebar.classList.contains('is-open')));
  backdrop.addEventListener('click', () => setOpen(false));
  sidebar.addEventListener('click', (e) => {
    if (narrow.matches && e.target instanceof Element && e.target.closest('a[href^="#"]')) setOpen(false);
  });
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && sidebar.classList.contains('is-open')) {
      setOpen(false);
      toggle.focus();
    }
  });
  narrow.addEventListener('change', (e) => {
    if (!e.matches) setOpen(false);
  });
}

function initScrollSpy() {
  if (!('IntersectionObserver' in window)) return;
  const links = [...document.querySelectorAll('.toc a[href^="#"]')];
  const byTarget = new Map();
  for (const a of links) {
    const target = document.getElementById(decodeURIComponent(a.hash.slice(1)));
    if (target) byTarget.set(target, a);
  }
  if (!byTarget.size) return;

  const setActive = (target) => {
    for (const a of links) {
      const on = a === byTarget.get(target);
      a.classList.toggle('is-active', on);
      if (on) a.setAttribute('aria-current', 'location');
      else a.removeAttribute('aria-current');
    }
  };

  const visible = new Set();
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (entry.isIntersecting) visible.add(entry.target);
      else visible.delete(entry.target);
    }
    const first = [...byTarget.keys()].find((t) => visible.has(t));
    if (first) setActive(first);
  }, { rootMargin: '-72px 0px -65% 0px' });
  byTarget.forEach((_, target) => observer.observe(target));
}

// Delegated handlers cover content added after load, such as API cards.

function onDocumentClick(e) {
  if (!(e.target instanceof Element)) return;

  const copy = e.target.closest('.copy-btn');
  if (copy) {
    const text = copySource(copy);
    copyText(text).then((ok) => flashCopied(copy, ok));
    return;
  }

  const img = e.target.closest('.diagram-card img[data-zoom]');
  if (img) {
    if (img.closest('a')) e.preventDefault();
    openLightbox(img);
  }
}

function onDocumentKeydown(e) {
  const img = e.target;
  if ((e.key === 'Enter' || e.key === ' ') && img instanceof HTMLImageElement && img.matches('.diagram-card img[data-zoom]')) {
    e.preventDefault();
    openLightbox(img);
  }
}

export function enhance(root = document) {
  addHeadingAnchors(root);
  prepareZoom(root);
  highlightAll(root);
}

function init() {
  enhance(document);
  initDrawer();
  initScrollSpy();
  document.addEventListener('click', onDocumentClick);
  document.addEventListener('keydown', onDocumentKeydown);
}

if (typeof document !== 'undefined') {
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
  else init();
}
