import { PACKAGES as CORE } from './api-data-core.js';
import { PACKAGES as UI } from './api-data-ui.js';
import { PACKAGES as GPU } from './api-data-gpu.js';
import { PACKAGES as HOST } from './api-data-host.js';
import { highlightOdin } from './site.js';

const packages = [...CORE, ...UI, ...GPU, ...HOST];
const layerOrder = ['Root Facade', 'CPU Core', 'GPU Backend', 'Host & Interop'];
const github = 'https://github.com/hectormiguel1/bifrost';
const elements = {
  search: document.querySelector('#api-search'),
  clear: document.querySelector('#api-clear'),
  packageList: document.querySelector('#api-pkg-list'),
  root: document.querySelector('#api-root'),
  count: document.querySelector('#api-count'),
};
const state = { query: '', kind: 'all', packageId: null };
const totalSymbols = packages.reduce((sum, pkg) => sum + pkg.symbols.length, 0);
const escapeHTML = (value) => String(value ?? '').replace(/[&<>"']/g, (char) => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
})[char]);
const href = (value) => escapeHTML(value);
const safeURL = (value) => {
  const text = String(value ?? '');
  try {
    const url = new URL(text, location.href);
    return ['http:', 'https:'].includes(url.protocol) ? escapeHTML(text) : '#';
  } catch { return '#'; }
};
const tokens = () => state.query.toLocaleLowerCase().trim().split(/\s+/).filter(Boolean);
const searchText = (pkg, sym) => [
  pkg.name, sym.name, sym.sig, sym.doc, ...(sym.fields || []).flatMap((field) => [field.name, field.type, field.doc]), ...(sym.tags || []),
].join(' ').toLocaleLowerCase();
const matchingSymbols = (pkg) => {
  const terms = tokens();
  const packageMatches = terms.every((term) => pkg.name.toLocaleLowerCase().includes(term));
  return pkg.symbols.filter((sym) => {
    if (state.kind !== 'all' && sym.kind !== state.kind) return false;
    if (!terms.length) return true;
    return packageMatches || terms.every((term) => searchText(pkg, sym).includes(term));
  });
};
const matchingPackages = () => packages.filter((pkg) =>
  (!state.packageId || pkg.id === state.packageId) && matchingSymbols(pkg).length > 0,
);
const badge = (text, className = '') => `<span class="badge ${className}">${escapeHTML(text)}</span>`;
const platformBadges = (platforms) => (Array.isArray(platforms) ? platforms : [platforms]).map((platform) => badge(platform, 'badge-platform')).join('');
const sourceLink = (file, line) => `${github}/blob/next/${file}#L${line}`;

function renderSidebar() {
  const groups = layerOrder.map((layer) => {
    const items = packages.filter((pkg) => pkg.layer === layer);
    if (!items.length) return '';
    return `<section class="api-pkg-group"><h2>${escapeHTML(layer)}</h2>${items.map((pkg) => {
      const count = matchingSymbols(pkg).length;
      return `<button type="button" class="api-pkg-btn" data-package="${href(pkg.id)}" aria-current="${state.packageId === pkg.id}" aria-pressed="${state.packageId === pkg.id}"><span>${escapeHTML(pkg.name)}</span><span class="api-pkg-count">${count}</span></button>`;
    }).join('')}</section>`;
  }).join('');
  elements.packageList.innerHTML = `<button type="button" class="api-pkg-btn api-all-btn" data-package="" aria-current="${!state.packageId}" aria-pressed="${!state.packageId}"><span>All packages</span><span class="api-pkg-count">${matchingPackages().length}</span></button>${groups}`;
}

function renderFields(fields) {
  if (!fields?.length) return '';
  return `<table class="api-fields"><thead><tr><th>Field</th><th>Type</th><th>Description</th></tr></thead><tbody>${fields.map((field) => `<tr><td>${escapeHTML(field.name)}</td><td>${escapeHTML(field.type)}</td><td>${escapeHTML(field.doc)}</td></tr>`).join('')}</tbody></table>`;
}

function renderSymbol(pkg, sym) {
  const id = `${pkg.id}.${sym.name}`;
  const signature = sym.file.endsWith('.odin') ? highlightOdin(sym.sig) : escapeHTML(sym.sig);
  return `<article class="api-sym-card" id="${href(id)}">
    <header class="api-sym-head">${badge(sym.kind, `badge-${href(sym.kind)}`)}<h3 class="api-sym-name">${escapeHTML(sym.name)}</h3><a class="api-copy-link" href="#${href(id)}" aria-label="Link to ${escapeHTML(sym.name)}">#</a><a class="api-sym-src" href="${href(sourceLink(sym.file, sym.line))}">${escapeHTML(sym.file)}:${escapeHTML(sym.line)}</a></header>
    <div class="api-signature"><pre><code>${signature}</code></pre><button type="button" class="copy-btn" data-copy="${href(sym.sig)}">Copy</button></div>
    <div class="api-doc"><p>${escapeHTML(sym.doc)}</p></div>${renderFields(sym.fields)}${sym.tags?.length ? `<div class="api-tags">${sym.tags.map((tag) => badge(tag, 'badge-tag')).join('')}</div>` : ''}
  </article>`;
}

function renderPackage(pkg) {
  const syms = matchingSymbols(pkg);
  const source = `${github}/tree/next/${pkg.sourceDir}`;
  return `<section class="api-pkg-section" id="pkg-${href(pkg.id)}">
    <header class="api-pkg-head"><div><p class="eyebrow">${badge(pkg.layer, 'badge-layer')} ${platformBadges(pkg.platforms)}</p><h2>${escapeHTML(pkg.name)}</h2><p class="api-pkg-desc">${escapeHTML(pkg.summary)}</p></div>
      <div class="api-import"><code>${escapeHTML(pkg.importPath)}</code><button type="button" class="copy-btn" data-copy="${href(pkg.importPath)}">Copy</button></div>
      <dl class="api-pkg-meta"><div class="api-meta-item"><dt class="api-meta-label">Thread contract</dt><dd class="api-meta-value">${escapeHTML(pkg.threadContract)}</dd></div><div class="api-meta-item"><dt class="api-meta-label">Ownership</dt><dd class="api-meta-value">${escapeHTML(pkg.ownership)}</dd></div></dl>
      <nav class="api-links" aria-label="${escapeHTML(pkg.name)} links">${pkg.guideLink ? `<a href="${safeURL(pkg.guideLink)}">Docs</a>` : ''}${pkg.wikiLink ? `<a href="${safeURL(pkg.wikiLink)}">Wiki</a>` : ''}<a href="${href(source)}">GitHub ↗</a></nav>
    </header>${syms.map((sym) => renderSymbol(pkg, sym)).join('')}
  </section>`;
}

function render() {
  const shownPackages = matchingPackages();
  const shownSymbols = shownPackages.reduce((sum, pkg) => sum + matchingSymbols(pkg).length, 0);
  renderSidebar();
  elements.root.innerHTML = shownPackages.length
    ? shownPackages.map(renderPackage).join('')
    : '<div class="api-empty"><p>No symbols match these filters.</p><button type="button" data-reset>Reset filters</button></div>';
  elements.count.textContent = `Showing ${shownSymbols} of ${totalSymbols} symbols across ${shownPackages.length} packages`;
  elements.clear.hidden = !state.query;
}

function selectPackage(id, updateHash = true) {
  state.packageId = id || null;
  if (updateHash) history.replaceState(null, '', id ? `#${encodeURIComponent(id)}` : location.pathname + location.search);
  render();
  if (id) document.querySelector(`#pkg-${CSS.escape(id)}`)?.scrollIntoView({ block: 'start' });
}

function followHash() {
  const raw = decodeURIComponent(location.hash.slice(1));
  if (!raw) { state.packageId = null; render(); return; }
  const clean = raw.startsWith('pkg-') ? raw.slice(4) : raw;
  const [id, ...symbolParts] = clean.split('.');
  const pkg = packages.find((item) => item.id === id);
  if (!pkg) return;
  state.packageId = symbolParts.length ? null : pkg.id;
  if (symbolParts.length) {
    state.query = '';
    state.kind = 'all';
    elements.search.value = '';
    document.querySelectorAll('.filter-btn').forEach((button) => button.setAttribute('aria-pressed', String(button.dataset.kind === 'all')));
  }
  render();
  requestAnimationFrame(() => {
    const target = document.getElementById(symbolParts.length ? clean : `pkg-${id}`);
    target?.scrollIntoView({ block: symbolParts.length ? 'center' : 'start' });
    if (symbolParts.length && target) {
      target.classList.add('is-target');
      setTimeout(() => target.classList.remove('is-target'), 1400);
    }
  });
}

elements.search.addEventListener('input', () => { state.query = elements.search.value; render(); });
elements.clear.addEventListener('click', () => { elements.search.value = ''; state.query = ''; render(); elements.search.focus(); });
elements.packageList.addEventListener('click', (event) => {
  const button = event.target.closest('[data-package]');
  if (button) selectPackage(button.dataset.package);
});
document.querySelector('.api-filters').addEventListener('click', (event) => {
  const button = event.target.closest('[data-kind]');
  if (!button) return;
  state.kind = button.dataset.kind;
  document.querySelectorAll('.filter-btn').forEach((item) => item.setAttribute('aria-pressed', String(item === button)));
  render();
});
elements.root.addEventListener('click', (event) => {
  if (event.target.closest('[data-reset]')) {
    state.query = ''; state.kind = 'all'; state.packageId = null;
    elements.search.value = '';
    document.querySelectorAll('.filter-btn').forEach((button) => button.setAttribute('aria-pressed', String(button.dataset.kind === 'all')));
    history.replaceState(null, '', location.pathname + location.search);
    render();
  }
});
document.addEventListener('keydown', (event) => {
  if (event.key === '/' && !event.ctrlKey && !event.metaKey && !['INPUT', 'TEXTAREA', 'SELECT'].includes(document.activeElement.tagName)) {
    event.preventDefault(); elements.search.focus();
  }
  if (event.key === 'Escape' && document.activeElement === elements.search) {
    elements.search.value = ''; state.query = ''; render();
  }
});
window.addEventListener('hashchange', followHash);
followHash();
