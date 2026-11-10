'use strict';

const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync } = require('node:child_process');

const KEYCHAIN_SERVICE = 'gspb-AI-session';
const SITE_DOMAIN_SUFFIX = 'pkuszh.com.cn';

/**
 * 会话快照索引（仅元数据，不含 cookie 值）：~/.config/gspb-AI/sessions.json
 * @returns {string} 索引文件绝对路径
 */
function indexFilePath() {
  const base = process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config');
  return path.join(base, 'gspb-AI', 'sessions.json');
}

/**
 * 读取快照索引
 * @returns {Object} staffId -> {savedAt, count, expiresAt}
 */
function readIndex() {
  const p = indexFilePath();
  if (!fs.existsSync(p)) return {};
  try {
    return JSON.parse(fs.readFileSync(p, 'utf8'));
  } catch (e) {
    return {};
  }
}

/**
 * 写回快照索引
 * @param {Object} index 索引对象
 */
function writeIndex(index) {
  const p = indexFilePath();
  fs.mkdirSync(path.dirname(p), { recursive: true });
  fs.writeFileSync(p, JSON.stringify(index, null, 2) + '\n', { mode: 0o600 });
}

/**
 * 判断 cookie 是否属于教培系统
 * @param {Object} c CDP cookie
 * @returns {boolean}
 */
function isSiteCookie(c) {
  const d = String(c.domain || '').replace(/^\./, '');
  return d === SITE_DOMAIN_SUFFIX || d.endsWith('.' + SITE_DOMAIN_SUFFIX);
}

/**
 * 从页面导出教培系统 cookie 并写入 Keychain
 * @param {Object} page ego Page
 * @param {string} staffId 工号
 * @returns {{staffId: string, count: number, expiresAt: number|null}}
 */
async function saveSnapshot(page, staffId) {
  const res = await page.cdp('Network.getAllCookies', {});
  const cookies = (res && res.cookies ? res.cookies : []).filter(isSiteCookie);
  if (cookies.length === 0) {
    throw new Error('当前浏览器没有教培系统 cookie，无法保存（请先完成登录）');
  }
  const payload = JSON.stringify({
    staffId,
    savedAt: new Date().toISOString(),
    cookies
  });
  execFileSync('security', ['add-generic-password', '-U', '-a', staffId, '-s', KEYCHAIN_SERVICE, '-w', payload], { stdio: 'pipe' });

  const expires = cookies
    .filter(c => typeof c.expires === 'number' && c.expires > 0)
    .map(c => c.expires * 1000);
  const expiresAt = expires.length ? Math.min(...expires) : null;

  const index = readIndex();
  index[staffId] = {
    savedAt: new Date().toISOString(),
    count: cookies.length,
    expiresAt: expiresAt ? new Date(expiresAt).toISOString() : null
  };
  writeIndex(index);
  return { staffId, count: cookies.length, expiresAt };
}

/**
 * 读取指定工号的 cookie 快照
 * @param {string} staffId 工号
 * @returns {Object} {staffId, savedAt, cookies}
 */
function loadSnapshot(staffId) {
  let raw;
  try {
    raw = execFileSync('security', ['find-generic-password', '-a', staffId, '-s', KEYCHAIN_SERVICE, '-w'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  } catch (e) {
    throw new Error(`未找到工号 [${staffId}] 的会话快照（先运行 gspb session --save）`);
  }
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch (e) {
    throw new Error(`工号 [${staffId}] 的会话快照损坏，无法解析`);
  }
  if (!parsed || !Array.isArray(parsed.cookies) || parsed.cookies.length === 0) {
    throw new Error(`工号 [${staffId}] 的会话快照为空`);
  }
  return parsed;
}

/**
 * 将快照 cookie 写回浏览器（先清掉站点现有 cookie，避免账号串会话）
 * @param {Object} page ego Page
 * @param {Object} snapshot loadSnapshot 的返回值
 * @returns {{removed: number, restored: number}}
 */
async function applySnapshot(page, snapshot) {
  const current = await page.cdp('Network.getAllCookies', {});
  const existing = (current && current.cookies ? current.cookies : []).filter(isSiteCookie);
  let removed = 0;
  for (const c of existing) {
    try {
      await page.cdp('Network.deleteCookies', { name: c.name, domain: c.domain, path: c.path });
      removed++;
    } catch (e) {}
  }

  let restored = 0;
  for (const c of snapshot.cookies) {
    const params = {
      name: c.name,
      value: c.value,
      domain: c.domain,
      path: c.path || '/',
      secure: Boolean(c.secure),
      httpOnly: Boolean(c.httpOnly)
    };
    if (typeof c.expires === 'number' && c.expires > 0) params.expires = c.expires;
    if (c.sameSite === 'Lax' || c.sameSite === 'Strict' || c.sameSite === 'None') params.sameSite = c.sameSite;
    try {
      const r = await page.cdp('Network.setCookie', params);
      if (!r || r.success !== false) restored++;
    } catch (e) {}
  }
  return { removed, restored };
}

/**
 * 列出所有已保存快照（元数据）
 * @returns {Array<Object>}
 */
function listSnapshots() {
  const index = readIndex();
  return Object.keys(index).sort().map(staffId => ({ staffId, ...index[staffId] }));
}

module.exports = {
  saveSnapshot,
  loadSnapshot,
  applySnapshot,
  listSnapshots,
  indexFilePath
};