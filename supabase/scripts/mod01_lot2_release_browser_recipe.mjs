#!/usr/bin/env node
/** MOD-01 RELEASE — recette navigateur authentifiée (Playwright). */
import { chromium } from 'playwright';
import fs from 'node:fs';
import path from 'node:path';

const baseUrl = process.env.MOD01_BASE_URL ?? 'http://localhost:3000';
const outDir =
  process.env.MOD01_SCREENSHOTS_DIR ??
  path.resolve(process.cwd(), 'docs/trust-safety/screenshots/lot2-final');
const modEmail = process.env.MOD01_MOD_EMAIL ?? 'mod01-moderator-qa@youmbia.test';
const modPass = process.env.MOD01_MOD_PASSWORD ?? 'Mod01QaModerator!';
const mktEmail = process.env.MOD01_MKT_EMAIL ?? 'mod01-marketing-qa@youmbia.test';
const mktPass = process.env.MOD01_MKT_PASSWORD ?? 'Mod01QaMarketing!';
const qaListingSuspend =
  process.env.MOD01_QA_LISTING_SUSPEND ?? 'badb8726-6da8-4ba3-97bd-0fee786877d9';
const qaListingClose =
  process.env.MOD01_QA_LISTING_CLOSE ?? 'eb946161-66bc-4559-bd26-154a7ce4df7f';

fs.mkdirSync(outDir, { recursive: true });

const results = [];

async function login(page, email, password) {
  await page.goto(`${baseUrl}/auth`, { waitUntil: 'networkidle' });
  await page.getByPlaceholder('votre@email.com').fill(email);
  await page.getByPlaceholder('••••••••').fill(password);
  await page.getByRole('button', { name: 'Se connecter' }).click();
  await page.waitForTimeout(2000);
}

async function shot(page, name, fullPage = true) {
  await page.screenshot({ path: path.join(outDir, `${name}.png`), fullPage });
}

async function runViewport(browser, width, height, suffix) {
  const context = await browser.newContext({ viewport: { width, height } });
  const page = await context.newPage();
  await login(page, modEmail, modPass);
  await page.goto(`${baseUrl}/admin/trust-safety`, { waitUntil: 'networkidle' });
  if (suffix === '1440') await shot(page, '01-mcc-trust-safety-nav');
  if (suffix === '1440') await shot(page, '02-queue-kpi');
  await page.goto(`${baseUrl}/admin/trust-safety?tab=listings`, { waitUntil: 'networkidle' });
  if (suffix === '1440') await shot(page, '03-tab-annonces');
  if (suffix === '768') await shot(page, '11-responsive-tablette-768');
  await context.close();
}

(async () => {
  const browser = await chromium.launch({ headless: true });
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });

  const t0 = Date.now();
  await login(page, modEmail, modPass);
  await page.goto(`${baseUrl}/admin/trust-safety`, { waitUntil: 'networkidle' });
  results.push({
    id: 3,
    pass: page.url().includes('/admin/trust-safety'),
    detail: page.url(),
  });
  await shot(page, '01-mcc-trust-safety-nav');
  await shot(page, '02-queue-kpi');

  await page.goto(`${baseUrl}/admin/trust-safety?tab=listings`, { waitUntil: 'networkidle' });
  await shot(page, '03-tab-annonces');

  const listingLink = page.getByRole('link', { name: /Fiche détaillée|Ouvrir/ }).first();
  if (await listingLink.count()) {
    await listingLink.click();
    await page.waitForTimeout(1500);
    await shot(page, '04-fiche-detail');
  }

  const tSuspend0 = Date.now();
  await page.goto(`${baseUrl}/admin/trust-safety?tab=listings&q=${qaListingSuspend}&listing=${qaListingSuspend}`, {
    waitUntil: 'networkidle',
  });
  await page.waitForTimeout(1200);
  const suspendBtn = page.locator('aside').getByRole('button', { name: 'Suspendre' });
  await suspendBtn.click();
  await page.getByText('Suspension — confirmation').waitFor();
  await shot(page, '05-confirmation-suspension');
  await page.getByRole('button', { name: 'Confirmer la suspension' }).click();
  await page.getByText('Annonce suspendue.').waitFor({ timeout: 20000 });
  await page.waitForTimeout(500);
  await page.reload({ waitUntil: 'networkidle' });
  const suspendedOk =
    (await page.locator('aside').getByRole('button', { name: 'Réactiver' }).count()) > 0;
  results.push({
    id: 9,
    pass: suspendedOk,
    detail: suspendedOk ? `suspend OK ${qaListingSuspend.slice(0, 8)}` : 'suspend FAIL',
  });
  const tSuspendSec = (Date.now() - tSuspend0) / 1000;
  console.log(`TIMING_SUSPEND_UUID_SEC=${tSuspendSec.toFixed(1)}`);

  await page.goto(`${baseUrl}/admin/trust-safety?tab=suspended`, { waitUntil: 'networkidle' });
  await shot(page, '06-tab-suspendues');
  await page.goto(`${baseUrl}/admin/trust-safety?tab=history`, { waitUntil: 'networkidle' });
  await shot(page, '08-tab-historique');

  await page.goto(`${baseUrl}/admin/trust-safety?tab=listings&q=${qaListingSuspend}&listing=${qaListingSuspend}`, {
    waitUntil: 'networkidle',
  });
  await page.waitForTimeout(800);
  await page.locator('aside').getByRole('button', { name: 'Réactiver' }).click();
  await page.getByPlaceholder('Justification obligatoire…').fill('MOD01 QA réactivation release gate.');
  await shot(page, '07-reactivation-administrative');
  await page.getByRole('button', { name: 'Confirmer la réactivation' }).click();
  await page.waitForTimeout(1200);

  page.once('dialog', async (dialog) => {
    await dialog.accept('MOD01 QA clôture sans sanction release gate.');
  });
  await page.goto(`${baseUrl}/admin/trust-safety?tab=listings&q=${qaListingClose}&listing=${qaListingClose}`, {
    waitUntil: 'networkidle',
  });
  await page.waitForTimeout(800);
  const closeBtn = page.locator('aside').getByRole('button', { name: /Clôturer sans sanction/ });
  if (await closeBtn.count()) {
    await closeBtn.click();
    await page.waitForTimeout(1500);
    await shot(page, '09-cloture-sans-sanction');
  }
  await page.goto(`${baseUrl}/admin/marketing`, { waitUntil: 'networkidle' });
  await shot(page, '10-mcc-marketing-preserved');
  await page.goto(`${baseUrl}/admin/reports`, { waitUntil: 'networkidle' });
  results.push({ id: 19, pass: page.url().includes('trust-safety'), detail: page.url() });
  await shot(page, '19-reports-redirect');

  // Marketing non habilité
  const ctx2 = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const p2 = await ctx2.newPage();
  await login(p2, mktEmail, mktPass);
  await p2.goto(`${baseUrl}/admin/trust-safety`, { waitUntil: 'networkidle' });
  results.push({
    id: 2,
    pass: !p2.url().includes('/admin/trust-safety'),
    detail: p2.url(),
  });
  await shot(p2, '09-acces-marketing-refuse');
  await ctx2.close();

  await runViewport(browser, 1280, 800, '1280');
  await runViewport(browser, 768, 1024, '768');

  const elapsed = (Date.now() - t0) / 1000;
  console.log(`TIMING_NAV_SEC=${elapsed.toFixed(1)}`);

  await browser.close();
  const failed = results.filter((r) => !r.pass);
  for (const r of results) console.log(`SCN-${r.id} ${r.pass ? 'PASS' : 'FAIL'}: ${r.detail}`);
  console.log(`SCREENSHOTS: ${outDir}`);
  console.log(`SUMMARY: ${results.length - failed.length}/${results.length}`);
  process.exit(failed.length ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(1);
});