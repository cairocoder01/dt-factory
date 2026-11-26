#!/usr/bin/env node
/**
 * Headless Playwright checks against the factory WordPress site.
 *
 * Baseline (always runs):
 *   1. Front page responds without a PHP fatal / critical-error screen
 *   2. Admin can log in and wp-admin loads
 *   3. The PHP debug log has no new fatal errors
 *
 * Repo specs: every .js file in <workspace>/.factory/e2e/ (or the legacy
 * .loop-engineer/e2e/) must export `async function run(page, baseUrl, ctx)`.
 * Throw to fail. ctx = { adminUser, adminPass, login: async () => void }.
 */

'use strict';

const fs = require('fs');
const path = require('path');

const BASE_URL = (process.env.WP_URL || 'http://127.0.0.1:8080').replace(/\/$/, '');
const WORKSPACE = process.env.WORKSPACE || process.cwd();
const ADMIN_USER = process.env.WP_ADMIN_USER || 'admin';
const ADMIN_PASS = process.env.WP_ADMIN_PASS || 'admin';
const DEBUG_LOG = path.join(process.env.FACTORY_STATE_DIR || '/tmp/factory', 'wp-debug.log');

const FATAL_RE = /(Fatal error|Parse error|Uncaught (Error|TypeError|Exception)|There has been a critical error on this website)/i;

let chromium;
try {
  ({ chromium } = require('playwright'));
} catch (e) {
  console.error('playwright is not installed in this image (NODE_PATH=' + process.env.NODE_PATH + ')');
  process.exit(1);
}

function assert(cond, msg) {
  if (!cond) throw new Error(msg);
}

async function login(page) {
  await page.goto(`${BASE_URL}/wp-login.php`, { waitUntil: 'domcontentloaded' });
  await page.fill('#user_login', ADMIN_USER);
  await page.fill('#user_pass', ADMIN_PASS);
  await Promise.all([
    page.waitForNavigation({ waitUntil: 'domcontentloaded' }),
    page.click('#wp-submit'),
  ]);
}

async function baseline(page) {
  console.log('[baseline] front page');
  const resp = await page.goto(BASE_URL + '/', { waitUntil: 'domcontentloaded' });
  assert(resp && resp.status() < 500, `front page returned HTTP ${resp && resp.status()}`);
  assert(!FATAL_RE.test(await page.content()), 'PHP fatal error on front page');

  console.log('[baseline] admin login');
  await login(page);
  const adminResp = await page.goto(`${BASE_URL}/wp-admin/`, { waitUntil: 'domcontentloaded' });
  assert(adminResp && adminResp.status() < 500, `wp-admin returned HTTP ${adminResp && adminResp.status()}`);
  assert(!page.url().includes('wp-login.php'), 'login failed: still on wp-login.php');
  assert(!FATAL_RE.test(await page.content()), 'PHP fatal error in wp-admin');
  console.log('[baseline] passed');
}

async function repoSpecs(browser) {
  const dirs = ['.factory/e2e', '.loop-engineer/e2e'].map((d) => path.join(WORKSPACE, d));
  const dir = dirs.find((d) => fs.existsSync(d));
  if (!dir) {
    console.log('[specs] none (.factory/e2e/ not present)');
    return;
  }
  const specs = fs.readdirSync(dir).filter((f) => f.endsWith('.js')).sort();
  for (const spec of specs) {
    console.log(`[specs] ${spec}`);
    const mod = require(path.join(dir, spec));
    if (typeof mod.run !== 'function') throw new Error(`${spec}: must export async function run(page, baseUrl, ctx)`);
    const context = await browser.newContext();
    const page = await context.newPage();
    page.setDefaultTimeout(20000);
    try {
      await mod.run(page, BASE_URL, { adminUser: ADMIN_USER, adminPass: ADMIN_PASS, login: () => login(page) });
      console.log(`[specs] ${spec} passed`);
    } finally {
      await context.close();
    }
  }
}

function checkDebugLog() {
  if (!fs.existsSync(DEBUG_LOG)) return;
  const fatals = fs
    .readFileSync(DEBUG_LOG, 'utf8')
    .split('\n')
    .filter((l) => /PHP (Fatal error|Parse error)/.test(l));
  assert(fatals.length === 0, `PHP fatal errors in ${DEBUG_LOG}:\n${fatals.slice(-10).join('\n')}`);
}

(async () => {
  const browser = await chromium.launch({ headless: true, args: ['--no-sandbox', '--disable-dev-shm-usage'] });
  try {
    const context = await browser.newContext();
    const page = await context.newPage();
    page.setDefaultTimeout(20000);
    await baseline(page);
    await context.close();
    await repoSpecs(browser);
    checkDebugLog();
    console.log('E2E passed');
  } finally {
    await browser.close();
  }
})().catch((err) => {
  console.error('E2E FAILED: ' + (err && err.stack ? err.stack : err));
  process.exit(1);
});
