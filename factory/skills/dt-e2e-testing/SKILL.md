---
name: dt-e2e-testing
description: Browser-test a Disciple.Tools change in the dt-factory container — the live WordPress site, logging in, using the Playwright MCP tools to look at pages, and writing repeatable .factory/e2e/ specs that verify.sh runs. Load when a change affects UI, page rendering, front-end JS, or anything a user sees in the browser.
---

# E2E testing in dt-factory

## The live site

- WordPress runs at `$WP_URL` (default `http://127.0.0.1:8080`) from `/var/www/html`, with
  `disciple-tools-theme` active and the repository symlinked into `wp-content/plugins/<repo>`
  or `wp-content/themes/<repo>`. Edits to the repository are live immediately — no sync step.
- Admin login: `admin` / `admin` at `/wp-login.php`. DT's main UI is at `/contacts`,
  `/groups`, `/settings`; wp-admin settings for DT are at `/wp-admin/admin.php?page=dt_options`.
- PHP errors go to `$FACTORY_STATE_DIR/wp-debug.log` (default `/tmp/factory/wp-debug.log`),
  not to the page. Check it after loading a page: `tail -n 50 /tmp/factory/wp-debug.log`.
- WP-CLI: `wp --path=/var/www/html --allow-root <command>`. Useful for creating fixtures:
  `wp --path=/var/www/html --allow-root eval 'DT_Posts::create_post("contacts", ["title" => "Test"], false, false);'`
- If the server is down, restart it: `source /opt/factory/scripts/lib/common.sh && ensure_wp_server`.

## Looking at pages (Playwright MCP)

The `playwright` MCP server drives a headless Chromium. Typical flow: navigate to
`$WP_URL/wp-login.php`, fill `#user_login` / `#user_pass`, click `#wp-submit`, then navigate
to the page you changed and take a snapshot. Use it to confirm the change renders and that
the browser console has no new errors. Keep sessions short — each tool call costs a step.

## Repeatable specs (`.factory/e2e/*.js`)

`verify.sh` always runs baseline checks (front page loads, admin login works, no PHP fatals
in the debug log). When the issue changes visible behavior, add a spec in the repository so
the behavior stays covered. Each file exports one function:

```js
// .factory/e2e/contact-tile.js
module.exports.run = async (page, baseUrl, ctx) => {
  await ctx.login(); // logs in as admin on this page
  await page.goto(`${baseUrl}/contacts/new`);
  await page.getByRole('heading', { name: 'New Contact' }).waitFor();
  const tile = page.locator('#my-new-tile');
  if (!(await tile.isVisible())) throw new Error('my-new-tile is not visible on the new contact page');
};
```

- Throw to fail; the message is what a reviewer will see, so make it specific.
- Each spec gets a fresh browser context; call `ctx.login()` if it needs a session.
- `require('playwright')` resolves globally if you need it; do not add npm dependencies.
- Run only E2E while iterating: `/opt/factory/scripts/verify.sh --only e2e`.

## Repo-specific checks (`.factory/verify/*.sh`)

Shell scripts in `.factory/verify/` run as part of `verify.sh` from the repository root (for
example `npm run lint`). Exit non-zero to fail. Only add one if the issue calls for it or the
repository already has the pattern.
