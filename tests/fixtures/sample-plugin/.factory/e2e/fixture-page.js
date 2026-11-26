// Proves repo specs run: the fixture plugin's admin page renders when active.
module.exports.run = async (page, baseUrl, ctx) => {
  await ctx.login();
  await page.goto(`${baseUrl}/wp-admin/admin.php?page=factory-fixture`);
  const text = await page.locator('#factory-fixture').textContent();
  if (!text || !text.includes('Factory fixture OK')) {
    throw new Error(`fixture admin page did not render (got: ${text})`);
  }
};
