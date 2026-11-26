// Browser plugin not available. Use pinned Playwright with a disposable Chrome profile.
// Start serve_admin_fixture.py first. This test uses only loopback synthetic accounts.
import assert from 'node:assert/strict';
const { chromium } = await import(process.env.PLAYWRIGHT_MODULE || 'playwright');
const base = process.env.OPERATOR_FIXTURE_URL || 'http://127.0.0.1:8768';
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(base)) throw Error('Loopback synthetic fixture required');
const browser = await chromium.launch({executablePath:'/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',headless:true});
try {
 const context=await browser.newContext({viewport:{width:1365,height:900}}),page=await context.newPage();
 const errors=[];page.on('pageerror',error=>errors.push(error.message));
 page.on('console', message=>{if(['error','warning'].includes(message.type()) && !/status of (403|503)/.test(message.text())) errors.push(message.text());});
 const control=async value=>{const response=await context.request.post(base+'/__control',{data:value});assert(response.ok());};
 await control({operator:true,allowed:true,fail:false,mutation_delay:0});
 async function login() {await page.goto(base+'/__magic.html');await page.getByRole('link',{name:'Open synthetic sign-in link'}).click();await page.locator('#accounts-count').getByText('2',{exact:true}).waitFor();}
 await page.goto(base);assert.match(await page.title(),/App administration/);
 await page.getByLabel('Administrator email').fill('operator@example.invalid');await page.getByRole('button',{name:'Send sign-in link'}).click();await page.getByText('Open the newest sign-in link in your email.').waitFor();
 await login();await page.getByText('Billing not connected',{exact:true}).waitFor();
 assert.equal(await page.locator('#users').innerText().then(t=>t.includes('tester@example.invalid')),true);
 await page.screenshot({path:'/private/tmp/xjournal-operator-desktop.png',fullPage:true});
 await page.getByRole('button',{name:'Block access',exact:true}).click();await page.getByRole('button',{name:'Cancel',exact:true}).click();
 assert.equal(await page.locator('#confirm-access').isVisible(),false);
 await page.getByRole('button',{name:'Block access',exact:true}).click();await page.getByRole('button',{name:'Confirm access change'}).click();await page.getByRole('button',{name:'Allow access',exact:true}).waitFor();
 await control({fail:true});await page.getByRole('button',{name:'Refresh',exact:true}).click();await page.getByText(/Check failed · showing metadata/).waitFor();
 await control({fail:false,operator:false});await page.getByRole('button',{name:'Refresh',exact:true}).click();await page.getByText(/App administrator access is required/).waitFor();assert.equal(await page.locator('#dashboard').isVisible(),false);
 await control({operator:true,allowed:true});await login();
 await control({mutation_delay:2});await page.getByRole('button',{name:'Block access',exact:true}).click();await page.getByRole('button',{name:'Confirm access change'}).click();
 assert.equal(await page.getByRole('button',{name:'Confirm access change'}).isDisabled(),true);
 await page.getByRole('button',{name:'Sign out',exact:true}).click();await page.getByLabel('Administrator email').waitFor();
 await control({mutation_delay:0});await login();
 await page.getByRole('button',{name:/^(Block|Allow) access$/}).click();assert.equal(await page.getByRole('button',{name:'Confirm access change'}).isEnabled(),true);
 await page.getByRole('button',{name:'Cancel',exact:true}).click();
 await page.setViewportSize({width:390,height:844});await page.screenshot({path:'/private/tmp/xjournal-operator-mobile.png',fullPage:true});
 assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth),true);
 assert.deepEqual(errors,[]);
 console.log('PASS rendered operator UI: email flow, metadata, cancel/confirm, stale data, role denial, held mutation/sign-out/re-login, mobile layout, no page errors');
 await context.close();
} finally {await browser.close();}
